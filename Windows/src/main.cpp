#include "app.h"
#include "drawing.h"
#include "hotkeys.h"
#include "ocr.h"
#include "overlay.h"
#include "selection.h"

#include <windowsx.h>
#include <commdlg.h>
#include <objbase.h>
#include <dwmapi.h>
#include <shellapi.h>
#include <shellscalingapi.h>
#include <array>
#include <cwchar>
#include <utility>

#if !defined(_M_X64) || defined(_M_ARM64EC)
#error SnapLite Windows requires an AMD64 (x64) build.
#endif

namespace snaplite {
namespace {
constexpr UINT trayEvent = WM_APP + 1, showEvent = WM_APP + 2;
constexpr UINT_PTR retryTray = 1;
constexpr int panelWidth = 352, panelHeight = 354;
enum Command : unsigned {
    None, Region, ClipboardPin, Ocr, Full, CloseLast, CloseAll, Exit, Hide, Settings, Restore,
    EditRegion, EditPin, EditOcr, EditFull, ClearRegion, ClearPin, ClearOcr, ClearFull
};
constexpr std::array<Command,4> actions{Region, ClipboardPin, Ocr, Full};
constexpr const wchar_t* names[]={L"区域截屏",L"剪贴板贴图",L"区域识字",L"复制全屏"};
constexpr std::array<RECT,4> rows{{
    {16,61,336,111}, {16,118,336,168}, {16,175,336,225}, {16,232,336,282}
}};
constexpr RECT closeBox{304,11,339,47}, settingsBox{228,11,299,47}, restoreBox{12,315,114,348};
constexpr std::array<RECT,3> footer{{{12,315,125,348},{126,315,240,348},{253,315,340,348}}};

Hotkeys shortcuts;
bool settings{}, trayAdded{}, inMenu{}, inDialog{};
int recording=-1;
std::wstring notice;
HWND palette{};
NOTIFYICONDATAW tray{};
UINT restartEvent{};
Drawing draw;
Command hot{}, down{};
UINT dpi=96;

int u(int value) { return MulDiv(value,dpi,96); }
RECT scale(RECT r) { return {u(r.left),u(r.top),u(r.right),u(r.bottom)}; }
POINT pointer() { POINT pt{}; GetCursorPos(&pt); return pt; }
Command atPoint(LPARAM lp) {
    const POINT point{GET_X_LPARAM(lp),GET_Y_LPARAM(lp)};
    auto hit=[&](RECT box) { auto r=scale(box); return PtInRect(&r,point); };
    if (hit(closeBox)) return Hide;
    if (hit(settingsBox)) return Settings;
    for (unsigned i=0;i<rows.size();++i) {
        if (!hit(rows[i])) continue;
        if (!settings) return actions[i];
        return static_cast<Command>((point.x<u(295)?EditRegion:ClearRegion)+i);
    }
    if (settings) return hit(restoreBox)?Restore:None;
    for (unsigned i=0;i<footer.size();++i) {
        if (hit(footer[i])) return static_cast<Command>(CloseLast+i);
    }
    return None;
}

bool addTray() {
    tray.uFlags=NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP;
    trayAdded=Shell_NotifyIconW(NIM_ADD,&tray)!=FALSE;
    if (trayAdded) {
        tray.uVersion=NOTIFYICON_VERSION_4;
        Shell_NotifyIconW(NIM_SETVERSION,&tray);
        KillTimer(palette,retryTray);
    } else SetTimer(palette,retryTray,3000,nullptr);
    return trayAdded;
}
void balloon(const wchar_t* message, bool error) {
    if(!trayAdded) { MessageBoxW(palette,message,L"SnapLite",MB_OK | MB_ICONINFORMATION); return; }
    auto notification=tray;
    notification.uFlags=NIF_INFO;
    notification.dwInfoFlags=(error?NIIF_WARNING:NIIF_INFO) | NIIF_NOSOUND;
    wcscpy_s(notification.szInfoTitle,L"SnapLite");
    wcsncpy_s(notification.szInfo,message,_TRUNCATE);
    Shell_NotifyIconW(NIM_MODIFY,&notification);
}

void hide() {
    ShowWindow(palette,SW_HIDE);
    hot=down=None;
    settings=false;
    recording=-1;
    notice.clear();
    draw=Drawing{};
}

void showPanel(bool byTray, bool editKeys=false) {
    settings=editKeys;
    recording=-1;
    notice.clear();
    POINT p=pointer();
    if(byTray) {
        NOTIFYICONIDENTIFIER id{};
        id.cbSize=sizeof(id); id.hWnd=palette; id.uID=tray.uID;
        RECT icon{};
        if (SUCCEEDED(Shell_NotifyIconGetRect(&id,&icon))) p=center(icon);
    }
    const RECT area=monitorArea(p,true);
    HMONITOR monitor=MonitorFromPoint(p,MONITOR_DEFAULTTONEAREST);
    UINT xdpi=96, ydpi=96;
    GetDpiForMonitor(monitor,MDT_EFFECTIVE_DPI,&xdpi,&ydpi);
    dpi=xdpi;
    const int w=u(panelWidth), h=u(panelHeight), m=u(10);
    const auto origin=byTray ? p : center(area);
    const LONG x=std::clamp(origin.x-w/2,area.left+m,std::max(area.left+m,area.right-w-m));
    const LONG y=std::clamp(origin.y-h/2,area.top+m,std::max(area.top+m,area.bottom-h-m));
    SetWindowPos(palette,HWND_TOPMOST,x,y,w,h,SWP_SHOWWINDOW);
    SetForegroundWindow(palette);
    SetFocus(palette);
    InvalidateRect(palette,nullptr,FALSE);
}

void iconAt(int x,int y,Command icon, unsigned color) {
    const float stroke=float(u(2));
    auto line=[&](int ax,int ay,int bx,int by) {
        draw.line(float(u(x+ax)),float(u(y+ay)),float(u(x+bx)),float(u(y+by)),color,stroke);
    };
    if (icon==ClipboardPin) {
        line(-5,-9,5,-9); line(-4,-9,-4,-2); line(4,-9,4,-2);
        line(-4,-2,-8,3); line(4,-2,8,3); line(-8,3,8,3); line(0,3,0,10);
    } else if (icon==Full) {
        draw.stroke(scale({x-10,y-8,x+10,y+5}),color,stroke,stroke);
        line(0,5,0,9); line(-6,9,6,9);
    } else {
        for(int sx:{-1,1}) for(int sy:{-1,1}) {
            line(sx*9,sy*3,sx*9,sy*8);
            line(sx*9,sy*8,sx*3,sy*8);
        }
        if (icon==Ocr) {
            line(-5,-4,5,-4); line(0,-4,0,5);
        }
    }
}

void paintPanel() {
    PAINTSTRUCT ps{};
    BeginPaint(palette,&ps);
    if(draw.prepare(palette)) {
        auto* t=draw.target.Get();
        t->BeginDraw();
        t->Clear(D2D1::ColorF(0xFAFAFB));
        auto text=[&](const wchar_t* label, RECT r, int font, unsigned color, bool bold=false,
                       DWRITE_TEXT_ALIGNMENT align=DWRITE_TEXT_ALIGNMENT_CENTER) {
            draw.text(label,scale(r),u(font),color,bold,align);
        };
        // The same viewfinder and gold accent as the tray and application icon.
        draw.fill(scale({18,13,52,47}),ink,float(u(9)));
        iconAt(35,30,Region,paper);
        draw.fill(scale({36,16,50,27}),ink);
        draw.fill(scale({41,19,47,25}),yellow,float(u(3)));
        text(settings?L"全局快捷键":L"SnapLite",{62,10,215,47},18,ink,true,DWRITE_TEXT_ALIGNMENT_LEADING);
        auto link=[&](Command cmd, const wchar_t* label, RECT box, int font=12) {
            if (hot==cmd) draw.fill(scale(box),0xE8E8EC,float(u(7)));
            text(label,box,font,0x454750);
        };
        link(Hide,L"×",closeBox,19);
        link(Settings,settings?L"返回":L"快捷键",settingsBox,13);
        for (unsigned i=0;i<rows.size();++i) {
            const auto& row=rows[i];
            const int cy=(row.top+row.bottom)/2;
            const auto key=shortcuts.get(i);
            const bool conflict=key.key && !shortcuts.bound(i);
            auto label=formatKey(key);
            if (settings) {
                const bool editing=recording==static_cast<int>(i);
                auto face=row;
                face.right=294;
                draw.fill(scale(face),editing?0xFFF3CD:hot==EditRegion+i?0xE1E3E7:0xEEEFF1,float(u(10)));
                if (editing) draw.stroke(scale(face),yellow,float(u(2)),float(u(10)));
                text(names[i],{29,row.top,122,row.bottom},14,ink,true,DWRITE_TEXT_ALIGNMENT_LEADING);
                if (conflict) label+=L" · 已占用";
                text(editing?L"请按下快捷键…":label.c_str(),{119,row.top,282,row.bottom},
                     conflict?11:12,conflict && !editing?0xBA3B31:ink,false,DWRITE_TEXT_ALIGNMENT_TRAILING);
                link(static_cast<Command>(ClearRegion+i),L"×",{298,cy-18,336,cy+18},17);
            } else {
                const bool hover=hot==actions[i];
                draw.fill(scale(row),i?(hover?0xE1E3E7:0xEEEFF1):(hover?0x313239:ink),float(u(11)));
                iconAt(41,cy,actions[i],i?ink:yellow);
                text(names[i],{64,row.top,168,row.bottom},15,i?ink:paper,true,DWRITE_TEXT_ALIGNMENT_LEADING);
                text(conflict?L"快捷键已占用":label.c_str(),{168,row.top,319,row.bottom},
                     12,i?0x54565F:0xD3D4DA,false,DWRITE_TEXT_ALIGNMENT_TRAILING);
            }
        }
        draw.fill(scale({18,313,334,314}),0xE7E8EB);
        if (settings) {
            text(notice.empty()?L"点一行录入组合，Esc 取消，Delete 或 × 停用":notice.c_str(),
                 {9,283,343,313},12,notice.empty()?0x666971:0xBA3B31);
            link(Restore,L"恢复默认",restoreBox);
            text(L"更改自动保存",{174,315,329,348},12,0x666971,false,DWRITE_TEXT_ALIGNMENT_TRAILING);
        } else {
            text(L"框选后按 Enter 复制，按 P 直接贴图",{12,283,340,313},12,0x666971);
            link(CloseLast,L"关闭最近贴图",footer[0]);
            link(CloseAll,L"关闭全部贴图",footer[1]);
            link(Exit,L"退出",footer[2]);
        }
        if(FAILED(t->EndDraw())) { draw=Drawing{}; InvalidateRect(palette,nullptr,FALSE); }
    } else {
        FillRect(ps.hdc,&ps.rcPaint,static_cast<HBRUSH>(GetStockObject(WHITE_BRUSH)));
        TextOutW(ps.hdc,10,10,L"SnapLite",8);
    }
    EndPaint(palette,&ps);
}

HWND currentCapture() {
    DWORD pid=0;
    HWND w=FindWindowW(kOverlayClass,nullptr);
    if (w) GetWindowThreadProcessId(w,&pid);
    return pid==GetCurrentProcessId()?w:nullptr;
}

void showKeyResult(KeyResult result) {
    switch (result) {
    case KeyResult::Applied: recording=-1; notice.clear(); break;
    case KeyResult::Invalid: notice=L"用 Ctrl 或 Alt 搭配字母或数字，也可用 F 键（除 F12）"; break;
    case KeyResult::Duplicate: notice=L"已分配给其他功能，请换一个组合"; break;
    case KeyResult::Unavailable: notice=L"快捷键已被占用或由系统保留，原设置未变"; break;
    case KeyResult::WriteFailed: notice=L"无法保存，原设置未变"; break;
    }
    InvalidateRect(palette,nullptr,FALSE);
}

void keyPressed(UINT key) {
    if (key==VK_ESCAPE) {
        if (recording==-1) settings=false;
        recording=-1;
        notice.clear();
        InvalidateRect(palette,nullptr,FALSE);
        return;
    }
    if (recording<0 || key==VK_CONTROL || key==VK_MENU || key==VK_SHIFT ||
        key==VK_LWIN || key==VK_RWIN) return;
    UINT mods=0;
    if (GetKeyState(VK_CONTROL)<0) mods|=MOD_CONTROL;
    if (GetKeyState(VK_MENU)<0) mods|=MOD_ALT;
    if (GetKeyState(VK_SHIFT)<0) mods|=MOD_SHIFT;
    if (GetKeyState(VK_LWIN)<0 || GetKeyState(VK_RWIN)<0) mods|=MOD_WIN;
    const bool clear=(key==VK_DELETE || key==VK_BACK) && !mods;
    showKeyResult(shortcuts.change(recording,clear?Hotkey{}:Hotkey{mods,key}));
}

void execute(Command cmd) {
    if (cmd==None || inDialog || inMenu) return;
    if(auto w=currentCapture()) {
        if (cmd!=Exit) {SetForegroundWindow(w); return;}
        DestroyWindow(w);
    }
    if (cmd==Settings) {
        if (!IsWindowVisible(palette)) showPanel(true,true);
        else {
            settings=!settings;
            hot=None;
            recording=-1;
            notice.clear();
            InvalidateRect(palette,nullptr,FALSE);
        }
        return;
    }
    if (settings && cmd>=EditRegion && cmd<=EditFull) {
        recording=static_cast<int>(cmd-EditRegion);
        notice.clear();
        InvalidateRect(palette,nullptr,FALSE);
        return;
    }
    if (settings && cmd>=ClearRegion && cmd<=ClearFull) {
        recording=-1;
        showKeyResult(shortcuts.change(cmd-ClearRegion,{}));
        return;
    }
    if (settings && cmd==Restore) {
        recording=-1;
        showKeyResult(shortcuts.restore());
        return;
    }
    if (cmd==Hide && !trayAdded) return;
    hide();
    const POINT p=pointer();
    switch (cmd) {
    case Region:
    case Ocr:
    case Full: {
        // Hide our own topmost images for the one capture, without changing their order.
        setPinsVisible(false);
        DwmFlush();
        auto snap=captureDesktop();
        setPinsVisible(true);
        if (!snap.image.valid()) {
            reportError(palette,L"无法获取桌面图像，请检查显示器或屏幕尺寸。");
        } else if (cmd==Full) {
            completeCapture(palette,Action::Copy,std::move(snap.image),p);
        } else if (auto overlay=createOverlay(palette,std::move(snap),cmd==Ocr)) {
            ShowWindow(overlay,SW_SHOW);
            SetForegroundWindow(overlay);
            SetFocus(overlay);
            if (GetForegroundWindow()==overlay) UpdateWindow(overlay);
            else {
                DestroyWindow(overlay);
                balloon(L"截屏窗口未能获得焦点，请点击托盘中的 SnapLite 重试。",true);
            }
        } else reportError(palette,L"无法打开截屏窗口。");
        break;
    }
    case ClipboardPin: {
        auto clip=readImage(palette);
        if (!clip.valid()) balloon(L"剪贴板里没有可用的图片。请先复制图片，再选择贴图。",true);
        else completeCapture(palette,Action::Pin,std::move(clip),p);
        break;
    }
    case CloseLast: closeLastPin(); break;
    case CloseAll: closeAllPins(); break;
    case Exit: DestroyWindow(palette); break;
    default: break;
    }
    if (!trayAdded && cmd!=Exit && !currentCapture()) showPanel(false);
}

void trayMenu() {
    HMENU menu=CreatePopupMenu();
    if (!menu) return;
    for (size_t i=0;i<actions.size();++i) {
        std::wstring label=names[i];
        if (shortcuts.bound(i)) label+=L"\t"+formatKey(shortcuts.get(i));
        else if (shortcuts.get(i).key) label+=L"\t已占用";
        AppendMenuW(menu,MF_STRING,actions[i],label.c_str());
    }
    AppendMenuW(menu,MF_SEPARATOR,0,nullptr);
    AppendMenuW(menu,MF_STRING,Settings,L"快捷键设置");
    AppendMenuW(menu,MF_STRING,CloseLast,L"关闭最近贴图");
    AppendMenuW(menu,MF_STRING,CloseAll,L"关闭全部贴图");
    AppendMenuW(menu,MF_SEPARATOR,0,nullptr);
    AppendMenuW(menu,MF_STRING,Exit,L"退出 SnapLite");
    inMenu=true;
    SetForegroundWindow(palette);
    const auto p=pointer();
    auto id=TrackPopupMenuEx(menu,TPM_RIGHTBUTTON|TPM_RETURNCMD|TPM_NONOTIFY,p.x,p.y,palette,nullptr);
    PostMessageW(palette,WM_NULL,0,0);
    DestroyMenu(menu);
    inMenu=false;
    execute(static_cast<Command>(id));
}

LRESULT CALLBACK appProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg==restartEvent && restartEvent) { addTray(); return 0; }
    switch(msg) {
    case WM_ERASEBKGND: return 1;
    case WM_PAINT: paintPanel(); return 0;
    case WM_ACTIVATE:
        if (LOWORD(wp)==WA_INACTIVE && trayAdded && !inMenu) hide();
        break;
    case WM_DPICHANGED: {
        dpi=HIWORD(wp);
        const auto& r=*reinterpret_cast<const RECT*>(lp);
        SetWindowPos(hwnd,nullptr,r.left,r.top,u(panelWidth),u(panelHeight),SWP_NOZORDER|SWP_NOACTIVATE);
        return 0;
    }
    case WM_MOUSEMOVE: {
        TRACKMOUSEEVENT track{sizeof(track),TME_LEAVE,hwnd,0};
        TrackMouseEvent(&track);
        const auto next=atPoint(lp);
        if (next!=hot) { hot=next; InvalidateRect(hwnd,nullptr,FALSE); }
        return 0;
    }
    case WM_MOUSELEAVE: hot=None; InvalidateRect(hwnd,nullptr,FALSE); return 0;
    case WM_SETCURSOR:
        if (LOWORD(lp)==HTCLIENT) {
            POINT pt=pointer(); ScreenToClient(hwnd,&pt);
            SetCursor(LoadCursorW(nullptr,atPoint(MAKELPARAM(pt.x,pt.y))==None?IDC_ARROW:IDC_HAND)); return TRUE;
        }
        break;
    case WM_LBUTTONDOWN:
        down=atPoint(lp);
        if (down!=None) SetCapture(hwnd);
        else if(GET_Y_LPARAM(lp)<u(55)) SendMessageW(hwnd,WM_NCLBUTTONDOWN,HTCAPTION,0);
        return 0;
    case WM_LBUTTONUP: {
        const auto cmd=down;
        if (GetCapture()==hwnd) ReleaseCapture();
        if (cmd==atPoint(lp)) execute(cmd);
        return 0;
    }
    case WM_CAPTURECHANGED: down=None; return 0;
    case WM_SYSKEYDOWN:
    case WM_KEYDOWN:
        if (msg==WM_SYSKEYDOWN && wp==VK_F4) { execute(Hide); return 0; }
        if (settings) {
            if (!(lp&(1LL<<30))) keyPressed(static_cast<UINT>(wp));
            return 0;
        }
        if (msg==WM_SYSKEYDOWN) break;
        if(wp==VK_ESCAPE) execute(Hide);
        if(wp==VK_RETURN) execute(Region);
        return 0;
    case WM_SYSCHAR: if (settings) return 0; break;
    case WM_HOTKEY: {
        const int index=shortcuts.lookup(wp,lp);
        if (index<0) return 0;
        if (settings && recording>=0) showKeyResult(shortcuts.change(recording,shortcuts.get(index)));
        else execute(actions[index]);
        return 0;
    }
    case WM_TIMER:
        if (wp==retryTray && !trayAdded) addTray();
        return 0;
    case overlayClosed:
        if (!trayAdded && !inDialog && !currentCapture()) showPanel(false);
        return 0;
    // Read-only health flags for the local smoke test. No image data or commands.
    case statusEvent:
        return (trayAdded?1:0) | (shortcuts.bound(0)?2:0) | (shortcuts.bound(1)?4:0) |
               (draw.target?8:0) | (shortcuts.bound(2)?16:0) |
               (settings && IsWindowVisible(hwnd)?32:0) | (inMenu || inDialog?64:0);
    case showEvent: if (!currentCapture()) showPanel(false); return 0;
    case trayEvent:
        if (inDialog || inMenu) return 0;
        if (LOWORD(lp)==NIN_SELECT || LOWORD(lp)==NIN_KEYSELECT) {
            if (IsWindowVisible(hwnd)) hide(); else showPanel(true);
        } else if (LOWORD(lp)==WM_CONTEXTMENU) { trayMenu(); }
        return 0;
    case WM_CLOSE: execute(Exit); return 0;
    case WM_DESTROY:
        closeOCR();
        closeAllPins();
        shortcuts.stop();
        if (trayAdded) Shell_NotifyIconW(NIM_DELETE,&tray);
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(hwnd,msg,wp,lp);
}
} // namespace

