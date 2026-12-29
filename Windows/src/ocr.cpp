#include "ocr.h"
#include "app.h"

#include <objbase.h>
#include <shellscalingapi.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Globalization.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Ocr.h>
#include <winrt/Windows.Storage.Streams.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <deque>
#include <memory>
#include <mutex>
#include <string_view>
#include <thread>
#include <utility>

namespace snaplite {
namespace ocr {
namespace {
using winrt::Windows::Media::Ocr::OcrEngine;
using winrt::Windows::Globalization::Language;
using namespace winrt::Windows::Graphics::Imaging;

bool cjk(wchar_t c) {
    return (c >= 0x3400 && c <= 0x9fff) || (c >= 0x3000 && c <= 0x303f) ||
           (c >= 0xff01 && c <= 0xff60);
}

// Some Chinese recognizers insert a space at every word boundary. Keep
// spaces within English phrases and preserve line breaks for the editor.
void appendLine(std::wstring& out, std::wstring_view line) {
    if (line.empty()) return;
    if (!out.empty()) out += L"\r\n";
    for (size_t i = 0; i < line.size(); ++i) {
        if (line[i] == L' ' && i && i + 1 < line.size() && cjk(line[i-1]) && cjk(line[i+1])) continue;
        out += line[i];
    }
}

// Use one byte per pixel. Scale only images beyond the installed engine's
// limit and never alter the source used for the preview.
SoftwareBitmap bitmapFor(const Image& image, bool& scaled) {
    const int limit = static_cast<int>(OcrEngine::MaxImageDimension());
    if (limit <= 0) throw winrt::hresult_error(E_FAIL);
    const int longest = std::max(image.width, image.height);
    scaled = longest > limit;
    const int w = scaled ? std::max(1, MulDiv(image.width, limit, longest)) : image.width;
    const int h = scaled ? std::max(1, MulDiv(image.height, limit, longest)) : image.height;
    const auto length = static_cast<std::uint32_t>(w * h);
    winrt::Windows::Storage::Streams::Buffer buffer(length);
    buffer.Length(length);
    auto* dest = buffer.data();
    for (int y = 0; y < h; ++y) {
        const auto row = static_cast<size_t>(y) * image.height / h * image.width;
        for (int x = 0; x < w; ++x) {
            const auto p = image.pixels[row + (scaled ? static_cast<size_t>(x) * image.width / w : x)];
            *dest++ = static_cast<BYTE>(((p >> 16 & 255) * 77 + (p >> 8 & 255) * 150 + (p & 255) * 29) >> 8);
        }
    }
    return SoftwareBitmap::CreateCopyFromBuffer(buffer, BitmapPixelFormat::Gray8, w, h, BitmapAlphaMode::Ignore);
}
} // namespace

Result recognize(const Image& image, const std::wstring& language) {
    Result result;
    if (!image.valid() || image.pixels.size() > 64u * 1024 * 1024) {
        result.error = L"图片无效或过大，请重新框选。";
        return result;
    }
    try {
        winrt::init_apartment(winrt::apartment_type::multi_threaded);
        struct Apartment { ~Apartment() { winrt::uninit_apartment(); } } apartment;
        for (const auto& lang : OcrEngine::AvailableRecognizerLanguages())
            result.languages.emplace_back(lang.LanguageTag().c_str());
        // A Chinese model can also read Latin text. Allow explicit re-recognition
        // with any installed language, including English on mixed screenshots.
        auto priority = [](const std::wstring& tag) {
            if (tag == L"zh-Hans" || tag == L"zh-CN" || tag.starts_with(L"zh-Hans-")) return 0;
            if (tag.starts_with(L"zh")) return 1;
            return tag.starts_with(L"en") ? 2 : 3;
        };
        std::stable_sort(result.languages.begin(), result.languages.end(),
            [&](const auto& a, const auto& b) { return priority(a) < priority(b); });
        OcrEngine engine{nullptr};
        for (const auto& tag : result.languages) {
            if (!language.empty() && language != tag) continue;
            engine = OcrEngine::TryCreateFromLanguage(Language(tag));
            if (engine) { result.language = tag; break; }
        }
        if (!engine) {
            result.error = L"请在 Windows 设置的「时间和语言 → 语言和区域」中安装所需语言的文字识别组件。";
            return result;
        }
        const auto bitmap = bitmapFor(image, result.scaled);
        const auto read = engine.RecognizeAsync(bitmap).get();
        for (const auto& line : read.Lines()) appendLine(result.text, line.Text());
        if (result.text.find_first_not_of(L" \r\n\t") == std::wstring::npos) {
            result.text.clear();
            result.error = L"没有识别到文字，请检查识别语言，或放大文字后重新截屏。";
        }
    } catch (const winrt::hresult_error& e) {
        wchar_t message[128]{};
        swprintf_s(message, L"Windows 识别失败（0x%08X），请检查系统 OCR 语言组件。", static_cast<unsigned>(e.code().value));
        result.error = message;
    } catch (...) {
        result.error = L"本次识别失败，请缩小选区后重试。";
    }
    return result;
}

struct Prepared {
    std::shared_ptr<const Image> image;
    std::wstring language;
    // Written once by the worker, immutable after ready becomes true.
    Result result;
    long long elapsedMs{};
    std::atomic_bool ready{};
};
} // namespace ocr

namespace {
constexpr wchar_t resultClass[] = L"SnapLite.OCR";
constexpr UINT_PTR readyTimer = 1;
enum Control : int { Copy = 100, Retry, Languages, Editor };

// One worker bounds peak model memory. Only the GUI accesses HWNDs and the
// clipboard. Closing a window drops queued work and results even if Windows
// has already started recognizing the image.
class Worker {
    std::mutex mutex;
    std::condition_variable_any changed;
    std::deque<std::weak_ptr<ocr::Prepared>> pending;
    std::jthread thread{[this](std::stop_token stop) {
        std::unique_lock lock(mutex);
        while (!stop.stop_requested()) {
            changed.wait(lock, stop, [&] { return !pending.empty(); });
            if (stop.stop_requested()) break;
            auto job = pending.front().lock();
            pending.pop_front();
            if (!job) continue;
            lock.unlock();
            using namespace std::chrono;
            const auto start = steady_clock::now();
            job->result = ocr::recognize(*job->image, job->language);
            job->elapsedMs = duration_cast<milliseconds>(steady_clock::now() - start).count();
            job->ready.store(true, std::memory_order_release);
            lock.lock();
        }
    }};
public:
    void submit(const ocr::Prefetch& job) {
        std::lock_guard lock(mutex);
        pending.push_back(job);
        changed.notify_one();
    }
};
std::unique_ptr<Worker> worker;
std::uint64_t latestRequest{};
std::vector<HWND> windows;

ocr::Prefetch enqueue(std::shared_ptr<const Image> image, const std::wstring& language = {}) {
    auto job = std::make_shared<ocr::Prepared>();
    job->image = std::move(image);
    job->language = language;
    if (!worker) worker = std::make_unique<Worker>();
    worker->submit(job);
    return job;
}

enum class CopyResult { Copied, Changed, Failed };
CopyResult copyText(HWND owner, const std::wstring& text, const DWORD* original = nullptr) {
    if (text.empty()) return CopyResult::Failed;
    const auto bytes = (text.size() + 1) * sizeof(wchar_t);
    HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, bytes);
    void* data = memory ? GlobalLock(memory) : nullptr;
    if (!data) {
        if (memory) GlobalFree(memory);
        return CopyResult::Failed;
    }
    std::memcpy(data, text.c_str(), bytes);
    GlobalUnlock(memory);
    CopyResult result = CopyResult::Failed;
    if (OpenClipboard(owner)) {
        // Compare inside the lock so a newer copy cannot race EmptyClipboard.
        if (original && (!*original || *original != GetClipboardSequenceNumber())) result = CopyResult::Changed;
        else if (EmptyClipboard() && SetClipboardData(CF_UNICODETEXT, memory)) result = CopyResult::Copied;
        CloseClipboard();
    }
    if (result != CopyResult::Copied) GlobalFree(memory);
    return result;
}

struct Panel {
    HWND hwnd{}, editor{}, copy{}, retry{}, languages{};
    HFONT normal{}, body{};
    WNDPROC editProc{};
    int dpi{96};
    RECT preview{};
    std::shared_ptr<const Image> image;
    ocr::Prefetch job;
    std::vector<std::wstring> tags;
    std::wstring status;
    DWORD sequence{};
    std::uint64_t request{};
    bool autoCopy{}, ownedByWindow{};

