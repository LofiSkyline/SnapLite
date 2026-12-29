#include "selection.h"

namespace snaplite {

bool runSelectionChecks() {
    Selection selection;
    selection.desktop = {-800, -180, 1200, 860};
    const RECT initial{-260, 60, 140, 280};
    const auto matches = [&](RECT expected) { return EqualRect(&selection.box, &expected) != FALSE; };
    const auto begin = [&](POINT point) { selection.begin(point, {}, 5, 4); };
    const auto click = [&](POINT point) { begin(point); selection.finish(point); };

    // Hover clicks use the candidate frozen at mouse-down, despite slight jitter.
    selection.begin({-40, 100}, initial, 5, 4);
    selection.update({-38, 103});
    if (!selection.active || selection.dragged || valid(selection.box)) return false;
    selection.finish({-37, 102});
    if (selection.active || !matches(initial)) return false;
    click({0, 120});
    if (!matches(initial)) return false;

    // Without a candidate, a click leaves the canvas free for manual selection.
    selection.box = {};
    click({-420, 30});
    if (valid(selection.box)) return false;
    selection.begin({140, 280}, selection.desktop, 5, 4);
    selection.update({136, 280});
    if (!selection.dragged) return false;
    selection.finish({-260, 60});
    if (!matches(initial) || width(selection.box) != 400 || height(selection.box) != 220) return false;

    // Moving a box across the origin clamps each axis without squeezing it.
    begin(center(initial));
    if (selection.edge != Inside) return false;
    selection.update({-2000, -1000});
    if (!matches({-800, -180, -400, 40})) return false;
    selection.update({2000, 2000});
    if (!matches({800, 640, 1200, 860})) return false;
    selection.finish({-30, 150});
    if (!matches({-230, 40, 170, 260})) return false;

    // Grab a corner just outside the drawn border. Keep the opposite corner fixed.
    begin({-234, 37});
    if (selection.edge != (Left | Top)) return false;
    selection.finish({-274, -3});
    if (!matches({-270, 0, 170, 260})) return false;
    begin({170, 130});
    if (selection.edge != Right) return false;
    selection.finish({3000, -140});
    if (!matches({-270, 0, 1200, 260})) return false;
    begin({1200, 260});
    selection.finish({-700, -100});
    if (!matches({-270, 0, -269, 1})) return false;

    // The right and bottom edges are exclusive. Include the clicked pixel.
    selection.box = initial;
    begin({225, 340});
    selection.finish({226, 338});
    if (!matches({-260, 60, 226, 341})) return false;
    click({-380, -120});
    if (!matches({-380, -120, 226, 341})) return false;
    click({229, 120});
    if (!matches({-380, -120, 230, 341})) return false;
    click({1199, 859});
    if (!matches({-380, -120, 1200, 860})) return false;

    // Crossing the drag threshold once is enough, even if the cursor returns.
    selection.box = initial;
    begin({-400, -100});
    selection.update({250, 325});
    selection.finish({-399, -99});
    if (!selection.dragged || !matches(initial)) return false;
    begin({-400, -100});
    selection.finish({-398, 140});
    if (!matches(initial)) return false;
    begin({-400, -100});
    selection.update({250, 325});
    if (!matches({-400, -100, 250, 325})) return false;
    selection.abortDrag();
    selection.finish({300, 400});
    if (selection.active || !matches(initial)) return false;

    // A valid outside drag can be completed by mouse-up alone, even off-screen.
    begin({550, 600});
    selection.finish({-950, -270});
    if (!matches({-800, -180, 550, 600})) return false;
    begin({550, 250});
    selection.update({700, 250});
    selection.abortDrag();
    if (!matches({-800, -180, 550, 600})) return false;
    selection.box = {};
    selection.begin({220, 30}, initial, 5, 4);
    selection.update({400, 320});
    selection.abortDrag();
    return !selection.active && !valid(selection.box);
}

} // namespace snaplite