void reportError(HWND owner,const wchar_t* message) {
    MessageBoxW(owner,message,L"SnapLite",MB_OK|MB_ICONWARNING|MB_TOPMOST);
}

bool saveAs(HWND owner,const Image& image) {
    if(inDialog) return false;
    SYSTEMTIME now{}; GetLocalTime(&now);
    std::wstring file(32768,L'\0');
    swprintf_s(file.data(),file.size(),L"SnapLite-%04u%02u%02u-%02u%02u%02u.png",
        now.wYear,now.wMonth,now.wDay,now.wHour,now.wMinute,now.wSecond);
    OPENFILENAMEW dialog{};
    dialog.lStructSize=sizeof(dialog);
    dialog.hwndOwner=owner;
    dialog.lpstrTitle=L"保存截图";
    dialog.lpstrFilter=L"PNG 图片 (*.png)\0*.png\0\0";
    dialog.lpstrFile=file.data();
    dialog.nMaxFile=static_cast<DWORD>(file.size());
    dialog.lpstrDefExt=L"png";
    dialog.Flags=OFN_EXPLORER|OFN_OVERWRITEPROMPT|OFN_PATHMUSTEXIST|OFN_NOCHANGEDIR;
    inDialog=true;
    const BOOL accepted=GetSaveFileNameW(&dialog);
    inDialog=false;
    if (!accepted) {
        if (CommDlgExtendedError()) reportError(owner,L"无法打开保存窗口。");
        return false;
    }
    file.resize(wcslen(file.c_str()));
    if (savePng(image,file)) return true;
    reportError(owner,L"保存失败，请选择可写的文件夹。");
    return false;
}

