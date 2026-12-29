#include "app.h"
#include "overlay.h"
#include "selection.h"
#include <objbase.h>
#include <cstdio>
#include <string_view>

namespace snaplite {
bool runCaptureChecks();
bool runSelectionChecks();
bool runImageChecks();
bool runSnapChecks();
int runOCRChecks();
int runOCRWindowChecks();
bool runHotkeyChecks();
bool runAnnotationChecks();
bool runOverlayChecks(bool preview);

Action completed{};
Image result;
bool error{};
void completeCapture(HWND, Action action, Image image, POINT, ocr::Prefetch) {
    completed=action;
    result=std::move(image);
}
void reportError(HWND, const wchar_t*) { error=true; }
bool saveAs(HWND, const Image&) { error=true; return false; }

bool testWindows() {
    // Exercise a synthetic selection in our own windows. No system input is
    // injected, and the clipboard and third-party windows are never touched.
    Snapshot frame;
    frame.bounds={0,0,640,420};
    frame.image={640,420,std::vector<std::uint32_t>(640*420,0xff343437)};
    frame.windows.push_back({15,25,460,290});
    for(int y=100;y<280;++y)
        for(int x=120;x<440;++x) frame.image.pixels[y*640+x]=0xffffcb36;
    const HWND view=createOverlay(nullptr,frame);
    if(!view) return false;
    ShowWindow(view,SW_SHOWNOACTIVATE);
    UpdateWindow(view);
    if(error || !IsWindow(view)) return false;
    SendMessageW(view,WM_LBUTTONDOWN,MK_LBUTTON,MAKELPARAM(120,100));
    SendMessageW(view,WM_MOUSEMOVE,MK_LBUTTON,MAKELPARAM(440,280));
    SendMessageW(view,WM_LBUTTONUP,0,MAKELPARAM(440,280));
    UpdateWindow(view);
    SendMessageW(view,WM_KEYDOWN,'P',0);
    if(IsWindow(view) || completed!=Action::Pin || result.width!=320 || result.height!=180 ||
       result.pixels.front()!=0xffffcb36 || result.pixels.back()!=0xffffcb36) return false;
    const auto pin=showPin(result,{380,280});
    if(!pin || !(GetWindowLongPtrW(pin,GWL_EXSTYLE)&WS_EX_TOPMOST)) return false;
    RECT before{},after{};
    GetWindowRect(pin,&before);
    const auto p=center(before);
    SendMessageW(pin,WM_MOUSEWHEEL,MAKEWPARAM(0,WHEEL_DELTA),MAKELPARAM(p.x,p.y));
    GetWindowRect(pin,&after);
    if(width(after)<=width(before)) return false;
    SendMessageW(pin,WM_MOUSEWHEEL,MAKEWPARAM(MK_CONTROL,-WHEEL_DELTA),MAKELPARAM(p.x,p.y));
    BYTE alpha=255;
    if(!GetLayeredWindowAttributes(pin,nullptr,&alpha,nullptr) || alpha>=255) return false;
    const auto second=showPin(result,{600,430});
    if(!second || second==pin) return false;
    setPinsVisible(false);
    if(IsWindowVisible(pin) || IsWindowVisible(second)) return false;
    setPinsVisible(true);
    if(!IsWindowVisible(pin) || !IsWindowVisible(second)) return false;
    closeLastPin();
    if(IsWindow(second) || !IsWindow(pin)) return false;
    SendMessageW(pin,WM_LBUTTONDBLCLK,MK_LBUTTON,MAKELPARAM(50,40));
    if(IsWindow(pin)) return false;
    const auto loseFocus=createOverlay(nullptr,frame);
    if (!loseFocus) return false;
    SendMessageW(loseFocus,WM_ACTIVATE,WA_INACTIVE,0);
    MSG msg{};
    if(!PeekMessageW(&msg,loseFocus,WM_CLOSE,WM_CLOSE,PM_REMOVE)) return false;
    DispatchMessageW(&msg);
    if(IsWindow(loseFocus)) return false;
    const auto esc=createOverlay(nullptr,std::move(frame));
    if(!esc) return false;
    completed=Action::None;
    SendMessageW(esc,WM_LBUTTONDOWN,MK_LBUTTON,MAKELPARAM(100,40));
    SendMessageW(esc,WM_KEYDOWN,VK_ESCAPE,0);
    return !IsWindow(esc) && completed==Action::None && !error;
}
} // namespace snaplite

int main(int argc,char** argv) {
    using namespace snaplite;
    if(argc>1 && std::string_view(argv[1])=="--status") {
        const HWND tray=FindWindowW(kTrayClass,L"SnapLite");
        DWORD_PTR status=0;
        DWORD pid=0;
        if (!tray || !GetWindowThreadProcessId(tray,&pid) ||
            !SendMessageTimeoutW(tray,statusEvent,0,0,SMTO_ABORTIFHUNG,2000,&status)) return 1;
        std::printf("PID=%lu tray=%d regionKey=%d pinKey=%d ocrKey=%d settings=%d dialog=%d panelVisible=%d panelRendered=%d dpi=%u\n",
            pid,!!(status&1),!!(status&2),!!(status&4),!!(status&16),!!(status&32),!!(status&64),!!IsWindowVisible(tray),!!(status&8),GetDpiForWindow(tray));
        return (status&7)==7?0:2;
    }
    if(FAILED(CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED))) return 2;
    bool ok=true;
    auto check=[&](bool pass,const char* name) {
        std::printf("%s %s\n",pass?"PASS":"FAIL",name);
        ok&=pass;
    };
    if(argc>1 && std::string_view(argv[1])=="--ocr") {
        const int resultCode=runOCRChecks();
        CoUninitialize();
        return resultCode;
    }
    if(argc>1 && std::string_view(argv[1])=="--ocr-window") {
        const int resultCode=runOCRWindowChecks();
        CoUninitialize();
        return resultCode;
    }
    check(runAnnotationChecks(),"annotation export, transforms, undo/redo, handles and masks");
    check(runHotkeyChecks(),"custom shortcuts, conflict and rollback");
    check(runSnapChecks(),"smart hover, paragraphs, lines, occlusion and DPI");
    check(runCaptureChecks(),"crop, clipping, negative screen coordinates, occlusion");
    check(runImageChecks(),"DIB, DIBV5, bounds checks, PNG round-trip");
    check(runSelectionChecks(),"window selection, drag, resize, expand, redraw, cancel");
    if(argc>1 && (std::string_view(argv[1])=="--windows" || std::string_view(argv[1])=="--preview")) {
        check(runOverlayChecks(std::string_view(argv[1])=="--preview"),"toolbar, text, hand, delete, extend, OCR and Escape");
        check(testWindows(),"overlay to pin, zoom, opacity, multiple pins, close and Escape");
        closeAllPins();
    }
    if(argc>1 && std::string_view(argv[1])=="--capture") {
        const auto shot=captureDesktop();
        check(shot.image.valid() && shot.image.width==width(shot.bounds) && shot.image.height==height(shot.bounds),
              "one in-memory desktop frame (no pixels saved or exported)");
        std::printf("desktop %d x %d\n",shot.image.width,shot.image.height);
    }
    closeOCR();
    CoUninitialize();
    return ok?0:1;
}
