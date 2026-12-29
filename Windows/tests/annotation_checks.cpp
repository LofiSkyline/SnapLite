#include "toolbar.h"
#include <cstdio>
namespace snaplite {
namespace {
#define CHECK(test) do { if(!(test)) {std::printf("annotation check failed at line %d: %s\n",__LINE__,#test);return false;} } while(false)
POINT pixel(PointF p) { return {LONG(std::lround(p.x)),LONG(std::lround(p.y))}; }
bool pointClose(PointF a,PointF b) { return std::hypot(a.x-b.x,a.y-b.y)<.1f; }

bool checkControls() {
    constexpr RECT viewport{0,0,300,300};
    Mark shape;
    shape.kind=Tool::Rectangle;
    shape.bounds={100,100,200,200};
    shape.stroke=2;
    const auto grips=shape.controls(viewport,1);
    CHECK(pointClose(grips.points[0],{94,94}) && pointClose(grips.points[4],{150,69}));
    CHECK(grips.hit({86,94},1)==0 && grips.hit({85,94},1)==-1);
    CHECK(grips.hit({161,69},1)==4 && grips.hit({162,69},1)==-1);
    CHECK(grips.contains({160,82},1) && !grips.contains({162,82},1));
    CHECK(grips.contains({86,150},1) && !grips.contains({85,150},1));
    const auto retina=shape.controls(viewport,2);
    CHECK(retina.hit({172,39},2)==4 && retina.hit({173,39},2)==-1);
    CHECK(retina.hit({73,89},2)==0 && retina.hit({72,89},2)==-1);

    Mark preview=shape;
    preview.transformFrom(shape,-1,{150,150},{1000,-1000},viewport,1,false);
    CHECK(pointClose(preview.shift,{99,-99}));
    preview.transformFrom(shape,0,{94,94},{-500,-500},viewport,1,false);
    CHECK(std::abs(preview.visualBounds().left)<.01f && std::abs(preview.visualBounds().right-201)<.01f);
    preview.transformFrom(shape,0,{94,94},{500,500},viewport,2,false);
    CHECK(std::abs(preview.scale*102-16)<.01f);
    preview.transformFrom(shape,0,{94,94},{134,54},viewport,1,false);
    CHECK(preview.scale==1); // Perpendicular motion cannot stretch the diagonal.
    preview.transformFrom(shape,4,{150,69},{150,150},viewport,1,false);
    CHECK(preview.angle==0);

    shape.angle=45;
    const auto rotated=shape.controls(viewport,1);
    CHECK(rotated.contains({150,150},1) && !rotated.contains({221,221},1));
    const auto fixed=shape.transform().TransformPoint({201,201});
    const auto anchor=rotated.points[0];
    preview.transformFrom(shape,0,anchor,{anchor.x,anchor.y-125},viewport,1,false);
    CHECK(preview.scale>1 && preview.visualBounds().top>-.01f);
    CHECK(pointClose(fixed,preview.transform().TransformPoint({201,201})));

    shape.angle=0;
    shape.bounds={100,20,200,120};
    CHECK(shape.controls(viewport,1).side==1);
    shape.angle=180;
    CHECK(shape.controls(viewport,1).side==0 && shape.controls(viewport,1,1).side==1);
    shape.angle=0;
    shape.bounds={100,20,200,280};
    CHECK(shape.controls(viewport,1).side==2);
    shape.bounds={15,15,285,285};
    CHECK(shape.controls(viewport,1).side==4);
    shape.bounds={149,149,151,151};
    CHECK(pointClose(shape.handles(viewport,2)[0],{128,128}));

    shape.kind=Tool::Arrow;
    shape.stroke=4;
    shape.bounds={30,150,230,150};
    shape.start={30,150};
    shape.end={230,150};
    CHECK(shape.contains({210,160},1) && !shape.contains({35,160},1));
    return true;
}
}

bool runAnnotationChecks() {
    CHECK(checkControls());
    constexpr RECT box{-220,-70,200,260};
    constexpr unsigned white=0xffffffffu,red=0xfff04444u;
    Snapshot shot{box,{width(box),height(box),std::vector<UINT32>(width(box)*height(box),white)},{}};
    auto at=[&](const Image& img,int x,int y) {
        return img.valid()?img.pixels[(y-box.top)*img.width+x-box.left]:0u;
    };
    Annotations notes;
    auto gesture=[&](POINT a,POINT b,bool snap=false,bool bypass=false) {
        notes.begin(a,box,1,bypass);
        notes.update(b,box,snap);
        notes.end(b,box,snap);
    };
    Toolbar bar;
    auto hand=[&]() {
        bar.layout(box,{-600,-400,1200,800},192,notes);
        for(const auto& item:bar.items) if(item.id==Button::Hand) return true;
        return false;
    };
    CHECK(!hand());
    notes.choose(Tool::Rectangle);
    gesture({-160,40},{-40,120});
    CHECK(hand() && !notes.selected());
    CHECK(notes.track({-120,70},box,1) && notes.hovered() && !notes.selected());
    const auto handle=notes.hovered()->controls(box,1);
    const auto knob=pixel(handle.points[4]);
    notes.track({knob.x,knob.y+12},box,1);
    CHECK(notes.hovered() && notes.targetAt(knob,box,1).handle==4);
    CHECK(notes.targetAt(knob,box,1,true).item==nullptr);
    notes.erase();
    CHECK(notes.all().size()==1);
    notes.choose(Tool::Hand);
    const auto original=renderSelection(shot,box,notes);
    CHECK(at(original,-160,60)==red && at(original,-110,70)==white);
    CHECK(notes.overMark({-125,75},1) && !notes.overMark({0,0},1));
    gesture({-125,75},{-15,100});
    const auto moved=renderSelection(shot,box,notes);
    CHECK(at(moved,-160,60)==white && at(moved,-50,85)==red);
    notes.undo();
    CHECK(renderSelection(shot,box,notes).pixels==original.pixels);
    notes.redo();
    CHECK(notes.selected());
    const auto before=notes.selected()->handles(box,1);
    const auto bounds=notes.selected()->localBounds();
    const PointF opposite{bounds.right,bounds.bottom};
    const auto fixed=notes.selected()->transform().TransformPoint(opposite);
    gesture(pixel(before[0]),{LONG(before[0].x-40),LONG(before[0].y-30)});
    CHECK(notes.selected()->scale>1.2f && pointClose(fixed,notes.selected()->transform().TransformPoint(opposite)));
    notes.undo();
    auto rotation=notes.selected()->handles(box,1)[4];
    gesture(pixel(rotation),{90,105},true);
    CHECK(std::abs(notes.selected()->angle-90)<.1f);
    const auto rotated=renderSelection(shot,box,notes);
    CHECK(at(rotated,-30,105)==red && at(rotated,-50,85)==white);
    notes.erase();
    CHECK(!hand() && notes.empty());
    notes.undo();
    CHECK(hand() && renderSelection(shot,box,notes).pixels==rotated.pixels);
    notes.choose(Tool::Hand);
    notes.recolor(0x0000ff);
    CHECK(at(renderSelection(shot,box,notes),-30,105)==0xff0000ffu && !notes.canRedo());
    notes.begin({10,105},box,1);
    notes.update({115,80},box,false);
    notes.cancel();
    CHECK(at(renderSelection(shot,box,notes),-30,105)==0xff0000ffu);
    for(const auto tool:{Tool::Ellipse,Tool::Arrow,Tool::Pen,Tool::Number,Tool::Cover}) {
        notes.clear();
        notes.choose(tool);
        gesture({-160,40},{-40,120});
        const auto image=renderSelection(shot,box,notes);
        CHECK(image.valid() && std::count(image.pixels.begin(),image.pixels.end(),red)>30);
    }
    notes.clear();
    ComPtr<IDWriteFactory> type;
    CHECK(SUCCEEDED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED,__uuidof(IDWriteFactory),
                         reinterpret_cast<IUnknown**>(type.GetAddressOf()))));
    CHECK(notes.addText(L"SnapLite\r\n批注",{-90,0},box,1,type.Get()));
    const auto text=renderSelection(shot,box,notes);
    CHECK(text.valid() && std::count_if(text.pixels.begin(),text.pixels.end(),[](UINT32 p){return p!=0xffffffff;})>100);
    notes.clear();
    for(int x=0;x<shot.image.width;++x)
        for(int y=0;y<shot.image.height;++y)
            if((x+y)%3) shot.image.pixels[y*shot.image.width+x]=0xff000000;
    notes.choose(Tool::Mosaic);
    gesture({-160,40},{-40,120});
    const auto masked=renderSelection(shot,box,notes);
    if(!masked.valid() || at(masked,-100,70)==white || at(masked,-100,70)==0xff000000)
        std::printf("Unexpected masked pixel = %08X, export valid = %d\n",at(masked,-100,70),masked.valid());
    CHECK(masked.valid() && at(masked,-100,70)!=white && at(masked,-100,70)!=0xff000000);
    CHECK(at(masked,10,10)==at(shot.image,10,10));
    notes.choose(Tool::Cover);
    gesture({-130,50},{-80,100},false,true);
    notes.choose(Tool::Mosaic);
    gesture({-160,40},{-40,120},false,true);
    CHECK(at(renderSelection(shot,box,notes),-100,70)==red);
    notes.choose(Tool::Hand);
    gesture({-100,70},{-100,70});
    CHECK(notes.selected() && notes.selected()->kind==Tool::Cover);
    notes.clear();
    notes.choose(Tool::Arrow);
    gesture({-120,30},{40,190});
    notes.choose(Tool::Text);
    const auto tip=notes.all().front().controls(box,1);
    CHECK(notes.track({-40,110},box,1) && notes.hovered());
    notes.track({-40,60},box,1);
    CHECK(notes.hovered() && !notes.targetAt({-40,60},box,1).item);
    const auto start=pixel(tip.points[4]);
    CHECK(notes.begin(start,box,1) && notes.rotating());
    notes.end({50,110},box,true);
    CHECK(notes.tool==Tool::Text && notes.selected() && std::abs(notes.selected()->angle-90)<1);
    notes.erase();
    CHECK(notes.empty() && !notes.selected() && !notes.hovered());
    notes.undo();
    CHECK(!notes.selected() && !notes.hovered());
    return true;
}
} // namespace snaplite
