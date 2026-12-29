#include "overlay.h"
#include "app.h"
#include "snap.h"
#include "toolbar.h"

#include <windowsx.h>
#include <commctrl.h>
#include <shellscalingapi.h>
#include <utility>

namespace snaplite {
namespace {
constexpr UINT_PTR hoverTimer=1,prepareTimer=2;
constexpr UINT acceptText=WM_APP+10;
LRESULT CALLBACK editProc(HWND edit,UINT msg,WPARAM wp,LPARAM lp,UINT_PTR,DWORD_PTR) {
    if(msg==WM_KEYDOWN && wp==VK_ESCAPE) {
        SendMessageW(GetParent(edit),WM_CLOSE,0,0);
        return 0;
    }
    if(msg==WM_KEYDOWN && wp==VK_RETURN && GetKeyState(VK_SHIFT)>=0) {
        SendMessageW(GetParent(edit),acceptText,0,0);
        return 0;
    }
    if(msg==WM_CHAR && wp==1) { SendMessageW(edit,EM_SETSEL,0,-1); return 0; }
    if(msg==WM_NCDESTROY) RemoveWindowSubclass(edit,editProc,1);
    return DefSubclassProc(edit,msg,wp,lp);
}

// One frozen desktop. Selection geometry, markup and the toolbar are separate
// layers so changing a crop never scales or moves the original annotations.
struct Overlay {
    Snapshot desktop;
    Selection selection;
    Annotations notes;
    Toolbar bar;
    ocr::Prefetch prepared;
    POINT mouse{},hoverAnchor{};
    RECT hover{},front{},area{};
    bool manual{},ocrOnly{};
    int wheel{};
    Drawing draw;
    ComPtr<ID2D1Bitmap> frozen;
    int dpi=96;
    HWND window{},owner{},edit{};
    POINT textAt{};
    HFONT font{};
    int px(int n) const { return MulDiv(n,dpi,96); }
    float unit() const { return float(dpi)/96; }
    bool locked() const { return valid(selection.box) && !selection.active; }
    void repaint() const { InvalidateRect(window,nullptr,FALSE); }

    void updateDpi(POINT p) {
        UINT x=96,y=96;
        if(SUCCEEDED(GetDpiForMonitor(MonitorFromPoint(p,MONITOR_DEFAULTTONEAREST),MDT_EFFECTIVE_DPI,&x,&y)))
            dpi=int(x);
        const RECT monitor=monitorArea(p,false);
        if(!IntersectRect(&area,&desktop.bounds,&monitor)) area=desktop.bounds;
    }

    void layout() {
        bar.layout(selection.box,area,dpi,notes);
        bar.hot=bar.hit(mouse);
        repaint();
    }

    // Immediate topmost-window feedback, followed by a debounced pixel probe.
    void track(POINT p) {
        updateDpi(p);
        const auto next=windowAt(desktop,p);
        if(!EqualRect(&next,&front) || !PtInRect(&hover,p)) {
            front=hover=next;
            manual=false;
            wheel=0;
            repaint();
        }
        if(std::abs(p.x-hoverAnchor.x)>px(2) || std::abs(p.y-hoverAnchor.y)>px(2)) {
            hoverAnchor=p;
            SetTimer(window,hoverTimer,110,nullptr);
        }
    }

    void refine(int step=0) {
        if(locked() || selection.active) return;
        const auto choices=snapChoices(desktop,mouse,dpi);
        if(choices.boxes.empty()) return;
        auto index=choices.preferred;
        if(step || manual) {
            const auto it=std::find_if(choices.boxes.begin(),choices.boxes.end(),
                [&](const RECT& r) { return EqualRect(&r,&hover)!=FALSE; });
            if(it!=choices.boxes.end()) index=size_t(it-choices.boxes.begin());
            else manual=false;
        }
        if(step) {
            index=size_t(std::clamp(int(index)+step,0,int(choices.boxes.size())-1));
            manual=true;
        }
        hover=choices.boxes[index];
        repaint();
    }

