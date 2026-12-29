#include "app.h"
#include "ocr.h"

#include <windowsx.h>
#include <algorithm>
#include <cmath>
#include <cwchar>
#include <memory>
#include <utility>

namespace snaplite {
namespace {

constexpr int border = 2;
constexpr UINT_PTR feedbackTimer = 1;
enum Command : UINT { Copy = 1, Save, OCR, OriginalSize, Fit, Opaque, Close };

RECT workArea(POINT pt) {
    MONITORINFO info{};
    info.cbSize = sizeof(info);
    if (GetMonitorInfoW(MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST), &info))
        return info.rcWork;
    return {0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN)};
}

int scaled(int px, double factor) {
    return std::max(1, static_cast<int>(std::lround(px * factor)));
}

struct Pin {
    HWND hwnd{};
    Image image;
    double scale = 1.0;
    double opacity = 1.0;
    // Position of the scaled bitmap relative to the two-pixel inner frame.
    int left = 0, top = 0;
    int width = 0, height = 0;
    bool panning = false;
    POINT grab{};
    wchar_t feedback[48]{};

    void notify(const wchar_t* name, double value) {
        swprintf_s(feedback, L"%ls %d%%", name, static_cast<int>(std::lround(value * 100)));
        if (!SetTimer(hwnd, feedbackTimer, 850, nullptr)) feedback[0] = 0;
        InvalidateRect(hwnd, nullptr, FALSE);
    }

    void zoom(POINT anchor, double requested) {
        const RECT area = workArea(anchor);
        const int maxW = std::max(1, static_cast<int>(area.right - area.left) - 2 * border);
        const int maxH = std::max(1, static_cast<int>(area.bottom - area.top) - 2 * border);
        const double fit = std::min({1.0, 0.85 * maxW / image.width, 0.85 * maxH / image.height});
        const bool reset = requested <= 0 || !width;
        const double next = reset ? fit : std::clamp(requested, std::min(0.1, fit), 8.0);
        if (!reset && next == scale) return;

        POINT local = anchor;
        ScreenToClient(hwnd, &local);
        const double rx = reset ? 0.5 : std::clamp((local.x - border - left) / double(width), 0.0, 1.0);
        const double ry = reset ? 0.5 : std::clamp((local.y - border - top) / double(height), 0.0, 1.0);
        scale = next;
        width = scaled(image.width, scale);
        height = scaled(image.height, scale);
        const int viewW = std::min(maxW, width), viewH = std::min(maxH, height);
        const int w = viewW + 2 * border, h = viewH + 2 * border;
        const int x = std::clamp(int(anchor.x) - int(std::lround(rx * viewW)) - border,
                                 int(area.left), std::max(int(area.left), int(area.right) - w));
        const int y = std::clamp(int(anchor.y) - int(std::lround(ry * viewH)) - border,
                                 int(area.top), std::max(int(area.top), int(area.bottom) - h));
        // Keep the same source pixel under the pointer even when the viewport
        // reaches the edge of the monitor. Pan overflow instead of stretching it.
        left = std::clamp(int(anchor.x) - x - border - int(std::lround(rx * width)), viewW - width, 0);
        top = std::clamp(int(anchor.y) - y - border - int(std::lround(ry * height)), viewH - height, 0);
        SetWindowPos(hwnd, HWND_TOPMOST, x, y, w, h, SWP_NOACTIVATE | SWP_NOCOPYBITS);
        InvalidateRect(hwnd, nullptr, FALSE);
    }

    void setOpacity(double amount) {
        const double next = std::clamp(amount, 0.15, 1.0);
        if (SetLayeredWindowAttributes(hwnd, 0, static_cast<BYTE>(std::lround(next * 255)), LWA_ALPHA))
            opacity = next;
        notify(L"透明度", opacity);
    }

