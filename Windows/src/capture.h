#pragma once
#include "image.h"

namespace snaplite {

// All rectangles use virtual desktop coordinates, including negative origins.
// Right and bottom are exclusive. Windows are ordered front to back.
struct Snapshot {
    RECT bounds{};
    Image image;
    std::vector<RECT> windows;
};

Snapshot captureDesktop();
Image crop(const Snapshot& desktop, RECT region);
RECT windowAt(const Snapshot& desktop, POINT point);

} // namespace snaplite