    void startText(POINT p) {
        const auto box=selection.box;
        textAt={std::clamp(p.x,box.left,std::max(box.left,box.right-px(54))),
                std::clamp(p.y,box.top,std::max(box.top,box.bottom-px(35)))};
        const LONG w=std::min<LONG>(width(area),std::clamp<LONG>(box.right-textAt.x,px(120),px(420)));
        const LONG h=std::min<LONG>(height(area),px(84));
        const auto x=std::clamp(textAt.x,area.left,area.right-w)-desktop.bounds.left;
        const auto y=std::clamp(textAt.y,area.top,area.bottom-h)-desktop.bounds.top;
        edit=CreateWindowExW(WS_EX_CLIENTEDGE,L"EDIT",L"",WS_CHILD|WS_VISIBLE|ES_MULTILINE|
            ES_AUTOVSCROLL|ES_WANTRETURN|WS_VSCROLL,x,y,w,h,window,nullptr,GetModuleHandleW(nullptr),nullptr);
        if(!edit || !SetWindowSubclass(edit,editProc,1,0)) {
            if(edit) DestroyWindow(edit);
            edit=nullptr;
            return;
        }
        font=CreateFontW(-px(15+2*notes.weight),0,0,0,FW_MEDIUM,0,0,0,DEFAULT_CHARSET,
                         OUT_DEFAULT_PRECIS,CLIP_DEFAULT_PRECIS,CLEARTYPE_QUALITY,DEFAULT_PITCH,L"Microsoft YaHei UI");
        SendMessageW(edit,WM_SETFONT,reinterpret_cast<WPARAM>(font),TRUE);
        SendMessageW(edit,EM_SETLIMITTEXT,4096,0);
        SetFocus(edit);
    }

    void commitText() {
        if(!edit) return;
        std::wstring value(size_t(GetWindowTextLengthW(edit))+1,L'\0');
        value.resize(GetWindowTextW(edit,value.data(),int(value.size())));
        SetFocus(window);
        DestroyWindow(std::exchange(edit,nullptr));
        if(font) DeleteObject(std::exchange(font,nullptr));
        notes.addText(std::move(value),textAt,selection.box,unit(),draw.type.Get());
        layout();
    }

    bool drawThrough() const { return notes.tool!=Tool::Hand && GetKeyState(VK_MENU)<0; }

    void updateHover() {
        if(!locked() || notes.busy()) return;
        const auto next=bar.hit(mouse);
        const bool changed=notes.track(mouse,selection.box,unit(),edit || bar.contains(mouse) || drawThrough());
        if(changed || next!=bar.hot) {
            bar.hot=next;
            repaint();
        }
    }

    void setCursor(POINT p) const {
        LPCWSTR id=IDC_CROSS;
        const auto edge=selection.active?selection.edge:hitEdge(selection.box,p,px(5));
        if(locked() && !notes.busy() && bar.contains(p))
            id=bar.hit(p)==Button::None?IDC_ARROW:IDC_HAND;
        else if(const auto hit=notes.targetAt(p,selection.box,unit(),!locked() || edit || drawThrough()); hit.item) {
            if(hit.handle<0) id=notes.busy()?IDC_SIZEALL:IDC_HAND;
            else if(hit.handle==4) id=IDC_CROSS;
            else {
                const int diagonal=(hit.handle%2?3:1)+int(std::lround(hit.item->angle/45));
                const LPCWSTR cursors[]={IDC_SIZEWE,IDC_SIZENWSE,IDC_SIZENS,IDC_SIZENESW};
                id=cursors[(diagonal%4+4)%4];
            }
        } else if(locked() && PtInRect(&selection.box,p) && notes.tool!=Tool::Select) {
            if(notes.tool==Tool::Text) id=IDC_IBEAM;
            if(notes.tool==Tool::Hand) id=IDC_ARROW;
        } else switch(edge) {
        case Inside: id=IDC_SIZEALL; break;
        case Top: case Bottom: id=IDC_SIZENS; break;
        case Left: case Right: id=IDC_SIZEWE; break;
        case Top|Left: case Bottom|Right: id=IDC_SIZENWSE; break;
        case Top|Right: case Bottom|Left: id=IDC_SIZENESW; break;
        }
        SetCursor(LoadCursorW(nullptr,id));
    }

