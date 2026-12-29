#include "annotations.h"
#include "selection.h"
#include <wincodec.h>
#include <cmath>

namespace snaplite {
namespace {
bool textLayout(IDWriteFactory* type,const Mark& mark,IDWriteTextLayout** out) {
    const bool badge=mark.kind==Tool::Number;
    ComPtr<IDWriteTextFormat> font;
    if(!type || FAILED(type->CreateTextFormat(L"Microsoft YaHei UI",nullptr,
            badge?DWRITE_FONT_WEIGHT_BOLD:DWRITE_FONT_WEIGHT_MEDIUM,DWRITE_FONT_STYLE_NORMAL,
            DWRITE_FONT_STRETCH_NORMAL,mark.fontSize,L"zh-CN",&font))) return false;
    if(badge) {
        font->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
        font->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
        font->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
    }
    return SUCCEEDED(type->CreateTextLayout(mark.text.data(),static_cast<UINT32>(mark.text.size()),
        font.Get(),badge?mark.bounds.right-mark.bounds.left:mark.wrapWidth,
        badge?mark.bounds.bottom-mark.bounds.top:65535.f,out));
}

// Sample through the current transformation. Moving a mask must never reveal
// pixels from its previous position or sample outside the exported region.
bool mosaic(ID2D1RenderTarget* target,const Snapshot& src,RECT box,const Mark& m) {
    const auto r=m.bounds;
    if(r.right<=r.left || r.bottom<=r.top) return true;
    const float side=std::max(8.f/m.scale,4*m.stroke);
    const UINT cols=std::max(1u,UINT((r.right-r.left)/side));
    const UINT rows=std::max(1u,UINT((r.bottom-r.top)/side));
    std::vector<UINT32> blocks(size_t(cols)*rows,0xff202020u);
    const auto t=m.transform();
    const auto dx=(r.right-r.left)/cols,dy=(r.bottom-r.top)/rows;
    // Use all pixels for small cells. A fixed sparse grid can alias with
    // regularly spaced strokes and turn a patterned region into one sample.
    const int nx=std::clamp(int(std::lround(dx*m.scale)),1,16);
    const int ny=std::clamp(int(std::lround(dy*m.scale)),1,16);
    for(UINT y=0;y<rows;++y) for(UINT x=0;x<cols;++x) {
        unsigned red=0,green=0,blue=0,count=0;
        for(int j=0;j<ny;++j) for(int i=0;i<nx;++i) {
            const auto sample=t.TransformPoint({r.left+dx*(x+(i+.5f)/nx),r.top+dy*(y+(j+.5f)/ny)});
            const POINT p{LONG(std::floor(sample.x)),LONG(std::floor(sample.y))};
            if(!PtInRect(&box,p)) continue;
            const auto rgb=src.image.pixels[size_t(p.y-src.bounds.top)*src.image.width+(p.x-src.bounds.left)];
            blue+=rgb&255; green+=(rgb>>8)&255; red+=(rgb>>16)&255;
            ++count;
        }
        if(count) blocks[size_t(y)*cols+x]=0xff000000u|((red/count)<<16)|((green/count)<<8)|(blue/count);
    }
    ComPtr<ID2D1Bitmap> bitmap;
    auto props=D2D1::BitmapProperties(D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,D2D1_ALPHA_MODE_IGNORE));
    if(FAILED(target->CreateBitmap({cols,rows},blocks.data(),cols*4,props,&bitmap))) return false;
    target->DrawBitmap(bitmap.Get(),r,1,D2D1_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR);
    return true;
}

bool drawMark(ID2D1RenderTarget* t,IDWriteFactory* type,ID2D1SolidColorBrush* brush,
              const Snapshot& desktop,RECT box,const Mark& m) {
    const auto r=m.bounds;
    const PointF c{(r.left+r.right)*.5f,(r.top+r.bottom)*.5f};
    const auto oval=D2D1::Ellipse(c,r.right-c.x,r.bottom-c.y);
    const float w=m.stroke;
    brush->SetColor(D2D1::ColorF(m.color));
    switch(m.kind) {
    case Tool::Rectangle: t->DrawRectangle(r,brush,w); break;
    case Tool::Ellipse: t->DrawEllipse(oval,brush,w); break;
    case Tool::Cover: t->FillRectangle(r,brush); break;
    case Tool::Arrow: {
        const auto a=m.start,b=m.end;
        const float len=std::hypot(b.x-a.x,b.y-a.y);
        if(len<1) break;
        t->DrawLine(a,b,brush,w);
        for(auto wing:m.arrowWings()) t->DrawLine(wing,b,brush,w);
        t->FillEllipse(D2D1::Ellipse(b,w/2,w/2),brush);
        break;
    }
    case Tool::Pen:
        for(size_t i=0;i<m.path.size();++i) {
            if(i) t->DrawLine(m.path[i-1],m.path[i],brush,w);
            t->FillEllipse(D2D1::Ellipse(m.path[i],w/2,w/2),brush);
        }
        break;
    case Tool::Text: case Tool::Number: {
        ComPtr<IDWriteTextLayout> layout;
        if(!textLayout(type,m,&layout)) return false;
        if(m.kind==Tool::Number) {
            t->FillEllipse(oval,brush);
            brush->SetColor(D2D1::ColorF(m.color==paper || m.color==yellow?ink:paper));
        }
        t->DrawTextLayout({r.left,r.top},layout.Get(),brush);
        break;
    }
    case Tool::Mosaic: return mosaic(t,desktop,box,m);
    default: break;
    }
    return true;
}
}