    ~Panel() {
        if (normal) DeleteObject(normal);
        if (body) DeleteObject(body);
    }
    int px(int v) const { return MulDiv(v, dpi, 96); }

    void resizeFonts() {
        dpi = static_cast<int>(GetDpiForWindow(hwnd));
        auto font = [&](int size) {
            return CreateFontW(-px(size), 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET,
                               OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                               DEFAULT_PITCH, L"Microsoft YaHei UI");
        };
        const HFONT next = font(14), text = font(16);
        for (auto control : {languages, retry, copy})
            SendMessageW(control, WM_SETFONT, reinterpret_cast<WPARAM>(next), TRUE);
        SendMessageW(editor, WM_SETFONT, reinterpret_cast<WPARAM>(text), TRUE);
        SendMessageW(editor, EM_SETMARGINS, EC_LEFTMARGIN | EC_RIGHTMARGIN, MAKELPARAM(px(8), px(8)));
        if (normal) DeleteObject(normal);
        if (body) DeleteObject(body);
        normal = next;
        body = text;
    }

    void layout() {
        RECT r{};
        GetClientRect(hwnd, &r);
        if (!editor || !r.right || !r.bottom) return;
        const int mid = r.right / 2, pad = px(16);
        preview = {pad, px(54), mid - px(7), r.bottom - px(68)};
        MoveWindow(editor, mid + px(7), preview.top, r.right - mid - px(7) - pad,
                   std::max(1L, preview.bottom - preview.top), TRUE);
        MoveWindow(languages, r.right - px(238), px(12), px(118), px(240), TRUE);
        MoveWindow(retry, r.right - px(112), px(9), px(96), px(33), TRUE);
        MoveWindow(copy, r.right - px(126), r.bottom - px(51), px(110), px(36), TRUE);
        InvalidateRect(hwnd, nullptr, TRUE);
    }

