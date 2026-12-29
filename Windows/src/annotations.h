#pragma once

#include "capture.h"
#include "drawing.h"

#include <array>
#include <optional>

namespace snaplite {

enum class Tool { Select, Hand, Rectangle, Ellipse, Arrow, Pen, Text, Number, Mosaic, Cover };
using PointF = D2D1_POINT_2F;
using Matrix = D2D1::Matrix3x2F;
inline PointF pointF(POINT p) { return {float(p.x),float(p.y)}; }

struct MarkControls {
    std::array<PointF,5> points{}; // Clockwise from top left, then rotation knob.
    PointF stem{};
    int side{};
    int hit(POINT p,float unit) const;
    bool contains(POINT p,float unit) const;
};

// Original geometry stays in physical desktop pixels, independent of the crop.
// Editing only changes the transform, so repeated rotations don't round points.
struct Mark {
    Tool kind{};
    unsigned color{};
    float stroke{};
    PointF start{}, end{};
    D2D1_RECT_F bounds{};
    std::vector<PointF> path;
    std::wstring text;
    float fontSize{}, wrapWidth{};
    PointF shift{};
    float angle{}, scale=1;

    Matrix transform() const;
    D2D1_RECT_F visualBounds() const;
    bool contains(PointF p,float tolerance) const;
    MarkControls controls(RECT viewport,float unit,int side=-1) const;
    std::array<PointF,5> handles(RECT viewport,float unit) const;
    void transformFrom(const Mark& origin,int handle,PointF anchor,PointF point,
                       RECT box,float unit,bool snapAngle);
    D2D1_RECT_F localBounds() const;
    std::array<PointF,2> arrowWings() const;
};

class Annotations {
public:
    Tool tool=Tool::Select;
    unsigned color=0xF04444;
    int weight=3;
    bool empty() const { return items.empty(); }
    bool canUndo() const { return !past.empty(); }
    bool canRedo() const { return !future.empty(); }
    bool busy() const { return drag!=Drag::None; }
    const std::vector<Mark>& all() const { return items; }
    const Mark* selected() const { return !drawing() && current<items.size()?&items[current]:nullptr; }
    const Mark* hovered() const { return hover<items.size()?&items[hover]:nullptr; }
    bool drawing() const { return drag==Drag::Draw; }
    bool rotating() const { return drag==Drag::Edit && grip==4; }
    bool scaling() const { return drag==Drag::Edit && grip>=0 && grip<4; }
    int rotationSide() const { return rotating()?side:-1; }
    void reconcile(RECT box);
    void choose(Tool next);
    void clear();
    void erase();
    void undo();
    void redo();
    void recolor(unsigned rgb);
    void resizeStroke(int size,float unit);

    struct Target {
        const Mark* item{};
        int handle=-1;
    };
    Target targetAt(POINT p,RECT box,float unit,bool bypass=false) const;
    bool track(POINT p,RECT box,float unit,bool bypass=false);
    bool clearHover() { bool changed=hover!=none; hover=none; return changed; }
    bool overMark(POINT p,float unit) const;
    bool begin(POINT p,RECT box,float unit,bool bypass=false);
    void update(POINT p,RECT box,bool snapAngle);
    void end(POINT p,RECT box,bool snapAngle);
    void cancel();
    bool addText(std::wstring value,POINT p,RECT box,float unit,IDWriteFactory* type);

private:
    enum class Drag { None, Draw, Edit };
    struct Change {
        size_t index;
        std::optional<Mark> before,after;
    };
    static constexpr size_t none=static_cast<size_t>(-1);
    size_t current=none,hover=none;
    std::vector<Mark> items;
    std::vector<Change> past,future;
    Drag drag{};
    PointF anchor{};
    int grip=-1,side=-1;
    float dragUnit=1;
    Mark initial;
    void record(Change change);
    void apply(const Change& change,bool forwards);
    size_t indexAt(POINT p,float unit) const;
};

// One renderer for the on-screen overlay and the final WIC bitmap. Control
// handles and the dimmed frame are drawn separately by the overlay only.
bool paintAnnotations(ID2D1RenderTarget* target,IDWriteFactory* type,ID2D1SolidColorBrush* brush,
                      const Snapshot& desktop,RECT box,const Annotations& annotations);
Image renderSelection(const Snapshot& desktop,RECT box,const Annotations& annotations);
} // namespace snaplite