bool Annotations::addText(std::wstring value,POINT p,RECT box,float unit,IDWriteFactory* type) {
    if(busy() || value.find_first_not_of(L" \r\n\t")==std::wstring::npos) return false;
    Mark m;
    m.kind=Tool::Text;
    m.color=color;
    m.text=std::move(value);
    m.fontSize=(15.f+weight*2)*unit;
    m.wrapWidth=std::max(1.f,float(box.right-p.x));
    ComPtr<IDWriteTextLayout> layout;
    DWRITE_TEXT_METRICS metrics{};
    if(!textLayout(type,m,&layout) || FAILED(layout->GetMetrics(&metrics))) return false;
    m.bounds={float(p.x),float(p.y),p.x+metrics.width,p.y+metrics.height};
    record({items.size(),{},m});
    items.push_back(std::move(m));
    current=none;
    return true;
}

bool paintAnnotations(ID2D1RenderTarget* target,IDWriteFactory* type,ID2D1SolidColorBrush* brush,
                      const Snapshot& desktop,RECT box,const Annotations& annotations) {
    if(annotations.empty()) return true;
    Matrix original;
    target->GetTransform(&original);
    const auto mode=target->GetAntialiasMode();
    const auto textMode=target->GetTextAntialiasMode();
    target->PushAxisAlignedClip(rectF(box),D2D1_ANTIALIAS_MODE_ALIASED);
    target->SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
    target->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
    bool ok=true;
    // A later pixelation must not reintroduce source pixels under a solid cover.
    for(bool covers:{false,true}) {
        for(const auto& m:annotations.all()) {
            if((m.kind==Tool::Cover)!=covers) continue;
            target->SetTransform(m.transform()*original);
            if(!drawMark(target,type,brush,desktop,box,m)) { ok=false; break; }
        }
        if(!ok) break;
    }
    target->SetTransform(original);
    target->PopAxisAlignedClip();
    target->SetAntialiasMode(mode);
    target->SetTextAntialiasMode(textMode);
    return ok;
}

Image renderSelection(const Snapshot& desktop,RECT box,const Annotations& annotations) try {
    Image out=crop(desktop,box);
    if(!out.valid() || annotations.empty()) return out;
    if(!IntersectRect(&box,&box,&desktop.bounds)) return {};
    ComPtr<IWICImagingFactory> wic;
    ComPtr<IWICBitmap> bitmap;
    ComPtr<ID2D1Factory> d2d;
    ComPtr<IDWriteFactory> type;
    ComPtr<ID2D1RenderTarget> target;
    ComPtr<ID2D1SolidColorBrush> brush;
    const auto bytes=static_cast<UINT>(out.pixels.size()*4);
    const auto data=reinterpret_cast<BYTE*>(out.pixels.data());
    const auto props=D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_SOFTWARE,
        D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,D2D1_ALPHA_MODE_PREMULTIPLIED),96,96);
    if(FAILED(CoCreateInstance(CLSID_WICImagingFactory,nullptr,CLSCTX_INPROC_SERVER,IID_PPV_ARGS(&wic))) ||
       FAILED(wic->CreateBitmapFromMemory(out.width,out.height,GUID_WICPixelFormat32bppPBGRA,
                                         out.width*4,bytes,data,&bitmap)) ||
       FAILED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED,d2d.GetAddressOf())) ||
       FAILED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED,__uuidof(IDWriteFactory),
               reinterpret_cast<IUnknown**>(type.GetAddressOf()))) ||
       FAILED(d2d->CreateWicBitmapRenderTarget(bitmap.Get(),props,&target)) ||
       FAILED(target->CreateSolidColorBrush(D2D1::ColorF(ink),&brush))) return {};
    target->BeginDraw();
    target->SetTransform(Matrix::Translation(-float(box.left),-float(box.top)));
    const bool ok=paintAnnotations(target.Get(),type.Get(),brush.Get(),desktop,box,annotations);
    const auto result=target->EndDraw();
    target.Reset();
    brush.Reset();
    // Never return the original, potentially sensitive pixels on render failure.
    if(!ok || FAILED(result) || FAILED(bitmap->CopyPixels(nullptr,out.width*4,bytes,data))) return {};
    return out;
} catch(const std::bad_alloc&) { return {}; }
} // namespace snaplite
