#pragma once
#include "capture.h"

namespace snaplite {

struct SnapChoices {
    std::vector<RECT> boxes; // Smallest to largest, in physical desktop coordinates.
    std::size_t preferred{};
};

// Run after the pointer settles, on the already-frozen screenshot.
SnapChoices snapChoices(const Snapshot& desktop, POINT point, int dpi);

} // namespace snaplite
