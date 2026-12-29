#include "snap.h"
#include "selection.h"

namespace snaplite {
namespace {
bool contains(const SnapChoices& hits, const RECT& target) {
    return std::any_of(hits.boxes.begin(),hits.boxes.end(),[&](const RECT& r){return EqualRect(&r,&target);});
}

bool ordered(const SnapChoices& hits, POINT p) {
    if (hits.preferred >= hits.boxes.size()) return false;
    int last = 0;
    for (auto r : hits.boxes) {
        const auto area = width(r)*height(r);
        if (area < last || !PtInRect(&r,p)) return false;
        last = area;
    }
    return true;
}

bool scene(int scale) {
    const auto rect = [=](LONG x, LONG y, LONG w, LONG h) {
        return RECT{x*scale,y*scale,(x+w)*scale,(y+h)*scale};
    };
    const RECT front = rect(-460,-260,420,240);
    const RECT card = rect(-430,-230,304,170);
    Snapshot desktop;
    desktop.bounds = rect(-500,-300,500,300);
    desktop.windows = {front};
    desktop.image = {500*scale,300*scale,std::vector<std::uint32_t>(500u*300*scale*scale,0xfffafafau)};
    const auto paint = [&](RECT r, std::uint32_t color) {
        for (LONG y = r.top; y < r.bottom; ++y)
            for (LONG x = r.left; x < r.right; ++x)
                desktop.image.pixels[(y-desktop.bounds.top)*desktop.image.width+x-desktop.bounds.left] = color;
    };
    const POINT empty{-200*scale,-100*scale};
    const POINT body{-360*scale,-184*scale};
    const auto choices = [&](POINT p){return snapChoices(desktop,p,96*scale);};
    const auto plain = choices(empty);
    if (!ordered(plain,empty) || !EqualRect(&plain.boxes[plain.preferred],&front)) return false;
    paint(card,0xfff3f3f3u);
    auto hits = choices(empty);
    if (!ordered(hits,empty) || !EqualRect(&hits.boxes[hits.preferred],&card)) return false;

    // Two aligned lines with a short last line. A third, separated line is
    // outside the paragraph. No OCR, font, display capture or clipboard needed.
    for (int y : {-190,-170,-124}) {
        for (int i = 0; i < (y == -170 ? 8 : 12); ++i)
            paint(rect(-400+i*9,y,6,12),0xff393939u);
    }
    hits = choices(body);
    if (!ordered(hits,body) || !contains(hits,front) || !contains(hits,card)) return false;
    const auto line = rect(-403,-193,111,18), para = hits.boxes[hits.preferred];
    if (!contains(hits,line) || para.top > -190*scale ||
        para.bottom < -158*scale || para.bottom > -146*scale || para.left < -410*scale) return false;
    const auto divider = rect(-410,-175,160,1);
    paint(divider,0xffc0c0c0u);
    hits = choices(body);
    if (!ordered(hits,body) || !EqualRect(&hits.boxes[hits.preferred],&line) || contains(hits,para)) return false;
    paint(divider,0xfff3f3f3u);

    // A narrow front window overlaps the card and the beginning of the text.
    // It must not change which window owns the still visible pointer.
    const RECT covering = rect(-430,-230,55,170);
    desktop.windows.insert(desktop.windows.begin(),covering);
    hits = choices(body);
    if (!ordered(hits,body) || contains(hits,line) || contains(hits,para) || contains(hits,card) ||
        !EqualRect(&hits.boxes[hits.preferred],&front)) return false;
    const POINT covered = center(covering);
    hits = choices(covered);
    if (!ordered(hits,covered) || contains(hits,front) || !contains(hits,covering)) return false;
    desktop.image.pixels.pop_back();
    hits = choices(body);
    return ordered(hits,body) && EqualRect(&hits.boxes[hits.preferred],&front) &&
           choices({10,10}).boxes.empty();
}
} // namespace

bool runSnapChecks() {
    return scene(1) && scene(2);
}

} // namespace snaplite
