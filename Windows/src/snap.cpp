#include "snap.h"
#include "selection.h"

#include <algorithm>
#include <cstdint>

namespace snaplite {
namespace {

std::int64_t area(RECT r) {
    return std::int64_t(width(r)) * height(r);
}

int difference(std::uint32_t a, std::uint32_t b) {
    int delta = 0;
    for (int shift : {0, 8, 16})
        delta = std::max(delta, std::abs(int((a >> shift) & 255) - int((b >> shift) & 255)));
    return delta;
}

struct Probe {
    const Snapshot& frame;
    POINT point;
    RECT window;
    int step; // Approximately one DIP. Card edges are tested at full resolution.

    std::uint32_t pixel(LONG x, LONG y) const {
        return frame.image.pixels[std::size_t(y - frame.bounds.top) * frame.image.width + (x - frame.bounds.left)];
    }

    // Look for a short list of possible sides on either side of the pointer.
    // An edge is the coordinate of the first pixel on its right or below.
    std::uint32_t sample(bool vertical, LONG edge, LONG offset) const {
        return vertical ? pixel(edge, offset) : pixel(offset, edge);
    }

    bool boundary(bool vertical, LONG edge, LONG a, LONG b) const {
        const auto mid = a + (b-a)/2;
        const auto before = sample(vertical, edge-1, mid);
        const auto after = sample(vertical, edge, mid);
        if (difference(before, after) < 5) return false;
        int matches = 0;
        for (int i = 1; i <= 9; ++i) {
            const auto pos = a + (b-a)*i/10;
            const auto l = sample(vertical, edge-1, pos);
            const auto r = sample(vertical, edge, pos);
            if (difference(l,r) >= 5 && difference(l,before) <= 12 && difference(r,after) <= 12) ++matches;
        }
        return matches >= 7;
    }

    std::vector<LONG> sides(bool vertical, int dir) const {
        const LONG origin = vertical ? point.x : point.y;
        const LONG cross = vertical ? point.y : point.x;
        const LONG a = std::max(cross - 11*step, vertical ? window.top : window.left);
        const LONG b = std::min(cross + 11*step, vertical ? window.bottom : window.right);
        const LONG lo = vertical ? window.left : window.top;
        const LONG hi = vertical ? window.right : window.bottom;
        std::vector<LONG> hits;
        for (LONG x = origin + (dir > 0); x > lo && x < hi && std::abs(x-origin) <= 800*step; x += dir) {
            if (!boundary(vertical,x,a,b)) continue;
            if (!hits.empty() && std::abs(x-hits.back()) <= 2*step) hits.back() = x;
            else if (hits.size() < 5) hits.push_back(x);
            else break;
        }
        return hits;
    }

    RECT card() const {
        const auto left = sides(true,-1), right = sides(true,1);
        if (left.empty() || right.empty()) return {};
        const auto top = sides(false,-1), bottom = sides(false,1);
        RECT best{};
        for (LONG l : left) for (LONG r : right) {
            if (r-l < 24*step) continue;
            for (LONG t : top) for (LONG b : bottom) {
                const RECT box{l,t,r,b};
                if (b-t < 16*step || (valid(best) && area(box) >= area(best))) continue;
                // Confirm all four sides across their actual span. A nearby
                // separator, piece of text or differently sized tile won't do.
                if (boundary(true,l,t,b) && boundary(true,r,t,b) &&
                    boundary(false,t,l,r) && boundary(false,b,l,r)) best = box;
            }
        }
        return best;
    }

    // Group character edges into runs, bridging spaces but stopping at a gutter.
    // Never present the edge of the bounded search as the end of a long line.
    RECT row(RECT scope, LONG anchor, LONG top, LONG bottom) const {
        const LONG lo = std::max(scope.left+step, anchor-800*step);
        const LONG hi = std::min(scope.right, anchor+800*step);
        LONG left = 0, right = 0;
        int count = 0;
        for (LONG x = lo; x < hi; x += step) {
            bool edge = false;
            for (LONG y = top; y < bottom; y += step) {
                if (difference(pixel(x-step,y),pixel(x,y)) >= 18) { edge = true; break; }
            }
            if (!edge) continue;
            if (count && x-right > 14*step) {
                if (right >= anchor-3*step) break;
                count = 0;
            }
            if (!count) left = x;
            right = x;
            ++count;
        }
        if (count < 5 || left > anchor+3*step || right < anchor-3*step ||
            right-left < std::max(22L*step,(bottom-top)*3/2) ||
            left <= lo+step || right >= hi-2*step) return {};
        return {left,top,right,bottom};
    }