    void paint() const {
        PAINTSTRUCT ps{};
        const HDC dc = BeginPaint(hwnd, &ps);
        if (!dc) return;
        RECT client{};
        GetClientRect(hwnd, &client);
        BITMAPINFO bi{};
        bi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
        bi.bmiHeader.biWidth = image.width;
        bi.bmiHeader.biHeight = -image.height;
        bi.bmiHeader.biPlanes = 1;
        bi.bmiHeader.biBitCount = 32;
        bi.bmiHeader.biCompression = BI_RGB;
        SetStretchBltMode(dc, scale < 1 ? HALFTONE : COLORONCOLOR);
        SetBrushOrgEx(dc, 0, 0, nullptr);
        StretchDIBits(dc, border + left, border + top, width, height,
                      0, 0, image.width, image.height, image.pixels.data(), &bi, DIB_RGB_COLORS, SRCCOPY);

        // The double keyline remains visible on both dark photos and white pages.
        const auto brush = static_cast<HBRUSH>(GetStockObject(DC_BRUSH));
        SetDCBrushColor(dc, RGB(27, 27, 30));
        FrameRect(dc, &client, brush);
        InflateRect(&client, -1, -1);
        SetDCBrushColor(dc, RGB(240, 240, 243));
        FrameRect(dc, &client, brush);
        if (feedback[0]) {
            const HFONT font = static_cast<HFONT>(GetStockObject(DEFAULT_GUI_FONT));
            const auto old = SelectObject(dc, font);
            RECT box{};
            DrawTextW(dc, feedback, -1, &box, DT_SINGLELINE | DT_CALCRECT | DT_NOPREFIX);
            const int bw = box.right + 18, bh = box.bottom + 10;
            if (client.right >= bw + 10 && client.bottom >= bh + 10) {
                box = {client.right - bw - 5, client.bottom - bh - 5, client.right - 5, client.bottom - 5};
                SetDCBrushColor(dc, RGB(26, 26, 29));
                FillRect(dc, &box, brush);
                SetBkMode(dc, TRANSPARENT);
                SetTextColor(dc, RGB(255, 207, 45));
                DrawTextW(dc, feedback, -1, &box, DT_SINGLELINE | DT_CENTER | DT_VCENTER | DT_NOPREFIX);
            }
            SelectObject(dc, old);
        }
        EndPaint(hwnd, &ps);
    }

    void contextMenu(POINT point) {
        const HMENU menu = CreatePopupMenu();
        if (!menu) return;
        AppendMenuW(menu, MF_STRING, Copy, L"复制原图");
        AppendMenuW(menu, MF_STRING, Save, L"另存为 PNG…");
        AppendMenuW(menu, MF_STRING, OCR, L"识别文字");
        AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        AppendMenuW(menu, MF_STRING, OriginalSize, L"原始大小\t100%");
        AppendMenuW(menu, MF_STRING, Fit, L"适应屏幕");
        AppendMenuW(menu, MF_STRING, Opaque, L"恢复不透明");
        AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        AppendMenuW(menu, MF_STRING | MF_DISABLED, 0, L"滚轮缩放 · Ctrl + 滚轮调整透明度");
        RECT r{};
        GetClientRect(hwnd, &r);
        if (width > r.right - 2 * border || height > r.bottom - 2 * border)
            AppendMenuW(menu, MF_STRING | MF_DISABLED, 0, L"按住 Shift 拖动查看放大区域");
        AppendMenuW(menu, MF_STRING, Close, L"关闭贴图\t双击");
        const auto action = TrackPopupMenuEx(menu, TPM_RIGHTBUTTON | TPM_RETURNCMD | TPM_NONOTIFY,
                                             point.x, point.y, hwnd, nullptr);
        DestroyMenu(menu);
        if (!hwnd) return;
        switch (action) {
        case Copy:
            if (!copyImage(hwnd, image)) reportError(hwnd, L"无法复制图片，请稍后重试。");
            break;
        case Save: saveAs(hwnd, image); break;
        case OCR: showOCR(hwnd, image); break;
        case OriginalSize:
        case Fit:
            GetWindowRect(hwnd, &r);
            zoom({r.left + (r.right - r.left) / 2, r.top + (r.bottom - r.top) / 2}, action == Fit ? 0 : 1);
            notify(L"缩放", scale);
            break;
        case Opaque: setOpacity(1); break;
        case Close: DestroyWindow(hwnd); break;
        default: break;
        }
    }
};

// Only the UI thread touches this list. A menu or save dialog can pump nested
// messages, so keep a local reference until its command has finished.
std::vector<std::shared_ptr<Pin>> pins;