    void finish(Action action) {
        if(action==Action::Cancel) { DestroyWindow(window); return; }
        if(!locked() || notes.busy()) return;
        auto request=action==Action::OCR && notes.empty()?std::move(prepared):ocr::Prefetch{};
        Image part=renderSelection(desktop,selection.box,notes);
        const HWND parent=owner;
        const POINT location=center(selection.box);
        DestroyWindow(window);
        completeCapture(parent,action,std::move(part),location,std::move(request));
    }

    void clickButton(Button id) {
        if(bar.activate(id,notes)) { layout(); return; }
        switch(id) {
        case Button::Copy: finish(Action::Copy); break;
        case Button::Save: finish(Action::Save); break;
        case Button::Pin: finish(Action::Pin); break;
        case Button::Cancel: finish(Action::Cancel); break;
        case Button::OCR: finish(Action::OCR); break;
        default: break;
        }
    }

    void key(WPARAM key) {
        if(key==VK_ESCAPE) { finish(Action::Cancel); return; }
        if(selection.active || notes.busy() || bar.down!=Button::None) return;
        const bool shift=GetKeyState(VK_SHIFT)<0,ctrl=GetKeyState(VK_CONTROL)<0;
        if(!locked()) {
            if(key==VK_TAB) refine(shift?-1:1);
            return;
        }
        bar.colors=false;
        if(key==VK_RETURN || (ctrl && key=='C')) { finish(Action::Copy); return; }
        if(key=='P') { finish(Action::Pin); return; }
        if(key=='O') { finish(Action::OCR); return; }
        if(ctrl && key=='S') { finish(Action::Save); return; }
        if(ctrl) {
            if(key=='Z' && !shift) notes.undo();
            if((key=='Z' && shift) || key=='Y') notes.redo();
        } else switch(key) {
        case VK_SPACE: notes.choose(Tool::Select); break;
        case VK_DELETE: case VK_BACK:
            if(!edit && !shift && GetKeyState(VK_MENU)>=0) notes.erase();
            break;
        case 'H': notes.choose(notes.tool==Tool::Hand?Tool::Select:Tool::Hand); break;
        case 'R': notes.choose(Tool::Rectangle); break;
        case 'E': notes.choose(Tool::Ellipse); break;
        case 'A': notes.choose(Tool::Arrow); break;
        case 'B': notes.choose(Tool::Pen); break;
        case 'T': notes.choose(Tool::Text); break;
        case 'N': notes.choose(Tool::Number); break;
        case 'M': notes.choose(Tool::Mosaic); break;
        case 'X': notes.choose(Tool::Cover); break;
        }
        layout();
    }

    void drawMarkControls(const Mark& mark,RECT box,bool selected) {
        const auto handles=mark.controls(box,unit(),selected?notes.rotationSide():-1);
        const auto& points=handles.points;
        auto* t=draw.target.Get();
        const auto u=unit();
        constexpr unsigned blue=0x0A77FA;
        ComPtr<ID2D1StrokeStyle> dashed;
        if(!selected) {
            auto style=D2D1::StrokeStyleProperties();
            style.dashStyle=D2D1_DASH_STYLE_CUSTOM;
            const float pattern[]={4.f/1.5f,2.f};
            draw.factory->CreateStrokeStyle(style,pattern,2,&dashed);
        }
        auto line=[&](PointF a,PointF b) {
            t->DrawLine(a,b,draw.color(paper),2.5f*u);
            t->DrawLine(a,b,draw.color(blue),1.5f*u,dashed.Get());
        };
        for(int i=0;i<4;++i) line(points[i],points[(i+1)%4]);
        line(handles.stem,points[4]);
        for(int i=0;i<4;++i) {
            const auto shape=D2D1::Ellipse(points[i],4.5f*u,4.5f*u);
            t->FillEllipse(shape,draw.color(paper));
            t->DrawEllipse(shape,draw.color(blue),1.5f*u);
        }
        const auto knob=D2D1::Ellipse(points[4],9*u,9*u);
        t->FillEllipse(knob,draw.color(blue));
        t->DrawEllipse(knob,draw.color(paper),1.5f*u);
        auto at=[&](float x,float y) { return PointF{points[4].x+x*u,points[4].y+y*u}; };
        auto last=at(3.46f,2);
        for(int i=1;i<=22;++i) {
            const auto a=.524f+5.326f*i/22;
            auto next=at(4*std::cos(a),4*std::sin(a));
            t->DrawLine(last,next,draw.color(paper),1.5f*u);
            last=next;
        }
        t->DrawLine(at(.6f,-1.4f),at(4,-1.4f),draw.color(paper),1.5f*u);
        t->DrawLine(at(4,-1.4f),at(4,-4.6f),draw.color(paper),1.5f*u);
    }