    // Vertical projection near one x coordinate finds line bands without
    // scanning the whole screen. Reprobe at the left margin for ragged text.
    std::vector<RECT> lines(RECT scope, LONG anchor, int radius) const {
        const LONG lo = std::max(scope.left+step,anchor-24*step);
        const LONG hi = std::min(scope.right,anchor+24*step);
        const LONG start = std::max(scope.top,point.y-radius*step);
        const LONG stop = std::min(scope.bottom,point.y+radius*step);
        std::vector<RECT> rows;
        LONG top = start, bottom = start;
        for (LONG y = start; y < stop; y += step) {
            int changes = 0;
            for (LONG x = lo; x < hi; x += step) {
                if (difference(pixel(x-step,y),pixel(x,y)) >= 18 && ++changes >= 3) break;
            }
            if (changes >= 3) {
                if (top == bottom) top = y;
                bottom = y+step;
            } else if (top != bottom && y >= bottom+step) {
                if (top > start && bottom-top >= 5*step && bottom-top <= 40*step) {
                    auto line = row(scope,anchor,top,bottom);
                    if (valid(line)) rows.push_back(line);
                }
                top = bottom;
            }
        }
        return rows;
    }

    RECT paragraph(RECT scope, RECT first) const {
        const auto rows = lines(scope,first.left+12*step,220);
        RECT result = first;
        int count = 1;
        auto aligned = [&](RECT r, LONG from, LONG to) {
            if (to < from || to-from > std::min(16*step,height(first)+2*step) ||
                std::abs(r.left-first.left) > 10*step ||
                std::min(height(r),height(first))*5 < std::max(height(r),height(first))*3) return false;
            // A thin separator denotes distinct rows, even with matching margins.
            for (LONG y = from+step; y < to; ++y)
                if (boundary(false,y,std::max(r.left,first.left),std::min(r.right,first.right))) return false;
            return true;
        };
        for (auto i = rows.rbegin(); i != rows.rend(); ++i) {
            if (i->bottom > first.top) continue;
            if (!aligned(*i,i->bottom,result.top)) break;
            UnionRect(&result,&result,&*i);
            ++count;
        }
        for (const auto& r : rows) {
            if (r.top < first.bottom) continue;
            if (!aligned(r,result.bottom,r.top)) break;
            UnionRect(&result,&result,&r);
            ++count;
        }
        if (count < 2 || count > 16) return {};
        InflateRect(&result,4*step,4*step);
        IntersectRect(&result,&result,&scope);
        return result;
    }
};
} // namespace

SnapChoices snapChoices(const Snapshot& desktop, POINT point, int dpi) {
    SnapChoices result;
    const auto front = windowAt(desktop,point);
    if (!valid(front)) return result;
    RECT preferred = front;
    result.boxes.push_back(front);
    MONITORINFO monitor{};
    monitor.cbSize = sizeof(monitor);
    RECT display{};
    if (GetMonitorInfoW(MonitorFromPoint(point,MONITOR_DEFAULTTONULL),&monitor) &&
        IntersectRect(&display,&monitor.rcMonitor,&desktop.bounds) && !EqualRect(&front,&display))
        result.boxes.push_back(display);

    const auto owner = std::find_if(desktop.windows.begin(),desktop.windows.end(),
        [&](const RECT& r) { return PtInRect(&r,point); });
    const int step = (std::clamp(dpi,96,480)+48)/96;
    auto add = [&](const RECT& r) {
        if (!PtInRect(&r,point)) return false;
        // A visible sliver of an occluded target is not enough to select the
        // hidden part. The exact window and screen remain available on wheel.
        RECT overlap{};
        for (auto i = desktop.windows.begin(); i != owner; ++i)
            if (IntersectRect(&overlap,&r,&*i)) return false;
        for (const auto& box : result.boxes)
            if (std::abs(r.left-box.left) <= 2*step && std::abs(r.top-box.top) <= 2*step &&
                std::abs(r.right-box.right) <= 2*step && std::abs(r.bottom-box.bottom) <= 2*step) return false;
        result.boxes.push_back(r);
        return true;
    };
    const auto& image = desktop.image;
    if (image.valid() && std::int64_t(desktop.bounds.right)-desktop.bounds.left == image.width &&
        std::int64_t(desktop.bounds.bottom)-desktop.bounds.top == image.height) {
        const Probe probe{desktop,point,front,step};
        const RECT card = probe.card();
        if (add(card)) preferred = card;
        const RECT scope = valid(card) ? card : front;
        for (auto line : probe.lines(scope,point.x,52)) {
            if (point.y < line.top-6*step || point.y >= line.bottom+6*step) continue;
            const auto paragraph = probe.paragraph(scope,line);
            InflateRect(&line,3*step,3*step);
            IntersectRect(&line,&line,&scope);
            if (add(line) && (!valid(card) || height(card) > 48*step)) preferred = line;
            if (add(paragraph)) preferred = paragraph;
            if (PtInRect(&line,point) || PtInRect(&paragraph,point)) break;
        }
    }
    std::sort(result.boxes.begin(),result.boxes.end(),[](RECT a, RECT b){ return area(a) < area(b); });
    for (std::size_t i = 0; i < result.boxes.size(); ++i)
        if (EqualRect(&result.boxes[i],&preferred)) result.preferred = i;
    return result;
}

} // namespace snaplite
