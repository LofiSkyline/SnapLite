#include "toolbar.h"
#include <array>

namespace snaplite {
namespace {
struct ItemSpec { Button id; Tool tool; const wchar_t* tip; };
using enum Button;
constexpr ItemSpec tools[]={
    {Hand,Tool::Hand,L"连续编辑  H · 也可直接拖动批注"},
    {Rectangle,Tool::Rectangle,L"矩形  R"},{Ellipse,Tool::Ellipse,L"椭圆  E"},
    {Arrow,Tool::Arrow,L"箭头  A"},{Pen,Tool::Pen,L"画笔  B"},
    {Text,Tool::Text,L"文字  T · 回车确认，Shift + 回车换行"},
    {Number,Tool::Number,L"序号  N"},{Mosaic,Tool::Mosaic,L"马赛克  M"},
    {Cover,Tool::Cover,L"实色遮挡  X"},{Color,Tool::Select,L"选择颜色"},
    {Weight,Tool::Select,L"切换粗细"},{Undo,Tool::Select,L"撤销  Ctrl + Z"},
    {Redo,Tool::Select,L"重做  Ctrl + Y"},{OCR,Tool::Select,L"识别文字  O"},
    {Pin,Tool::Select,L"贴图  P"},{Save,Tool::Select,L"保存 PNG  Ctrl + S"},
    {Cancel,Tool::Select,L"退出截屏  Esc"},{Copy,Tool::Select,L"复制  Enter"}
};
constexpr unsigned palette[]={0xF04444,yellow,0x3696FF,0x28BF86,ink,paper};
constexpr int buttonWidth(Button id) {
    if(id==Copy) return 60;
    if(id==Pin || id==Save || id==OCR) return 46;
    return 34;
}
constexpr bool separator(Button id) { return id==Color || id==Undo || id==OCR; }

void icon(Drawing& draw,Button id,RECT r,int dpi,unsigned color,int weight,unsigned rgb) {
    const auto c=center(r);
    const float u=float(dpi)/96;
    auto* t=draw.target.Get();
    auto pt=[&](float x,float y)->PointF { return {c.x+x*u,c.y+y*u}; };
    auto line=[&](float x,float y,float x2,float y2,float w=1.7f) {
        t->DrawLine(pt(x,y),pt(x2,y2),draw.color(color),u*w);
    };
    auto rect=[&](float x,float y,float w,float h) {
        return D2D1::RectF(c.x+x*u,c.y+y*u,c.x+(x+w)*u,c.y+(y+h)*u);
    };
    auto round=[&](float radius,unsigned fill) {
        t->FillEllipse(D2D1::Ellipse(pt(0,0),radius*u,radius*u),draw.color(fill));
    };
    auto label=[&](const wchar_t* text,int size=13) {
        draw.text(text,r,MulDiv(size,dpi,96),color,true);
    };
    switch(id) {
    case Hand:
        for(int i=0;i<4;++i) line(-4.f+3*i,1,-4.f+3*i,-8.f+std::abs(1-i)*1.5f);
        line(-4,-6.5f,-4,2); line(-4,2,-8,-1); line(-8,-1,-8,1);
        line(-8,1,-3,8); line(-3,8,4,8); line(4,8,7,2); line(7,2,7,-3);
        break;
    case Rectangle: t->DrawRectangle(rect(-8,-6,16,12),draw.color(color),1.7f*u); break;
    case Ellipse: t->DrawEllipse(D2D1::Ellipse(pt(0,0),8*u,6*u),draw.color(color),1.7f*u); break;
    case Arrow: line(-7,7,7,-7); line(-1,-7,7,-7); line(7,-7,7,1); break;
    case Pen: line(-6,6,5,-5,4); line(6,-6,8,-8,4); line(-8,8,-6,6,2); break;
    case Text: line(-7,-6,7,-6,2); line(0,-6,0,7,2); line(-4,7,4,7,2); break;
    case Number:
        t->DrawEllipse(D2D1::Ellipse(pt(0,0),8.5f*u,8.5f*u),draw.color(color),1.5f*u);
        label(L"1",11); break;
    case Mosaic:
        for(int y=-1;y<=1;++y) for(int x=-1;x<=1;++x)
            t->FillRectangle(rect(x*5.f-2,y*5.f-2,4,4),draw.color(color,(x+y)%2?0.45f:1.f));
        break;
    case Cover: t->FillRectangle(rect(-8,-6,16,12),draw.color(color)); break;
    case Color: round(9,paper); round(7,rgb); break;
    case Weight: line(-8,0,8,0,float(weight)); break;
    case Undo: case Redo: {
        const float s=id==Undo?1.f:-1.f;
        line(-8*s,-2,3*s,-2); line(-8*s,-2,-3*s,-7); line(-8*s,-2,-3*s,3);
        line(3*s,-2,7*s,1); line(7*s,1,7*s,4); line(7*s,4,4*s,7); line(4*s,7,0,7);
        break;
    }
    case OCR: label(L"识字"); break;
    case Save: label(L"保存"); break;
    case Pin: label(L"贴图"); break;
    case Cancel: line(-5,-5,5,5); line(-5,5,5,-5); break;
    case Copy: label(L"复制"); break;
    default:
        if(id>=Red && id<=White) {
            auto swatch=palette[int(id)-int(Red)];
            if(swatch==rgb) round(11,yellow);
            round(9,0x565760);
            round(8,swatch);
        }
    }
}
}

Tool drawingTool(Button id) {
    for(const auto& item:tools) if(item.id==id) return item.tool;
    return Tool::Select;
}

void Toolbar::layout(RECT selection,RECT area,int scale,const Annotations& notes) {
    dpi=scale;
    RECT visible{};
    if(!IntersectRect(&visible,&selection,&area)) visible=selection;
    items.clear();
    int x=5,y=5,maxX=0;
    const auto room=MulDiv(width(area),96,dpi)-16;
    for(const auto& item:tools) {
        const auto id=item.id;
        if(id==Button::Hand && notes.empty()) continue;
        const int w=buttonWidth(id);
        if(separator(id)) x+=9;
        if(x+w+5>room && x>5) { x=5; y+=36; }
        items.push_back({id,{px(x),px(y),px(x+w),px(y+32)}});
        x+=w+1;
        maxX=std::max(maxX,x+4);
    }
    const LONG w=px(maxX),h=px(y+37),gap=px(8);
    const LONG left=std::clamp(center(visible).x-w/2,area.left+gap,std::max(area.left+gap,area.right-w-gap));
    LONG top=visible.bottom+gap;
    if(top+h>area.bottom-gap) top=visible.top-h-gap;
    if(top<area.top+gap) top=area.bottom-gap-h;
    frame={left,top,left+w,top+h};
    LONG colorCenter=left;
    for(auto& item:items) {
        OffsetRect(&item.r,left,top);
        if(item.id==Button::Color) colorCenter=center(item.r).x;
    }
    swatches={};
    if(!colors) return;
    const LONG sw=px(202),sh=px(40);
    const LONG sx=std::clamp(colorCenter-sw/2,area.left+gap,std::max(area.left+gap,area.right-sw-gap));
    const LONG sy=frame.bottom+gap+sh<area.bottom-gap?frame.bottom+gap:top-sh-gap;
    swatches={sx,sy,sx+sw,sy+sh};
    for(int i=0;i<6;++i)
        items.push_back({Button(int(Button::Red)+i),{sx+px(5+i*32),sy+px(4),sx+px(37+i*32),sy+px(36)}});
}

Button Toolbar::hit(POINT p) const {
    for(const auto& item:items) if(PtInRect(&item.r,p)) return item.id;
    return Button::None;
}

void Toolbar::paint(Drawing& draw,const Annotations& notes,RECT area) const {
    auto back=[&](RECT r) {
        draw.fill(r,ink,float(px(9)));
        draw.stroke(r,0x505158,1,float(px(9)));
    };
    back(frame);
    if(colors) back(swatches);
    const auto* selected=notes.tool==Tool::Hand?notes.selected():nullptr;
    const auto rgb=selected?selected->color:notes.color;
    const int size=selected && selected->stroke>0?int(std::lround(selected->stroke*96/dpi)):notes.weight;
    for(const auto& [id,r]:items) {
        const auto tool=drawingTool(id);
        const bool active=tool!=Tool::Select && tool==notes.tool;
        const bool disabled=(id==Button::Undo && !notes.canUndo()) || (id==Button::Redo && !notes.canRedo());
        if(separator(id) && r.left>frame.left+px(10))
            draw.fill({r.left-px(5),r.top+px(7),r.left-px(4),r.bottom-px(7)},0x484950);
        if(id==Button::Copy) draw.fill(r,hot==id?0xFFDA73:yellow,float(px(6)));
        else if(active || (hot==id && !disabled) || (id==Button::Color && colors))
            draw.fill(r,active?0x54482D:0x393A40,float(px(6)));
        const unsigned fg=disabled?0x61626B:id==Button::Copy?ink:active?yellow:paper;
        icon(draw,id,r,dpi,fg,size,rgb);
        if(hot==id && !colors) {
            for(const auto& spec:tools) if(spec.id==id) {
                const LONG w=px(32+int(wcslen(spec.tip))*11),h=px(27),gap=px(6);
                LONG x=std::clamp(center(r).x-w/2,area.left+gap,std::max(area.left+gap,area.right-gap-w));
                LONG y=frame.bottom+gap+h<area.bottom?frame.bottom+gap:frame.top-h-gap;
                RECT tip{x,y,x+w,y+h};
                draw.fill(tip,ink,float(px(5)),.96f);
                draw.text(spec.tip,tip,px(12),paper);
            }
        }
    }
}

bool Toolbar::activate(Button id,Annotations& notes) {
    if(id==Button::Color) { colors=!colors; return true; }
    colors=false;
    const auto tool=drawingTool(id);
    if(tool!=Tool::Select) notes.choose(tool==notes.tool?Tool::Select:tool);
    else if(id>=Button::Red && id<=Button::White) notes.recolor(palette[int(id)-int(Button::Red)]);
    else if(id==Button::Weight) {
        const auto m=notes.selected();
        const int current=m && m->stroke>0?int(std::lround(m->stroke*96/dpi)):notes.weight;
        notes.resizeStroke(current==3?5:current==5?1:3,float(dpi)/96);
    }
    else if(id==Button::Undo) notes.undo();
    else if(id==Button::Redo) notes.redo();
    else return false;
    return true;
}
} // namespace snaplite