    void drawControls(RECT box) {
        if(notes.tool!=Tool::Hand && !notes.selected() && !notes.hovered()) {
            const int h=px(4);
            for(LONG x:{box.left,center(box).x,box.right}) for(LONG y:{box.top,center(box).y,box.bottom}) {
                if(x==center(box).x && y==center(box).y) continue;
                const RECT grip{x-h,y-h,x+h,y+h};
                draw.fill(grip,paper,float(px(2)));
                draw.stroke(grip,ink,1,float(px(2)));
            }
        }
        if(auto mark=notes.hovered()) drawMarkControls(*mark,box,false);
        if(auto mark=notes.selected()) drawMarkControls(*mark,box,true);
        if(!notes.busy()) bar.paint(draw,notes,area);
    }

    void drawBadge(RECT box) {
        const int gap=px(8),h=px(27);
        const bool guide=!locked() && !selection.active;
        const LONG w=px(guide?422:142);
        LONG x=std::clamp(box.left,area.left+gap,std::max(area.left+gap,area.right-gap-w));
        LONG y=box.top-h-gap;
        if(y<area.top+gap) y=std::max(box.top,area.top)+gap;
        y=std::min(y,area.bottom-gap-h);
        RECT badge{x,y,x+w,y+h},intersection{};
        if(locked() && !notes.busy() && (IntersectRect(&intersection,&badge,&bar.frame) ||
           notes.tool!=Tool::Select || notes.hovered() || notes.selected())) return;
        wchar_t text[96]{};
        if(notes.rotating()) swprintf_s(text,L"%.0f°",notes.selected()->angle);
        else if(notes.scaling()) swprintf_s(text,L"%.0f%%",notes.selected()->scale*100);
        else swprintf_s(text,L"%d × %d px%ls",width(box),height(box),guide?
            (ocrOnly?L"   ·   滚轮切换范围   框选后识字   Esc 退出":L"   ·   单击选中   滚轮切换范围   拖动框选   Esc 退出"):L"");
        draw.fill(badge,ink,float(px(5)),.94f);
        draw.text(text,badge,px(12),paper);
    }

    HRESULT render() {
        if(!draw.prepare(window)) return E_FAIL;
        const auto& src=desktop.image;
        auto* t=draw.target.Get();
        if(!frozen) {
            const auto properties=D2D1::BitmapProperties(
                D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,D2D1_ALPHA_MODE_IGNORE),96,96);
            const auto hr=t->CreateBitmap(D2D1::SizeU(src.width,src.height),src.pixels.data(),src.width*4,properties,&frozen);
            if(FAILED(hr)) return hr;
        }
        const RECT all=desktop.bounds;
        const RECT box=selection.active || locked()?selection.box:hover;
        t->BeginDraw();
        t->SetTransform(Matrix::Translation(-float(all.left),-float(all.top)));
        t->DrawBitmap(frozen.Get(),rectF(all),1,D2D1_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR);
        t->SetAntialiasMode(D2D1_ANTIALIAS_MODE_ALIASED);
        if(valid(box)) {
            const float alpha=locked()?.43f:.32f;
            draw.fill({all.left,all.top,all.right,box.top},0,0,alpha);
            draw.fill({all.left,box.bottom,all.right,all.bottom},0,0,alpha);
            draw.fill({all.left,box.top,box.left,box.bottom},0,0,alpha);
            draw.fill({box.right,box.top,all.right,box.bottom},0,0,alpha);
            const bool redrawing=selection.active && selection.dragged && !selection.edge;
            if(!redrawing && !paintAnnotations(t,draw.type.Get(),draw.brush.Get(),desktop,box,notes)) {
                t->EndDraw();
                return E_FAIL;
            }
            draw.stroke(box,0x332D18,float(px(3)));
            draw.stroke(box,yellow,float(px(2)));
            t->SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
            drawBadge(box);
            if(locked()) drawControls(box);
        } else draw.fill(all,0,0,.32f);
        return t->EndDraw();
    }