    bool createControls() {
        auto child = [&](LPCWSTR type, LPCWSTR title, DWORD styles, int id) {
            return CreateWindowExW(0, type, title, WS_CHILD | WS_VISIBLE | WS_TABSTOP | styles,
                0, 0, 0, 0, hwnd, reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)), GetModuleHandleW(nullptr), nullptr);
        };
        editor = child(L"EDIT", L"", WS_BORDER | ES_MULTILINE | ES_AUTOVSCROLL | ES_WANTRETURN | WS_VSCROLL, Editor);
        copy = child(L"BUTTON", L"复制文字", BS_DEFPUSHBUTTON, Copy);
        retry = child(L"BUTTON", L"重新识别", BS_PUSHBUTTON, Retry);
        languages = child(L"COMBOBOX", L"", CBS_DROPDOWNLIST | WS_VSCROLL, Languages);
        if (!editor || !copy || !retry || !languages) return false;
        SendMessageW(editor, EM_SETLIMITTEXT, 4 * 1024 * 1024, 0);
        SetWindowLongPtrW(editor, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(this));
        const auto editWindow = +[](HWND edit, UINT msg, WPARAM wp, LPARAM lp) -> LRESULT {
            const auto self = reinterpret_cast<Panel*>(GetWindowLongPtrW(edit, GWLP_USERDATA));
            if (msg == WM_CHAR && wp == 1) { SendMessageW(edit, EM_SETSEL, 0, -1); return 0; }
            if (msg == WM_KEYDOWN && wp == VK_ESCAPE) { PostMessageW(self->hwnd, WM_CLOSE, 0, 0); return 0; }
            return CallWindowProcW(self->editProc, edit, msg, wp, lp);
        };
        editProc = reinterpret_cast<WNDPROC>(SetWindowLongPtrW(editor, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(editWindow)));
        if (!editProc) return false;
        resizeFonts();
        layout();
        return true;
    }

    void enable(bool ready) {
        SendMessageW(editor, EM_SETREADONLY, !ready, 0);
        EnableWindow(languages, ready && !tags.empty());
        EnableWindow(retry, ready);
        EnableWindow(copy, ready && GetWindowTextLengthW(editor));
        InvalidateRect(hwnd, nullptr, FALSE);
    }

    void begin(DWORD currentSequence, ocr::Prefetch prepared = {}) {
        if (job) return;
        sequence = currentSequence;
        if (autoCopy) request = ++latestRequest;
        status = L"正在本机识别文字…";
        enable(false);
        try {
            if (prepared) {
                job = std::move(prepared);
                if (job->ready.load(std::memory_order_acquire)) { complete(); return; }
            } else {
                const auto choice = SendMessageW(languages, CB_GETCURSEL, 0, 0);
                job = choice >= 0 && static_cast<size_t>(choice) < tags.size()
                    ? enqueue(image, tags[choice]) : enqueue(image);
            }
            if (SetTimer(hwnd, readyTimer, 24, nullptr)) return;
        } catch (...) {}
        job.reset();
        status = L"无法启动后台识别，请重试。";
        enable(true);
    }

    void complete() {
        if (!job || !job->ready.load(std::memory_order_acquire)) return;
        KillTimer(hwnd, readyTimer);
        const auto finished = std::move(job);
        const auto& result = finished->result;
        tags = result.languages;
        SendMessageW(languages, CB_RESETCONTENT, 0, 0);
        int choice = 0;
        for (size_t i = 0; i < tags.size(); ++i) {
            SendMessageW(languages, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(tags[i].c_str()));
            if (tags[i] == result.language) choice = static_cast<int>(i);
        }
        SendMessageW(languages, CB_SETCURSEL, choice, 0);
        if (!result.error.empty()) {
            status = result.error;
        } else if (!SetWindowTextW(editor, result.text.c_str())) {
            status = L"无法显示结果，请缩小选区后重试。";
        } else {
            status = std::to_wstring(finished->elapsedMs) + L" ms";
            if (result.scaled) status += L"  ·  已缩小原图识别";
            if (autoCopy) switch (request == latestRequest ? copyText(hwnd, result.text, &sequence) : CopyResult::Changed) {
            case CopyResult::Copied: status += L"  ·  已复制文字"; break;
            case CopyResult::Changed: status += L"  ·  已保留较新的剪贴板内容"; break;
            default: status += L"  ·  未能复制，请点击「复制文字」"; break;
            }
        }
        enable(true);
    }

    void copyEditedText() {
        std::wstring text(static_cast<size_t>(GetWindowTextLengthW(editor)) + 1, 0);
        text.resize(GetWindowTextW(editor, text.data(), static_cast<int>(text.size())));
        status = copyText(hwnd, text) == CopyResult::Copied ? L"已复制文字" : L"复制失败，请稍后重试。";
        InvalidateRect(hwnd, nullptr, FALSE);
    }

    void paint() const {
        PAINTSTRUCT ps{};
        const auto dc = BeginPaint(hwnd, &ps);
        RECT r{};
        GetClientRect(hwnd, &r);
        FillRect(dc, &r, static_cast<HBRUSH>(GetStockObject(WHITE_BRUSH)));
        const auto brush = static_cast<HBRUSH>(GetStockObject(DC_BRUSH));
        SetDCBrushColor(dc, RGB(243,244,247));
        FillRect(dc, &preview, brush);
        const auto& src = *image;
        const double ratio = std::min(double(preview.right - preview.left) / src.width,
                                      double(preview.bottom - preview.top) / src.height);
        if (ratio > 0) {
            const int w = std::max(1, int(src.width * ratio)), h = std::max(1, int(src.height * ratio));
            BITMAPINFO info{};
            info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
            info.bmiHeader.biWidth = src.width;
            info.bmiHeader.biHeight = -src.height;
            info.bmiHeader.biPlanes = 1;
            info.bmiHeader.biBitCount = 32;
            info.bmiHeader.biCompression = BI_RGB;
            SetStretchBltMode(dc, HALFTONE);
            SetBrushOrgEx(dc, 0, 0, nullptr);
            StretchDIBits(dc, (preview.left + preview.right - w) / 2, (preview.top + preview.bottom - h) / 2,
                w, h, 0, 0, src.width, src.height, src.pixels.data(), &info, DIB_RGB_COLORS, SRCCOPY);
        }
        const auto old = SelectObject(dc, normal);
        SetBkMode(dc, TRANSPARENT);
        SetTextColor(dc, RGB(27,28,32));
        RECT label{preview.left, 0, preview.right, preview.top};
        DrawTextW(dc, L"原图", -1, &label, DT_SINGLELINE | DT_VCENTER);
        label.left = r.right / 2 + px(7);
        label.right = r.right - px(246);
        DrawTextW(dc, L"识别结果", -1, &label, DT_SINGLELINE | DT_VCENTER);
        SetTextColor(dc, RGB(83,86,94));
        RECT footer{preview.left, preview.bottom + px(8), r.right - px(136), r.bottom - px(4)};
        DrawTextW(dc, status.c_str(), -1, &footer, DT_WORDBREAK | DT_NOPREFIX);
        SelectObject(dc, old);
        EndPaint(hwnd, &ps);
    }
};

