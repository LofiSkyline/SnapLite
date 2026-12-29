#include "capture.h"

#include <dwmapi.h>

#include <algorithm>
#include <limits>
#include <new>
#include <string_view>
#include <unordered_set>

namespace snaplite {
namespace {

// Bound both the temporary DIB and the frozen screenshot. Two 8K panels fit.
constexpr std::size_t maxPixels = 64u * 1024 * 1024;

bool validSize(int width, int height) {
    return width > 0 && height > 0 &&
           static_cast<std::size_t>(width) <= maxPixels / static_cast<std::size_t>(height);
}

struct CaptureSurface {
    HDC screen = GetDC(nullptr);
    HDC memory = screen ? CreateCompatibleDC(screen) : nullptr;
    HBITMAP bitmap = nullptr;
    HGDIOBJ previous = nullptr;

    CaptureSurface() = default;
    CaptureSurface(const CaptureSurface&) = delete;
    CaptureSurface& operator=(const CaptureSurface&) = delete;

    ~CaptureSurface() {
        if (previous && previous != HGDI_ERROR) SelectObject(memory, previous);
        if (memory) DeleteDC(memory);
        if (bitmap) DeleteObject(bitmap);
        if (screen) ReleaseDC(nullptr, screen);
    }
};

bool visibleFrame(HWND window, const RECT& desktop, RECT& frame) {
    if (!IsWindowVisible(window) || IsIconic(window)) return false;
    DWORD pid = 0;
    if (!GetWindowThreadProcessId(window, &pid) || pid == GetCurrentProcessId()) return false;
    DWORD cloaked = 0;
    if (SUCCEEDED(DwmGetWindowAttribute(window, DWMWA_CLOAKED, &cloaked, sizeof(cloaked))) && cloaked)
        return false;

    wchar_t name[256]{};
    if (!GetClassNameW(window, name, 256)) return false;
    const std::wstring_view cls(name);
    if (cls == L"Progman" || cls == L"WorkerW" || cls == L"tooltips_class32") return false;
    const auto style = GetWindowLongPtrW(window, GWL_EXSTYLE);
    if (style & WS_EX_LAYERED) {
        if (style & WS_EX_TRANSPARENT) return false;
        DWORD flags = 0;
        BYTE alpha = 255;
        if (GetLayeredWindowAttributes(window, nullptr, &alpha, &flags) && (flags & LWA_ALPHA) && !alpha)
            return false;
    }

    RECT bounds{};
    if (FAILED(DwmGetWindowAttribute(window, DWMWA_EXTENDED_FRAME_BOUNDS, &bounds, sizeof(bounds))) &&
        !GetWindowRect(window, &bounds)) return false;
    return IntersectRect(&frame, &desktop, &bounds) &&
           frame.right - frame.left >= 10 && frame.bottom - frame.top >= 10;
}

void collectWindows(Snapshot& snapshot) {
    const HWND shell = GetShellWindow();
    const HWND desktop = GetDesktopWindow();
    // Z order may change during enumeration. Never revisit a recycled handle.
    std::unordered_set<HWND> visited;
    for (HWND w = GetTopWindow(nullptr); w && visited.insert(w).second; w = GetWindow(w, GW_HWNDNEXT)) {
        RECT frame{};
        if (w != shell && w != desktop && visibleFrame(w, snapshot.bounds, frame)) {
            snapshot.windows.push_back(frame);
        }
    }
}

} // namespace

Snapshot captureDesktop() try {
    const int x = GetSystemMetrics(SM_XVIRTUALSCREEN);
    const int y = GetSystemMetrics(SM_YVIRTUALSCREEN);
    const int width = GetSystemMetrics(SM_CXVIRTUALSCREEN);
    const int height = GetSystemMetrics(SM_CYVIRTUALSCREEN);
    if (!validSize(width, height) || x > std::numeric_limits<LONG>::max() - width ||
        y > std::numeric_limits<LONG>::max() - height) return {};

    Snapshot result;
    result.bounds = {x, y, x + width, y + height};
    {
        CaptureSurface surface;
        if (!surface.memory) return {};
        BITMAPINFO info{};
        info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
        info.bmiHeader.biWidth = width;
        info.bmiHeader.biHeight = -height; // top-down, same origin as the overlay
        info.bmiHeader.biPlanes = 1;
        info.bmiHeader.biBitCount = 32;
        info.bmiHeader.biCompression = BI_RGB;
        void* data = nullptr;
        surface.bitmap = CreateDIBSection(surface.screen, &info, DIB_RGB_COLORS, &data, nullptr, 0);
        if (!surface.bitmap || !data) return {};
        surface.previous = SelectObject(surface.memory, surface.bitmap);
        if (!surface.previous || surface.previous == HGDI_ERROR) return {};
        if (!BitBlt(surface.memory, 0, 0, width, height, surface.screen, x, y, SRCCOPY | CAPTUREBLT) ||
            !GdiFlush()) return {};
        result.image.width = width;
        result.image.height = height;
        result.image.pixels.resize(static_cast<std::size_t>(width) * static_cast<std::size_t>(height));
        // GDI's high byte is undefined. Normalize it before exporting to PNG.
        std::transform(static_cast<const std::uint32_t*>(data),
                       static_cast<const std::uint32_t*>(data) + result.image.pixels.size(),
                       result.image.pixels.begin(), [](std::uint32_t p) { return p | 0xff000000u; });
    }
    collectWindows(result);
    return result;
} catch (const std::bad_alloc&) {
    return {};
}

Image crop(const Snapshot& desktop, RECT region) try {
    const auto& source = desktop.image;
    const RECT& bounds = desktop.bounds;
    if (!source.valid() || !validSize(source.width, source.height) ||
        static_cast<std::int64_t>(bounds.right) - bounds.left != source.width ||
        static_cast<std::int64_t>(bounds.bottom) - bounds.top != source.height) return {};
    RECT clipped{};
    if (!IntersectRect(&clipped, &region, &bounds)) return {};

    Image image;
    image.width = clipped.right - clipped.left;
    image.height = clipped.bottom - clipped.top;
    const auto srcStride = static_cast<std::size_t>(source.width);
    const auto dstStride = static_cast<std::size_t>(image.width);
    const auto rows = static_cast<std::size_t>(image.height);
    image.pixels.resize(dstStride * rows);
    const auto start = static_cast<std::size_t>(clipped.top - bounds.top) * srcStride +
                       static_cast<std::size_t>(clipped.left - bounds.left);
    for (std::size_t row = 0; row < rows; ++row) {
        std::copy_n(source.pixels.data() + start + row * srcStride, dstStride,
                    image.pixels.data() + row * dstStride);
    }
    return image;
} catch (const std::bad_alloc&) {
    return {};
}

RECT windowAt(const Snapshot& desktop, POINT point) {
    if (!PtInRect(&desktop.bounds, point)) return {};
    RECT result{};
    for (const RECT& window : desktop.windows) {
        if (PtInRect(&window, point) && IntersectRect(&result, &desktop.bounds, &window)) return result;
    }
    MONITORINFO info{};
    info.cbSize = sizeof(info);
    const HMONITOR monitor = MonitorFromPoint(point, MONITOR_DEFAULTTONULL);
    if (monitor && GetMonitorInfoW(monitor, &info) && IntersectRect(&result, &desktop.bounds, &info.rcMonitor))
        return result;
    return {};
}

} // namespace snaplite
