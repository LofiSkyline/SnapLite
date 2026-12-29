#pragma once
#include <windows.h>
#include <algorithm>
#include <cmath>

namespace snaplite {

inline int width(RECT r) noexcept { return static_cast<int>(r.right - r.left); }
inline int height(RECT r) noexcept { return static_cast<int>(r.bottom - r.top); }
inline POINT center(RECT r) noexcept { return {r.left + width(r) / 2, r.top + height(r) / 2}; }
inline RECT between(POINT a, POINT b) noexcept {
    return {std::min(a.x, b.x), std::min(a.y, b.y), std::max(a.x, b.x), std::max(a.y, b.y)};
}
inline bool valid(RECT r) noexcept { return width(r) > 0 && height(r) > 0; }

enum Edge : unsigned { Outside=0, Left=1, Top=2, Right=4, Bottom=8, Inside=16 };

inline unsigned hitEdge(RECT box, POINT p, int tolerance) noexcept {
    if (!valid(box) || p.x < box.left-tolerance || p.x > box.right+tolerance ||
        p.y < box.top-tolerance || p.y > box.bottom+tolerance) return Outside;
    const int tx = std::min(tolerance, width(box)/3), ty = std::min(tolerance, height(box)/3);
    unsigned edge = p.x <= box.left+tx ? Left : p.x >= box.right-tx ? Right : Outside;
    edge |= p.y <= box.top+ty ? Top : p.y >= box.bottom-ty ? Bottom : Outside;
    return edge ? edge : Inside;
}

// Coordinates are always absolute desktop pixels, even on a secondary display.
struct Selection {
    RECT desktop{}, box{}, original{}, candidate{};
    POINT anchor{};
    unsigned edge{};
    int threshold{4};
    bool active{}, dragged{};

    void begin(POINT point, RECT hovered, int tolerance, int slop) noexcept {
        active = true;
        dragged = false;
        original = box;
        anchor = point;
        candidate = hovered;
        threshold = slop;
        edge = hitEdge(box, point, tolerance);
    }

    void update(POINT point) noexcept {
        if (!active) return;
        LONG dx = point.x - anchor.x, dy = point.y - anchor.y;
        if (!dragged && std::hypot(dx, dy) < threshold) return;
        dragged = true;
        box = original;
        if (!edge) {
            point.x = std::clamp(point.x, desktop.left, desktop.right);
            point.y = std::clamp(point.y, desktop.top, desktop.bottom);
            box = between(anchor, point);
        } else if (edge == Inside) {
            OffsetRect(&box, std::clamp(dx, desktop.left-box.left, desktop.right-box.right),
                       std::clamp(dy, desktop.top-box.top, desktop.bottom-box.bottom));
        } else {
            if (edge & Left) box.left = std::clamp(box.left+dx, desktop.left, box.right-1);
            if (edge & Right) box.right = std::clamp(box.right+dx, box.left+1, desktop.right);
            if (edge & Top) box.top = std::clamp(box.top+dy, desktop.top, box.bottom-1);
            if (edge & Bottom) box.bottom = std::clamp(box.bottom+dy, box.top+1, desktop.bottom);
        }
    }

    void finish(POINT point) noexcept {
        if (!active) return;
        update(point);
        active = false;
        if (!dragged) {
            if (valid(original)) {
                box = {std::min(original.left, anchor.x), std::min(original.top, anchor.y),
                       std::max(original.right, anchor.x+1), std::max(original.bottom, anchor.y+1)};
            } else box = candidate;
        } else if (!edge && (width(box) < 3 || height(box) < 3)) {
            box = original;
        }
        RECT clipped{};
        IntersectRect(&clipped, &box, &desktop);
        box = clipped;
    }
    void abortDrag() noexcept { if (active) box = original; active = false; }
};
} // namespace snaplite