    void press(POINT p,bool twice) {
        if(selection.active || notes.busy()) return;
        KillTimer(window,hoverTimer);
        mouse=p;
        if(edit) {
            const bool onToolbar=bar.contains(p);
            const auto pending=bar.hit(p);
            commitText();
            // The first text mark may have made the hand appear. Keep the
            // clicked action even if the toolbar has shifted a few pixels.
            if(onToolbar) {
                if(pending!=Button::None) clickButton(pending);
                return;
            }
        }
        if(locked() && bar.contains(p)) {
            bar.down=bar.hit(p);
            if(bar.down!=Button::None) SetCapture(window);
            return;
        }
        if(bar.colors) { bar.colors=false; layout(); return; }
        bar.hot=Button::None;
        KillTimer(window,prepareTimer);
        prepared.reset();
        const bool inside=hitEdge(selection.box,p,px(5))==Inside;
        if(locked() && notes.begin(p,selection.box,unit(),drawThrough())) {
            SetFocus(window);
            if(notes.busy()) SetCapture(window);
            setCursor(p);
            repaint();
            return;
        }
        if(locked() && notes.tool==Tool::Text && PtInRect(&selection.box,p)) {
            startText(p);
            repaint();
            return;
        }
        if(twice && inside) { finish(Action::Copy); return; }
        if(!locked()) track(p);
        selection.begin(p,hover,px(5),px(4));
        SetCapture(window);
    }

