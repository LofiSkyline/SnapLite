#include "overlay.h"
#include "toolbar.h"
#include <dwmapi.h>
#include <cstdio>
#include <windowsx.h>

namespace snaplite {
extern Action completed;
extern Image result;
extern bool error;

namespace {
// A deliberately synthetic document in a private test window. PrintWindow
// requests just this client, never a frame of the real desktop.
bool writePreview(HWND view) {
    DwmFlush();
    RECT area{};
    GetClientRect(view,&area);
    const auto w=width(area),h=height(area);
    BITMAPINFO bi{};
    bi.bmiHeader.biSize=sizeof(BITMAPINFOHEADER);
    bi.bmiHeader.biWidth=w;
    bi.bmiHeader.biHeight=-h;
    bi.bmiHeader.biPlanes=1;
    bi.bmiHeader.biBitCount=32;
    const HDC dc=CreateCompatibleDC(nullptr);
    void* bits=nullptr;
    const auto bitmap=CreateDIBSection(dc,&bi,DIB_RGB_COLORS,&bits,nullptr,0);
    bool ok=false;
    if(dc && bitmap && bits) {
        const auto old=SelectObject(dc,bitmap);
        if(PrintWindow(view,dc,PW_CLIENTONLY|PW_RENDERFULLCONTENT)) {
            GdiFlush();
            auto* pixels=static_cast<UINT32*>(bits);
            Image img{w,h,{}};
            img.pixels.assign(pixels,pixels+size_t(w)*h);
            for(auto& p:img.pixels) p|=0xff000000;
            ok=savePng(img,L"SnapLite-synthetic.png");
        }
        SelectObject(dc,old);
    }
    if(bitmap) DeleteObject(bitmap);
    if(dc) DeleteDC(dc);
    return ok;
}

Snapshot document() {
    Snapshot frame;
    frame.bounds={0,0,1680,960};
    frame.windows.push_back({35,50,1600,882});
    frame.image={1680,960,std::vector<UINT32>(1680*960,0xffe9ebf1)};
    auto fill=[&](RECT r,UINT32 color) {
        for(int y=r.top;y<r.bottom;++y)
            std::fill_n(&frame.image.pixels[size_t(y)*1680+r.left],width(r),color);
    };
    fill({250,100,1430,645},0xffffffff);
    fill({330,180,400,250},0xffffcb36);
    fill({440,185,605,205},0xff3c404d);
    fill({440,222,754,236},0xff9da2b0);
    for(int y=305;y<558;y+=44) {
        fill({330,y,820,y+14},0xffc2c6d2);
        fill({845,y,1265,y+14},0xffd5d9e2);
    }
    return frame;
}

#define UI_CHECK(test) do {if(!(test)) {std::printf("UI check failed at %d: %s\n",__LINE__,#test);return false;}} while(false)
}

bool runOverlayChecks(bool preview) {
    auto frame=document();
    auto view=createOverlay(nullptr,frame);
    UI_CHECK(view);
    ShowWindow(view,SW_SHOWNOACTIVATE);
    UpdateWindow(view);
    const int dpi=int(GetDpiForWindow(view));
    const RECT box{250,100,1430,645};
    auto gesture=[&](POINT a,POINT b) {
        SendMessageW(view,WM_MOUSEMOVE,0,MAKELPARAM(a.x,a.y));
        SendMessageW(view,WM_LBUTTONDOWN,MK_LBUTTON,MAKELPARAM(a.x,a.y));
        SendMessageW(view,WM_MOUSEMOVE,MK_LBUTTON,MAKELPARAM(b.x,b.y));
        SendMessageW(view,WM_LBUTTONUP,0,MAKELPARAM(b.x,b.y));
        if(IsWindow(view)) UpdateWindow(view);
    };
    auto key=[&](WPARAM code){SendMessageW(view,WM_KEYDOWN,code,0);};
    // Each gesture is verified on its own flattened output, so a failed
    // move cannot be hidden by a later successful delete or redraw.
    auto reset=[&]() {
        view=createOverlay(nullptr,frame);
        if(!view) return false;
        ShowWindow(view,SW_SHOWNOACTIVATE);
        UpdateWindow(view);
        return !error;
    };
    auto pixelAt=[&](int x,int y) {
        return result.pixels[(y-box.top)*result.width+x-box.left];
    };
    for(int mode=0;mode<5;++mode) {
        gesture({box.left,box.top},{box.right,box.bottom});
        key('R');
        gesture({450,190},{750,390});
        SendMessageW(view,WM_MOUSEMOVE,0,MAKELPARAM(570,285));
        UpdateWindow(view);
        if(mode==0) key(VK_BACK); // Only a hover. Nothing may be removed.
        if(mode==1 || mode==2) {
            gesture({570,285},{630,315});
            if(mode==2) {
                key(VK_BACK);
                // The original rectangle tool is still active.
                gesture({910,300},{1140,450});
            }
        }
        if(mode==3) {
            const LONG inset=MulDiv(13,dpi,192);
            gesture({750+inset,390+inset},{850+inset,457+inset});
        }
        if(mode==4) {
            key(VK_SPACE);
            gesture({590,300},{590,300});
            key(VK_DELETE);
        }
        key('P');
        UI_CHECK(!IsWindow(view) && completed==Action::Pin && result.valid());
        UI_CHECK(result.width==width(box) && result.height==height(box));
        constexpr UINT32 red=0xfff04444u;
        UI_CHECK((pixelAt(450,245)==red)==(mode==0 || mode==3));
        UI_CHECK((pixelAt(510,245)==red)==(mode==1));
        UI_CHECK((pixelAt(910,350)==red)==(mode==2));
        if(mode==3) UI_CHECK(pixelAt(750,275)!=red && pixelAt(850,275)==red);
        UI_CHECK(reset());
    }
    std::printf("PASS direct hover, move, scale, Backspace, Delete, resume drawing (without Hand)\n");
    gesture({box.left,box.top},{box.right,box.bottom});
    Toolbar tools;
    Annotations model;
    auto button=[&](Button id) {
        RECT area{},screen=monitorArea(center(box),false);
        IntersectRect(&area,&frame.bounds,&screen);
        tools.layout(box,area,dpi,model);
        for(const auto& entry:tools.items) if(entry.id==id) {
            const auto pos=center(entry.r);
            gesture(pos,pos);
            return true;
        }
        return false;
    };
    UI_CHECK(button(Button::Rectangle));
    gesture({422,165},{785,262});
    model.choose(Tool::Rectangle);
    model.begin({422,165},box,1);
    model.end({785,262},box,false);
    UI_CHECK(button(Button::Hand));
    gesture({580,215},{590,225});
    key(VK_BACK);
    key('R');
    gesture({422,165},{785,262});
    UI_CHECK(button(Button::Arrow));
    gesture({968,267},{800,216});
    UI_CHECK(button(Button::Text));
    gesture({976,165},{976,165});
    auto editor=FindWindowExW(view,nullptr,L"EDIT",nullptr);
    UI_CHECK(editor);
    SetWindowTextW(editor,L"检查这里");
    SendMessageW(editor,WM_KEYDOWN,VK_RETURN,0);
    UI_CHECK(!IsWindow(editor) && IsWindow(view));
    key('N');
    gesture({302,211},{302,211});
    // Click an existing item even while the number tool is still active.
    gesture({535,214},{535,214});
    UpdateWindow(view);
    UI_CHECK(!error && (!preview || writePreview(view)));
    // Extend the crop from outside, preserving marks and omitting all UI.
    gesture({205,410},{205,410});
    key('P');
    UI_CHECK(!IsWindow(view) && completed==Action::Pin && result.valid());
    UI_CHECK(result.width==1225 && result.height==545);
    auto at=[&](int x,int y) {return result.pixels[(y-100)*result.width+x-205];};
    UI_CHECK(at(422,204)==0xfff04444u && at(432,204)==0xffffffff && at(302,223)==0xfff04444u);
    UI_CHECK(at(250,100)==0xffffffff);
    size_t colored=0;
    for(int y=165;y<245;++y) for(int x=976;x<1210;++x) if(at(x,y)==0xfff04444u) ++colored;
    UI_CHECK(colored>100);
    // Direct OCR commits on mouse-up and bypasses both the clipboard and toolbar.
    completed=Action::None;
    view=createOverlay(nullptr,frame,true);
    UI_CHECK(view);
    gesture({300,300},{700,500});
    UI_CHECK(!IsWindow(view) && completed==Action::OCR && result.width==400 && result.height==200);
    completed=Action::None;
    view=createOverlay(nullptr,frame);
    UI_CHECK(view);
    ShowWindow(view,SW_SHOWNOACTIVATE);
    UpdateWindow(view);
    gesture({250,100},{1430,645});
    key('T');
    gesture({640,280},{640,280});
    editor=FindWindowExW(view,nullptr,L"EDIT",nullptr);
    UI_CHECK(editor);
    SetWindowTextW(editor,L"未完成的批注");
    SendMessageW(editor,WM_KEYDOWN,VK_ESCAPE,0);
    UI_CHECK(!IsWindow(view) && !IsWindow(editor) && completed==Action::None && !error);
    return true;
}
} // namespace snaplite