void completeCapture(HWND owner,Action action,Image image,POINT location,ocr::Prefetch prepared) {
    if (!image.valid()) {reportError(owner,L"选区图像不可用。");return;}
    if (action==Action::Copy) {
        if (!copyImage(owner,image)) reportError(owner,L"复制失败，剪贴板可能被其他程序占用。");
    } else if(action==Action::Pin) {
        if(!showPin(std::move(image),location)) reportError(owner,L"创建贴图失败。");
    } else if(action==Action::Save) saveAs(owner,image);
    else if(action==Action::OCR) showOCR(owner,std::move(image),std::move(prepared));
}

int run(HINSTANCE module) {
    if (auto existing=FindWindowW(kTrayClass,nullptr)) {
        PostMessageW(existing,showEvent,0,0);
        return 0;
    }
    WNDCLASSEXW wc{};
    wc.cbSize=sizeof(wc);
    wc.hInstance=module;
    wc.lpfnWndProc=appProc;
    wc.lpszClassName=kTrayClass;
    wc.hCursor=LoadCursorW(nullptr,IDC_ARROW);
    wc.hIcon=LoadIconW(module,MAKEINTRESOURCEW(kAppIcon));
    wc.hIconSm=wc.hIcon;
    if (!RegisterClassExW(&wc)) return 2;
    palette=CreateWindowExW(WS_EX_TOOLWINDOW|WS_EX_TOPMOST,kTrayClass,L"SnapLite",WS_POPUP,
        0,0,panelWidth,panelHeight,nullptr,nullptr,module,nullptr);
    if (!palette) return 3;
    const DWM_WINDOW_CORNER_PREFERENCE pref=DWMWCP_ROUND;
    DwmSetWindowAttribute(palette,DWMWA_WINDOW_CORNER_PREFERENCE,&pref,sizeof(pref));
    restartEvent=RegisterWindowMessageW(L"TaskbarCreated");
    shortcuts.start(palette);
    tray.cbSize=sizeof(tray);
    tray.hWnd=palette; tray.uID=1; tray.uCallbackMessage=trayEvent;
    tray.hIcon=wc.hIcon;
    wcscpy_s(tray.szTip,L"SnapLite · 截屏与贴图");
    addTray();
    showPanel(false);
    MSG event{};
    while(GetMessageW(&event,nullptr,0,0)>0) {
        TranslateMessage(&event);
        DispatchMessageW(&event);
    }
    draw=Drawing{};
    return static_cast<int>(event.wParam);
}
} // namespace snaplite

int WINAPI wWinMain(HINSTANCE module,HINSTANCE,PWSTR,int) {
    if(FAILED(CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE))) return 1;
    const int result=snaplite::run(module);
    CoUninitialize();
    return result;
}