LRESULT CALLBACK pinProc(HWND window, UINT msg, WPARAM wp, LPARAM lp) {
    const auto it = std::find_if(pins.begin(), pins.end(), [window](const auto& p) { return p->hwnd == window; });
    if (it == pins.end()) return DefWindowProcW(window, msg, wp, lp);
    const auto p = *it;
    switch (msg) {
    case WM_NCDESTROY:
        p->hwnd = nullptr;
        pins.erase(it);
        break;
    case WM_ERASEBKGND: return 1;
    case WM_PAINT: p->paint(); return 0;
    case WM_MOUSEACTIVATE: return MA_NOACTIVATE;
    case WM_LBUTTONDBLCLK: DestroyWindow(window); return 0;
    case WM_LBUTTONDOWN: {
        RECT r{};
        GetClientRect(window, &r);
        p->panning = (wp & MK_SHIFT) && (p->width > r.right - 2 * border || p->height > r.bottom - 2 * border);
        p->grab = {GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
        if (p->panning) { p->grab.x -= p->left; p->grab.y -= p->top; }
        SetWindowPos(window, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOSIZE);
        SetCapture(window);
        return 0;
    }
    case WM_MOUSEMOVE:
        if (GetCapture() == window && (wp & MK_LBUTTON)) {
            POINT pt{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
            if (p->panning) {
                RECT r{};
                GetClientRect(window, &r);
                p->left = std::clamp(int(pt.x - p->grab.x), std::min(0, int(r.right) - 2 * border - p->width), 0);
                p->top = std::clamp(int(pt.y - p->grab.y), std::min(0, int(r.bottom) - 2 * border - p->height), 0);
                InvalidateRect(window, nullptr, FALSE);
            } else {
                ClientToScreen(window, &pt);
                SetWindowPos(window, nullptr, pt.x - p->grab.x, pt.y - p->grab.y, 0, 0,
                             SWP_NOACTIVATE | SWP_NOZORDER | SWP_NOSIZE);
            }
        }
        return 0;
    case WM_LBUTTONUP:
        if (GetCapture() == window) ReleaseCapture();
        return 0;
    case WM_MOUSEWHEEL: {
        const double delta = double(GET_WHEEL_DELTA_WPARAM(wp)) / WHEEL_DELTA;
        if (GET_KEYSTATE_WPARAM(wp) & MK_CONTROL) p->setOpacity(p->opacity + delta * 0.05);
        else {
            p->zoom({GET_X_LPARAM(lp), GET_Y_LPARAM(lp)}, p->scale * std::pow(1.12, delta));
            p->notify(L"缩放", p->scale);
        }
        return 0;
    }
    case WM_CONTEXTMENU:
        p->contextMenu({GET_X_LPARAM(lp), GET_Y_LPARAM(lp)});
        return 0;
    case WM_TIMER:
        if (wp == feedbackTimer) {
            KillTimer(window, feedbackTimer);
            p->feedback[0] = 0;
            InvalidateRect(window, nullptr, FALSE);
            return 0;
        }
        break;
    case WM_DPICHANGED:
        // One bitmap pixel remains one physical screen pixel at 100%.
        return 0;
    case WM_DISPLAYCHANGE: {
        RECT r{};
        GetWindowRect(window, &r);
        p->zoom({r.left + (r.right - r.left) / 2, r.top + (r.bottom - r.top) / 2}, 0);
        return 0;
    }
    default: break;
    }
    return DefWindowProcW(window, msg, wp, lp);
}

bool registerPin() {
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.style = CS_DBLCLKS;
    wc.lpfnWndProc = pinProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.hCursor = LoadCursorW(nullptr, IDC_HAND);
    wc.hIcon = LoadIconW(wc.hInstance, MAKEINTRESOURCEW(kAppIcon));
    wc.lpszClassName = kPinClass;
    return RegisterClassExW(&wc) || GetLastError() == ERROR_CLASS_ALREADY_EXISTS;
}
} // namespace

HWND showPin(Image image, POINT center) {
    if (!image.valid() || !registerPin()) return nullptr;
    auto p = std::make_shared<Pin>();
    p->image = std::move(image);
    pins.push_back(p);
    p->hwnd = CreateWindowExW(WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW | WS_EX_TOPMOST | WS_EX_LAYERED,
                              kPinClass, L"SnapLite 贴图", WS_POPUP, 0, 0, 1, 1,
                              nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
    if (!p->hwnd) { pins.pop_back(); return nullptr; }
    if (!SetLayeredWindowAttributes(p->hwnd, 0, 255, LWA_ALPHA)) {
        DestroyWindow(p->hwnd);
        return nullptr;
    }
    p->zoom(center, 0);
    ShowWindow(p->hwnd, SW_SHOWNOACTIVATE);
    UpdateWindow(p->hwnd);
    return p->hwnd;
}

void closeLastPin() {
    if (!pins.empty()) DestroyWindow(pins.back()->hwnd);
}

void closeAllPins() {
    while (!pins.empty() && DestroyWindow(pins.back()->hwnd)) {}
}

void setPinsVisible(bool visible) {
    for (const auto& pin : pins) {
        SetWindowPos(pin->hwnd, nullptr, 0, 0, 0, 0,
                     SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                     (visible ? SWP_SHOWWINDOW : SWP_HIDEWINDOW));
    }
}

} // namespace snaplite
