#include "annotations.h"
#include "selection.h"

#include <cmath>
#include <numbers>

namespace snaplite {
namespace {
float distance(PointF a,PointF b) { return std::hypot(a.x-b.x,a.y-b.y); }
float direction(PointF a,PointF b) {
    return std::atan2(b.y-a.y,b.x-a.x)*180.f/std::numbers::pi_v<float>;
}
float segmentDistance(PointF p,PointF a,PointF b) {
    const auto x=b.x-a.x,y=b.y-a.y;
    const float t=std::clamp(((p.x-a.x)*x+(p.y-a.y)*y)/std::max(0.001f,x*x+y*y),0.f,1.f);
    return distance(p,{a.x+t*x,a.y+t*y});
}
PointF midpoint(D2D1_RECT_F r) { return {(r.left+r.right)*.5f,(r.top+r.bottom)*.5f}; }
PointF clampTo(POINT p,RECT r) {
    return {float(std::clamp(p.x,r.left,r.right)),float(std::clamp(p.y,r.top,r.bottom))};
}
}

int MarkControls::hit(POINT p,float unit) const {
    if(distance(pointF(p),points[4])<=11*unit) return 4;
    for(int i=0;i<4;++i) if(distance(pointF(p),points[i])<=8*unit) return i;
    return -1;
}

bool MarkControls::contains(POINT p,float unit) const {
    const auto q=pointF(p);
    if(hit(p,unit)>=0 || segmentDistance(q,stem,points[4])<=11*unit) return true;
    // Project onto the two axes of the editing frame. The margin lets the
    // pointer travel from a thin stroke to a handle without losing hover.
    for(int i:{1,3}) {
        const float x=points[i].x-points[0].x,y=points[i].y-points[0].y;
        const float dot=(q.x-points[0].x)*x+(q.y-points[0].y)*y;
        const float margin=8*unit*std::hypot(x,y);
        if(dot < -margin || dot > x*x+y*y+margin) return false;
    }
    return true;
}

std::array<PointF,2> Mark::arrowWings() const {
    const float length=distance(start,end);
    const float ratio=length<1?0:std::min(.6f,5*stroke/length);
    const float dx=(end.x-start.x)*ratio,dy=(end.y-start.y)*ratio;
    return {PointF{end.x-dx-.52f*dy,end.y-dy+.52f*dx},
            PointF{end.x-dx+.52f*dy,end.y-dy-.52f*dx}};
}

D2D1_RECT_F Mark::localBounds() const {
    auto r=bounds;
    if(kind==Tool::Arrow) for(auto wing:arrowWings()) {
        r.left=std::min(r.left,wing.x); r.right=std::max(r.right,wing.x);
        r.top=std::min(r.top,wing.y); r.bottom=std::max(r.bottom,wing.y);
    }
    const float pad=kind==Tool::Cover || kind==Tool::Mosaic || kind==Tool::Number?0:stroke/2;
    return {r.left-pad,r.top-pad,r.right+pad,r.bottom+pad};
}

Matrix Mark::transform() const {
    const auto c=midpoint(localBounds());
    return Matrix::Scale(scale,scale,c)*Matrix::Rotation(angle,c)*Matrix::Translation(shift.x,shift.y);
}

D2D1_RECT_F Mark::visualBounds() const {
    const auto r=localBounds();
    const auto m=transform();
    const auto c=m.TransformPoint(midpoint(r));
    const float w=(r.right-r.left)*.5f,h=(r.bottom-r.top)*.5f;
    const float x=w*std::abs(m._11)+h*std::abs(m._21);
    const float y=w*std::abs(m._12)+h*std::abs(m._22);
    return {c.x-x,c.y-y,c.x+x,c.y+y};
}

bool Mark::contains(PointF p,float tolerance) const {
    auto inverse=transform();
    if(!inverse.Invert()) return false;
    p=inverse.TransformPoint(p);
    const auto r=localBounds();
    const float margin=tolerance/scale;
    if(p.x<r.left-margin || p.x>r.right+margin || p.y<r.top-margin || p.y>r.bottom+margin)
        return false;
    const float gap=margin+stroke/2;
    switch(kind) {
    case Tool::Arrow:
        for(auto wing:arrowWings()) if(segmentDistance(p,wing,end)<=gap) return true;
        return segmentDistance(p,start,end)<=gap;
    case Tool::Pen:
        for(size_t i=1;i<path.size();++i)
            if(segmentDistance(p,path[i-1],path[i])<=gap) return true;
        return distance(p,start)<=gap;
    case Tool::Ellipse: case Tool::Number: {
        const auto c=midpoint(bounds);
        return std::hypot((p.x-c.x)/(r.right-c.x+margin),(p.y-c.y)/(r.bottom-c.y+margin))<=1;
    }
    default: return true;
    }
}

MarkControls Mark::controls(RECT viewport,float unit,int side) const {
    const auto r=localBounds();
    const auto c=midpoint(r);
    const auto frame=Matrix::Rotation(angle)*Matrix::Translation(c.x+shift.x,c.y+shift.y);
    const float w=std::max(11*unit,(r.right-c.x)*scale+5*unit);
    const float h=std::max(11*unit,(r.bottom-c.y)*scale+5*unit);
    const float arm=25*unit,pad=10*unit;
    const PointF stems[]={{0,-h},{0,h},{w,0},{-w,0},{0,-h},{-w,0}};
    const PointF knobs[]={{0,-h-arm},{0,h+arm},{w+arm,0},{-w-arm,0},{0,-h+arm},{-w+arm,0}};
    // Prefer outward handles, then the interior of a near-full-size shape.
    // A rotation drag supplies the original side, even across a crop edge.
    if(side<0 || side>=6) {
        side=0;
        for(int i=0;i<6;++i) {
            if((i==4 && h<45*unit) || (i==5 && w<45*unit)) continue;
            const auto p=frame.TransformPoint(knobs[i]);
            if(p.x>=viewport.left+pad && p.x<viewport.right-pad &&
               p.y>=viewport.top+pad && p.y<viewport.bottom-pad) { side=i; break; }
        }
    }
    return {{frame.TransformPoint({-w,-h}),frame.TransformPoint({w,-h}),
             frame.TransformPoint({w,h}),frame.TransformPoint({-w,h}),
             frame.TransformPoint(knobs[side])},frame.TransformPoint(stems[side]),side};
}

std::array<PointF,5> Mark::handles(RECT viewport,float unit) const {
    return controls(viewport,unit).points;
}

void Mark::transformFrom(const Mark& origin,int handle,PointF anchor,PointF point,
                         RECT box,float unit,bool snapAngle) {
    shift=origin.shift;
    angle=origin.angle;
    scale=origin.scale;
    const float dx=point.x-anchor.x,dy=point.y-anchor.y;
    if((dx==0 && dy==0) || !std::isfinite(dx) || !std::isfinite(dy)) return;
    const auto rect=origin.visualBounds();
    const auto c=midpoint(rect);
    if(handle==-1) {
        // Allow oversized items to pan between their two aligned edges.
        auto clamp=[](float delta,float first,float last) {
            return std::clamp(std::round(delta),std::min({0.f,first,last}),std::max({0.f,first,last}));
        };
        shift.x+=clamp(dx,box.left-rect.left,box.right-rect.right);
        shift.y+=clamp(dy,box.top-rect.top,box.bottom-rect.bottom);
    } else if(handle==4) {
        if(distance(c,point)<=unit) return;
        float next=angle+direction(c,point)-direction(c,anchor);
        if(snapAngle) next=std::round(next/15.f)*15.f;
        next=std::remainder(next,360.f);
        if(std::abs(next-angle)>.0001f) angle=next;
    } else if(handle>=0 && handle<4) {
        // Scale about the opposite *ink* corner. The five-point UI margin
        // stays constant regardless of the scale of the drawing.
        const auto r=origin.localBounds();
        const auto corner=origin.transform().TransformPoint({
            handle==0 || handle==3?r.left:r.right,handle<2?r.top:r.bottom});
        const float x=corner.x-c.x,y=corner.y-c.y,length2=x*x+y*y;
        if(length2<=0) return;
        const PointF fixed{c.x-x,c.y-y};
        const float extent=std::max(r.right-r.left,r.bottom-r.top)*scale;
        const float minimum=std::min(1.f,8*unit/extent);
        float ratio=std::max(minimum,1+(dx*x+dy*y)/(2*length2));
        auto limit=[&](float length,float room) {
            if(length>.0001f) ratio=std::min(ratio,std::max(1.f,room/length));
        };
        limit(fixed.x-rect.left,fixed.x-box.left);
        limit(rect.right-fixed.x,box.right-fixed.x);
        limit(fixed.y-rect.top,fixed.y-box.top);
        limit(rect.bottom-fixed.y,box.bottom-fixed.y);
        if(std::abs(ratio-1)<.000001f) return;
        scale*=ratio;
        shift.x+=(ratio-1)*x;
        shift.y+=(ratio-1)*y;
    }
}

void Annotations::choose(Tool next) {
    if(busy()) return;
    clearHover();
    tool=next==Tool::Hand && empty()?Tool::Select:next;
    current=tool==Tool::Hand?items.size()-1:none;
}

void Annotations::clear() { *this=Annotations{}; }

void Annotations::record(Change change) {
    if(past.size()>=100) past.erase(past.begin());
    past.push_back(std::move(change));
    future.clear();
}

void Annotations::apply(const Change& change,bool forwards) {
    const auto& value=forwards?change.after:change.before;
    const auto& previous=forwards?change.before:change.after;
    const auto it=items.begin()+change.index;
    if(!value) items.erase(it);
    else if(!previous) items.insert(it,*value);
    else *it=*value;
    clearHover();
    if(tool==Tool::Hand && empty()) tool=Tool::Select;
    // Keep the same selected item across edits, never select its neighbour.
    if(current!=none) {
        if(!value && current==change.index) current=none;
        else if(!value && current>change.index) --current;
        else if(!previous && current>=change.index) ++current;
    }
}

void Annotations::undo() {
    if(busy() || !canUndo()) return;
    apply(past.back(),false);
    future.push_back(std::move(past.back()));
    past.pop_back();
}

void Annotations::redo() {
    if(busy() || !canRedo()) return;
    apply(future.back(),true);
    past.push_back(std::move(future.back()));
    future.pop_back();
}

void Annotations::erase() {
    if(busy() || !selected()) return;
    record({current,items[current],{}});
    apply(past.back(),true);
}

void Annotations::recolor(unsigned rgb) {
    if(busy()) return;
    color=rgb;
    if(selected() && selected()->color!=rgb && selected()->kind!=Tool::Mosaic) {
        auto before=items[current];
        items[current].color=rgb;
        record({current,std::move(before),items[current]});
    }
}

void Annotations::resizeStroke(int size,float unit) {
    if(busy()) return;
    weight=size;
    if(selected() && selected()->stroke!=size*unit && selected()->kind!=Tool::Cover &&
       selected()->kind!=Tool::Number && selected()->kind!=Tool::Text) {
        auto before=items[current];
        items[current].stroke=size*unit;
        record({current,std::move(before),items[current]});
    }
}

void Annotations::reconcile(RECT box) {
    clearHover();
    if(!selected()) return;
    const auto r=selected()->visualBounds();
    if(r.right<=box.left || r.bottom<=box.top || r.left>=box.right || r.top>=box.bottom)
        current=none;
}

Annotations::Target Annotations::targetAt(POINT p,RECT box,float unit,bool bypass) const {
    if(drag==Drag::Edit) return {selected(),grip};
    if(bypass || busy()) return {};
    // Visible handles may extend outside the selection.
    for(auto item:{selected(),hovered()}) if(item) {
        const int hit=item->controls(box,unit).hit(p,unit);
        if(hit>=0) return {item,hit};
    }
    if(!PtInRect(&box,p)) return {};
    const auto index=indexAt(p,unit);
    return index==none?Target{}:Target{&items[index],-1};
}

bool Annotations::track(POINT p,RECT box,float unit,bool bypass) {
    if(busy()) return false;
    if(bypass) return clearHover();
    const auto old=hover;
    const auto target=targetAt(p,box,unit);
    if(target.item) hover=target.item==selected()?none:size_t(target.item-items.data());
    else if(hovered() && !hovered()->controls(box,unit).contains(p,unit)) hover=none;
    return old!=hover;
}

size_t Annotations::indexAt(POINT p,float unit) const {
    // Match the painter's order: solid covers are always the last layer.
    for(bool cover:{true,false}) for(size_t i=items.size();i>0;--i)
        if((items[i-1].kind==Tool::Cover)==cover && items[i-1].contains(pointF(p),5*unit)) return i-1;
    return none;
}
bool Annotations::overMark(POINT p,float unit) const { return indexAt(p,unit)!=none; }

bool Annotations::begin(POINT p,RECT box,float unit,bool bypass) {
    if(busy()) return true;
    anchor=pointF(p);
    const auto target=targetAt(p,box,unit,bypass);
    clearHover();
    if(target.item) {
        current=size_t(target.item-items.data());
        initial=*target.item;
        grip=target.handle;
        dragUnit=unit;
        side=initial.controls(box,unit).side;
        drag=Drag::Edit;
        return true;
    }
    if(!PtInRect(&box,p)) return false;
    current=none;
    if(tool==Tool::Hand) return true;
    if(tool==Tool::Select || tool==Tool::Text) return false;
    Mark m;
    m.kind=tool;
    m.color=color;
    m.stroke=weight*unit;
    m.start=m.end=anchor;
    m.bounds={anchor.x,anchor.y,anchor.x,anchor.y};
    if(tool==Tool::Number) {
        int next=1;
        for(const auto& item:items) if(item.kind==Tool::Number)
            next=std::max(next,_wtoi(item.text.c_str())+1);
        m.text=std::to_wstring(next);
        m.fontSize=(next<100?16.f:12.f)*unit;
        const float r=14*unit;
        m.bounds={anchor.x-r,anchor.y-r,anchor.x+r,anchor.y+r};
    }
    if(tool==Tool::Pen) m.path.push_back(anchor);
    current=items.size();
    items.push_back(std::move(m));
    drag=Drag::Draw;
    return true;
}

void Annotations::update(POINT p,RECT box,bool snapAngle) {
    if(!busy()) return;
    auto& m=items[current];
    const auto q=pointF(p);
    if(drag==Drag::Draw) {
        m.end=clampTo(p,box);
        if(m.kind==Tool::Number) {
            m.shift={m.end.x-anchor.x,m.end.y-anchor.y};
        } else if(m.kind==Tool::Pen) {
            if(distance(m.path.back(),m.end)<1) return;
            m.path.push_back(m.end);
            m.bounds={std::min(m.bounds.left,m.end.x),std::min(m.bounds.top,m.end.y),
                      std::max(m.bounds.right,m.end.x),std::max(m.bounds.bottom,m.end.y)};
        } else {
            m.bounds={std::min(anchor.x,m.end.x),std::min(anchor.y,m.end.y),
                      std::max(anchor.x,m.end.x),std::max(anchor.y,m.end.y)};
        }
        return;
    }
    m.transformFrom(initial,grip,anchor,q,box,dragUnit,snapAngle);
}

void Annotations::end(POINT p,RECT box,bool snapAngle) {
    if(!busy()) return;
    update(p,box,snapAngle);
    auto& m=items[current];
    if(drag==Drag::Draw) {
        const bool keep=m.kind==Tool::Number || m.kind==Tool::Pen ||
            (m.kind==Tool::Arrow?distance(m.start,m.end)>=3:
             (m.bounds.right-m.bounds.left>=2 && m.bounds.bottom-m.bounds.top>=2));
        if(keep) record({current,{},m});
        else items.pop_back();
        current=none;
    } else if(m.angle!=initial.angle || m.scale!=initial.scale || distance(m.shift,initial.shift)>0) {
        record({current,std::move(initial),m});
    }
    initial={};
    drag=Drag::None;
}

void Annotations::cancel() {
    if(!busy()) return;
    if(drag==Drag::Draw) { items.pop_back(); current=none; }
    else items[current]=std::move(initial);
    drag=Drag::None;
}

} // namespace snaplite