LRESULT CALLBACK resultProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    auto panel = reinterpret_cast<Panel*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (msg == WM_NCCREATE) {
        const auto create = reinterpret_cast<CREATESTRUCTW*>(lp);
        panel = static_cast<Panel*>(create->lpCreateParams);
        panel->hwnd = hwnd;
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(panel));
    }
    if (!panel) return DefWindowProcW(hwnd, msg, wp, lp);
    switch (msg) {
    case WM_GETMINMAXINFO:
        reinterpret_cast<MINMAXINFO*>(lp)->ptMinTrackSize = {panel->px(660), panel->px(340)};
        return 0;
    case WM_SIZE: panel->layout(); return 0;
    case WM_ERASEBKGND: return 1;
    case WM_PAINT: panel->paint(); return 0;
    case WM_DPICHANGED: {
        const auto& r = *reinterpret_cast<RECT*>(lp);
        panel->resizeFonts();
        SetWindowPos(hwnd, nullptr, r.left, r.top, r.right-r.left, r.bottom-r.top, SWP_NOZORDER | SWP_NOACTIVATE);
        panel->layout();
        return 0;
    }
    case WM_COMMAND:
        if (LOWORD(wp) == Editor && HIWORD(wp) == EN_CHANGE && !panel->job)
            EnableWindow(panel->copy, GetWindowTextLengthW(panel->editor) > 0);
        if (LOWORD(wp) == Copy && HIWORD(wp) == BN_CLICKED && !panel->job) panel->copyEditedText();
        if (LOWORD(wp) == Retry && HIWORD(wp) == BN_CLICKED)
            panel->begin(panel->autoCopy ? GetClipboardSequenceNumber() : 0);
        return 0;
    case WM_TIMER:
        if (wp == readyTimer) panel->complete();
        return 0;
    case WM_KEYDOWN:
        if (wp == VK_ESCAPE) DestroyWindow(hwnd);
        return 0;
    case WM_NCDESTROY:
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
        std::erase(windows, hwnd);
        // A failing CreateWindowExW may also dispatch WM_NCDESTROY before
        // showOCR has released its unique_ptr.
        if (panel->ownedByWindow) delete panel;
        break;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}
} // namespace