    void release(POINT p) {
        mouse=p;
        const auto pressed=std::exchange(bar.down,Button::None);
        if(notes.busy()) {
            notes.end(p,selection.box,GetKeyState(VK_SHIFT)<0);
            layout();
        } else if(selection.active) {
            selection.finish(p);
            updateDpi(p);
            if(locked()) {
                if(selection.dragged && !selection.edge && valid(selection.original) &&
                   !EqualRect(&selection.original,&selection.box)) notes.clear();
                notes.reconcile(selection.box);
                if(!ocrOnly && notes.empty()) SetTimer(window,prepareTimer,200,nullptr);
                layout();
            } else track(p);
        }
        if(GetCapture()==window) ReleaseCapture();
        if(locked() && ocrOnly) { finish(Action::OCR); return; }
        if(pressed!=Button::None && pressed==bar.hit(p)) clickButton(pressed);
    }
};

Overlay active;
POINT pointFrom(HWND hwnd,LPARAM lp) {
    POINT p{GET_X_LPARAM(lp),GET_Y_LPARAM(lp)};
    ClientToScreen(hwnd,&p);
    return p;
}

LRESULT CALLBACK overlayProc(HWND hwnd,UINT msg,WPARAM wp,LPARAM lp) {
    auto& s=active;
    if(msg==WM_NCCREATE) s.window=hwnd;
    switch(msg) {
    case WM_ERASEBKGND: return 1;
    case WM_PAINT: {
        PAINTSTRUCT ps{};
        BeginPaint(hwnd,&ps);
        const HRESULT hr=s.render();
        EndPaint(hwnd,&ps);
        if(hr==D2DERR_RECREATE_TARGET) {
            s.frozen.Reset();
            s.draw=Drawing{};
            s.repaint();
        } else if(FAILED(hr)) {
            HWND owner=s.owner;
            DestroyWindow(hwnd);
            reportError(owner,L"无法显示截屏画面，请检查显示设置后重试。");
        }
        return 0;
    }
    case WM_SETCURSOR: {
        if(reinterpret_cast<HWND>(wp)!=hwnd) break;
        POINT p{}; GetCursorPos(&p); s.setCursor(p); return TRUE;
    }
    case WM_TIMER:
        if(wp==hoverTimer) { KillTimer(hwnd,hoverTimer); s.refine(); }
        if(wp==prepareTimer) {
            KillTimer(hwnd,prepareTimer);
            const RECT r=s.selection.box;
            if(s.locked() && s.notes.empty() && !s.edit && !s.prepared &&
               size_t(width(r))*height(r)<=4u*1024*1024)
                s.prepared=ocr::prepare(crop(s.desktop,r));
        }
        return 0;
    case WM_MOUSEWHEEL:
        if(!s.locked() && !s.selection.active) {
            s.mouse={GET_X_LPARAM(lp),GET_Y_LPARAM(lp)};
            s.track(s.mouse);
            s.wheel+=GET_WHEEL_DELTA_WPARAM(wp);
            if(std::abs(s.wheel)>=WHEEL_DELTA) {
                KillTimer(hwnd,hoverTimer);
                s.refine(-s.wheel/WHEEL_DELTA);
                s.wheel%=WHEEL_DELTA;
            }
        }
        return 0;
    case WM_MOUSEMOVE: {
        const POINT p=pointFrom(hwnd,lp);
        s.mouse=p;
        if(s.notes.busy()) {
            s.notes.update(p,s.selection.box,(wp&MK_SHIFT)!=0);
            s.repaint();
        } else if(s.selection.active) {
            s.selection.update(p);
            s.repaint();
        } else if(!s.locked()) s.track(p);
        else s.updateHover();
        s.setCursor(p);
        return 0;
    }
    case WM_LBUTTONDBLCLK:
    case WM_LBUTTONDOWN: s.press(pointFrom(hwnd,lp),msg==WM_LBUTTONDBLCLK); return 0;
    case WM_LBUTTONUP: s.release(pointFrom(hwnd,lp)); return 0;
    case WM_CAPTURECHANGED:
        s.selection.abortDrag();
        s.notes.cancel();
        s.bar.down=Button::None;
        s.repaint();
        return 0;
    case acceptText: s.commitText(); return 0;
    case WM_SYSKEYDOWN: case WM_SYSKEYUP: case WM_KEYUP:
        if(wp==VK_MENU) { s.updateHover(); s.setCursor(s.mouse); return 0; }
        break;
    case WM_KEYDOWN:
        if(!(lp & (1LL<<30))) s.key(wp);
        return 0;
    case WM_ACTIVATE:
        if(LOWORD(wp)==WA_INACTIVE) PostMessageW(hwnd,WM_CLOSE,0,0);
        break;
    case WM_RBUTTONDOWN:
    case WM_DISPLAYCHANGE:
    case WM_CLOSE: DestroyWindow(hwnd); return 0;
    case WM_NCDESTROY:
        if(s.owner) PostMessageW(s.owner,overlayClosed,0,0);
        if(s.font) DeleteObject(s.font);
        active=Overlay{};
        break;
    }
    return DefWindowProcW(hwnd,msg,wp,lp);
}
} // namespace

HWND createOverlay(HWND owner,Snapshot snapshot,bool ocrOnly) {
    if(active.window || !snapshot.image.valid()) return nullptr;
    WNDCLASSEXW wc{};
    wc.cbSize=sizeof(wc);
    wc.lpfnWndProc=overlayProc;
    wc.style=CS_DBLCLKS;
    wc.hInstance=GetModuleHandleW(nullptr);
    wc.lpszClassName=kOverlayClass;
    if(!RegisterClassExW(&wc) && GetLastError()!=ERROR_CLASS_ALREADY_EXISTS) return nullptr;
    const auto r=snapshot.bounds;
    active.owner=owner;
    active.ocrOnly=ocrOnly;
    active.selection.desktop=r;
    active.desktop=std::move(snapshot);
    GetCursorPos(&active.mouse);
    active.updateDpi(active.mouse);
    active.front=active.hover=windowAt(active.desktop,active.mouse);
    const auto hwnd=CreateWindowExW(WS_EX_TOPMOST|WS_EX_TOOLWINDOW,kOverlayClass,L"SnapLite 截屏",
        WS_POPUP|WS_CLIPCHILDREN,r.left,r.top,width(r),height(r),nullptr,nullptr,wc.hInstance,nullptr);
    if(!hwnd) active=Overlay{};
    else SetTimer(hwnd,hoverTimer,110,nullptr);
    return hwnd;
}
} // namespace snaplite
