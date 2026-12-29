#include "ocr.h"

#include <algorithm>
#include <cstdio>
#include <cwctype>
#include <string_view>
#include <thread>
#include <utility>

namespace snaplite {
namespace {

// Render a known phrase in memory. Never read screen or clipboard data.
Image sample(const wchar_t* text, const wchar_t* family) {
    Image image{640, 120, {}};
    BITMAPINFO info{};
    info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth = image.width;
    info.bmiHeader.biHeight = -image.height;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    const HDC dc = CreateCompatibleDC(nullptr);
    if (!dc) return {};
    void* pixels{};
    auto bitmap = CreateDIBSection(dc, &info, DIB_RGB_COLORS, &pixels, nullptr, 0);
    auto font = CreateFontW(-48, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET,
                            OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, ANTIALIASED_QUALITY, DEFAULT_PITCH, family);
    if (bitmap && pixels && font) {
        const auto oldBitmap = SelectObject(dc, bitmap);
        const auto oldFont = SelectObject(dc, font);
        RECT r{0, 0, image.width, image.height};
        FillRect(dc, &r, static_cast<HBRUSH>(GetStockObject(WHITE_BRUSH)));
        SetTextColor(dc, RGB(0, 0, 0));
        SetBkMode(dc, TRANSPARENT);
        DrawTextW(dc, text, -1, &r, DT_SINGLELINE | DT_VCENTER | DT_CENTER);
        GdiFlush();
        const auto* src = static_cast<const std::uint32_t*>(pixels);
        image.pixels.resize(static_cast<size_t>(image.width) * image.height);
        std::transform(src, src + image.pixels.size(), image.pixels.begin(), [](auto p) { return p | 0xff000000u; });
        SelectObject(dc, oldFont);
        SelectObject(dc, oldBitmap);
    }
    if (font) DeleteObject(font);
    if (bitmap) DeleteObject(bitmap);
    DeleteDC(dc);
    return image;
}

bool check(const Image& image, const wchar_t* expected, const std::wstring& language, ocr::Result& result) {
    const auto start = GetTickCount64();
    std::thread([&] { result = ocr::recognize(image, language); }).join();
    std::wstring actual;
    for (auto c : result.text) if (!std::iswspace(c)) actual += std::towlower(c);
    const bool ok = result.error.empty() && actual.find(expected) != std::wstring::npos;
    std::printf("%s offline OCR language=%ls elapsed=%llu ms chars=%zu\n", ok ? "PASS" : "FAIL",
                result.language.c_str(), GetTickCount64() - start, actual.size());
    if (!ok) {
        const auto& message = result.error.empty() ? result.text : result.error;
        char output[1024]{};
        WideCharToMultiByte(CP_UTF8, 0, message.c_str(), -1, output, sizeof(output), nullptr, nullptr);
        std::printf("synthetic sample result: %s\n", output);
    }
    return ok;
}
} // namespace

int runOCRChecks() {
    if (ocr::recognize({}).error.empty()) return 1;
    const auto english = sample(L"Windows test 2026", L"Segoe UI");
    ocr::Result result;
    bool ok = check(english, L"windowstest2026", {}, result);
    std::printf("installed models:");
    for (const auto& tag : result.languages) std::printf(" %ls", tag.c_str());
    std::printf("\n");
    const auto tags = result.languages;
    for (const auto& tag : tags) if (tag.starts_with(L"en")) {
        ok &= check(english, L"windowstest2026", tag, result);
        break;
    }
    for (const auto& tag : tags) if (tag.starts_with(L"zh")) {
        ok &= check(sample(L"中文识别测试", L"Microsoft YaHei UI"), L"中文识别测试", tag, result);
        break;
    }
    return ok ? 0 : 1;
}

static bool waitForEdit(HWND editor) {
    const auto start = GetTickCount64();
    while (IsWindow(editor) && (GetWindowLongW(editor, GWL_STYLE) & ES_READONLY) &&
           GetTickCount64() - start < 30000) {
        MsgWaitForMultipleObjectsEx(0, nullptr, 100, QS_ALLINPUT, MWMO_INPUTAVAILABLE);
        MSG msg{};
        while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
    return IsWindow(editor) && !(GetWindowLongW(editor, GWL_STYLE) & ES_READONLY);
}

int runOCRWindowChecks() {
    const auto english = sample(L"Windows test 2026", L"Segoe UI");
    if (!english.valid() || ocr::prepare({})) return 1;
    const auto prepared = ocr::prepare(english);
    if (!prepared) return 1;
    const HWND window = ocr::createViewer(nullptr, english, false, prepared);
    if (!window) return 1;
    const HWND editor = FindWindowExW(window, nullptr, L"EDIT", nullptr);
    const HWND languages = FindWindowExW(window, nullptr, L"COMBOBOX", nullptr);
    ShowWindow(window, SW_SHOWNOACTIVATE);
    UpdateWindow(window);
    const bool read = waitForEdit(editor) && GetWindowTextLengthW(editor) > 0 &&
                      languages && SendMessageW(languages, CB_GETCOUNT, 0, 0) > 0;
    wchar_t original[128]{};
    if (read) GetWindowTextW(editor, original, 128);
    bool edit = false;
    if (read) {
        SendMessageW(editor, WM_CHAR, 1, 0); // Ctrl+A handled by our edit control
        SendMessageW(editor, EM_REPLACESEL, TRUE, reinterpret_cast<LPARAM>(L"Edited"));
        wchar_t text[32]{};
        GetWindowTextW(editor, text, 32);
        edit = std::wstring_view(text) == L"Edited";
    }
    if (IsWindow(window)) DestroyWindow(window);
    // A second viewer should immediately receive the same immutable result,
    // including when the previous viewer changed its local text.
    const HWND again = ocr::createViewer(nullptr, english, false, prepared);
    const HWND reader = again ? FindWindowExW(again, nullptr, L"EDIT", nullptr) : nullptr;
    wchar_t reused[128]{};
    const bool cached = reader && GetWindowTextW(reader, reused, 128) > 0 && std::wstring_view(reused) == original;
    if (again) DestroyWindow(again);

    // Matching dimensions alone must never resurrect text after redaction.
    Image blank = english;
    std::fill(blank.pixels.begin(), blank.pixels.end(), 0xffffffffu);
    const HWND changed = ocr::createViewer(nullptr, std::move(blank), false, prepared);
    const HWND empty = changed ? FindWindowExW(changed, nullptr, L"EDIT", nullptr) : nullptr;
    const bool invalidated = waitForEdit(empty) && GetWindowTextLengthW(empty) == 0;
    if (changed) DestroyWindow(changed);
    std::printf("%s OCR prefetch reuse, independent edits and changed pixels\n", cached && invalidated ? "PASS" : "FAIL");
    // Exercise closing a new result before the worker has finished.
    const HWND pending = ocr::createViewer(nullptr, english, false);
    closeOCR();
    const bool ok = read && edit && cached && invalidated && pending && !IsWindow(pending);
    std::printf("%s OCR preview, async completion, edit and close while pending (no clipboard)\n",
                ok ? "PASS" : "FAIL");
    return ok ? 0 : 1;
}
} // namespace snaplite