ocr::Prefetch ocr::prepare(Image image) try {
    if (!image.valid() || image.pixels.size() > 4u * 1024 * 1024) return {};
    return enqueue(std::make_shared<Image>(std::move(image)));
} catch (...) {
    // Speculative recognition must never interrupt capture.
    return {};
}

HWND ocr::createViewer(HWND owner, Image image, bool autoCopy, Prefetch prepared) {
    const DWORD sequence = autoCopy ? GetClipboardSequenceNumber() : 0;
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hIcon = LoadIconW(wc.hInstance, MAKEINTRESOURCEW(kAppIcon));
    wc.lpszClassName = resultClass;
    wc.lpfnWndProc = resultProc;
    if (!image.valid() || (!RegisterClassExW(&wc) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS)) {
        if (owner) reportError(owner, L"无法打开文字识别。");
        return nullptr;
    }
    auto panel = std::make_unique<Panel>();
    // Same-size crops and edited screenshots can have different text. Compare
    // every pixel before handing a prepared job to an explicit request.
    if (prepared && (prepared->image->width != image.width || prepared->image->height != image.height ||
                     prepared->image->pixels != image.pixels)) prepared.reset();
    panel->image = prepared ? prepared->image : std::make_shared<Image>(std::move(image));
    panel->autoCopy = autoCopy;
    POINT cursor{};
    GetCursorPos(&cursor);
    MONITORINFO monitor{sizeof(MONITORINFO)};
    const auto display = MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST);
    GetMonitorInfoW(display, &monitor);
    UINT xdpi = 96, ydpi = 96;
    GetDpiForMonitor(display, MDT_EFFECTIVE_DPI, &xdpi, &ydpi);
    panel->dpi = static_cast<int>(xdpi);
    const auto& r = monitor.rcWork;
    const int w = std::min(panel->px(900), int(r.right - r.left));
    const int h = std::min(panel->px(530), int(r.bottom - r.top));
    const HWND window = CreateWindowExW(0, resultClass, L"SnapLite · 文字识别", WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
        (r.left + r.right - w) / 2, (r.top + r.bottom - h) / 2, w, h, nullptr, nullptr, wc.hInstance, panel.get());
    if (!window) {
        if (owner) reportError(owner, L"无法创建识别结果窗口。");
        return nullptr;
    }
    auto self = panel.release();
    self->ownedByWindow = true;
    windows.push_back(window);
    if (!self->createControls()) {
        DestroyWindow(window);
        if (owner) reportError(owner, L"无法创建文字编辑控件。");
        return nullptr;
    }
    self->begin(sequence, std::move(prepared));
    return window;
}

void showOCR(HWND owner, Image image, ocr::Prefetch prepared) {
    const auto window = ocr::createViewer(owner, std::move(image), true, std::move(prepared));
    if (!window) return;
    ShowWindow(window, SW_SHOW);
    SetForegroundWindow(window);
    SetFocus(GetDlgItem(window, Editor));
}

void closeOCR() {
    while (!windows.empty() && DestroyWindow(windows.back())) {}
    worker.reset();
}
} // namespace snaplite
