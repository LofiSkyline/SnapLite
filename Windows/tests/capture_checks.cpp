#include "capture.h"

#include <limits>

namespace snaplite {

// Pure geometry and pixel checks. No capture or clipboard access is required.
bool runCaptureChecks() {
    Snapshot desktop;
    desktop.bounds = {-3, -2, 2, 2};
    desktop.image.width = 5;
    desktop.image.height = 4;
    for (std::uint32_t i = 0; i < 20; ++i) desktop.image.pixels.push_back(0xff000000u | i);

    const auto across = crop(desktop, {-2, -1, 1, 1});
    if (!across.valid() || across.width != 3 || across.height != 2 ||
        across.pixels != std::vector<std::uint32_t>{
            0xff000006u, 0xff000007u, 0xff000008u, 0xff00000bu, 0xff00000cu, 0xff00000du}) return false;
    const auto partial = crop(desktop, {-8, -12, -1, 0});
    if (!partial.valid() || partial.width != 2 || partial.height != 2 ||
        partial.pixels.front() != 0xff000000u || partial.pixels.back() != 0xff000006u) return false;
    const auto last = crop(desktop, {1, 1, 50, 50});
    if (!last.valid() || last.pixels.size() != 1 || last.pixels[0] != 0xff000013u) return false;
    const auto full = crop(desktop, desktop.bounds);
    if (full.pixels != desktop.image.pixels || crop(desktop, {-4, -2, -3, 1}).valid() ||
        crop(desktop, {0, 0, 1, 0}).valid() || crop(desktop, {1, 1, -1, -1}).valid()) return false;

    // The foreground rectangle is larger and extends beyond the captured display.
    desktop.windows = {{-6, -4, 1, 4}, {-1, -1, 2, 1}};
    const RECT expectedFront{-3, -2, 1, 2};
    const RECT overlap = windowAt(desktop, {0, 0});
    const RECT exposed = windowAt(desktop, {1, 0});
    const RECT outside = windowAt(desktop, {2, 0});
    if (!EqualRect(&overlap, &expectedFront) || !EqualRect(&exposed, &desktop.windows[1]) ||
        !IsRectEmpty(&outside)) return false;

    const RECT validBounds = desktop.bounds;
    desktop.bounds.left = std::numeric_limits<LONG>::min();
    if (crop(desktop, validBounds).valid()) return false;
    desktop.bounds = validBounds;
    desktop.image.pixels.pop_back();
    return !crop(desktop, validBounds).valid();
}

} // namespace snaplite
