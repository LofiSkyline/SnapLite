#include "hotkeys.h"

#include <algorithm>

namespace snaplite {
namespace {
constexpr wchar_t settingsPath[] = L"Software\\SnapLite";
constexpr wchar_t keyName[] = L"HotkeysV1";
using StoredKeys = std::array<DWORD,defaultKeys.size()>;

bool supported(Hotkey hotkey) {
    const auto [mods,key]=hotkey;
    if (!key) return !mods;
    if (mods & ~UINT(MOD_CONTROL|MOD_SHIFT|MOD_ALT)) return false;
    if (key>=VK_F1 && key<=VK_F24) return key!=VK_F12; // Windows reserves F12.
    return (mods&(MOD_CONTROL|MOD_ALT)) && ((key>='A' && key<='Z') || (key>='0' && key<='9'));
}

KeyResult validate(const HotkeyList& list) {
    for (auto it=list.begin();it!=list.end();++it) {
        if (!supported(*it)) return KeyResult::Invalid;
        if (it->key && std::find(list.begin(),it,*it)!=it) return KeyResult::Duplicate;
    }
    return KeyResult::Applied;
}

template<class T>
bool contains(const T& list, int id) {
    return std::find(list.begin(),list.end(),id)!=list.end();
}
} // namespace

bool validKeys(const HotkeyList& list) { return validate(list)==KeyResult::Applied; }

std::wstring formatKey(Hotkey hotkey) {
    if (!hotkey.key) return L"未设置";
    std::wstring label;
    if (hotkey.mods&MOD_CONTROL) label+=L"Ctrl + ";
    if (hotkey.mods&MOD_ALT) label+=L"Alt + ";
    if (hotkey.mods&MOD_SHIFT) label+=L"Shift + ";
    if (hotkey.key>=VK_F1 && hotkey.key<=VK_F24) label+=L"F"+std::to_wstring(hotkey.key-VK_F1+1);
    else label+=static_cast<wchar_t>(hotkey.key);
    return label;
}

void Hotkeys::start(HWND owner) {
    window=owner;
    StoredKeys saved{};
    DWORD length=sizeof(saved);
    auto next=defaultKeys;
    if (RegGetValueW(HKEY_CURRENT_USER,settingsPath,keyName,RRF_RT_REG_BINARY,nullptr,saved.data(),&length)
        ==ERROR_SUCCESS && length==sizeof(saved)) {
        for (size_t i=0;i<next.size();++i) next[i]={LOWORD(saved[i]),HIWORD(saved[i])};
        if (!validKeys(next)) next=defaultKeys;
    }
    apply(next,true,next.size());
}

void Hotkeys::stop() {
    for (auto id:ids) if (id) release(id);
    ids={};
    window=nullptr;
}

bool Hotkeys::reserve(int id, Hotkey key) {
    return RegisterHotKey(window,id,key.mods|MOD_NOREPEAT,key.key)!=FALSE;
}
void Hotkeys::release(int id) { UnregisterHotKey(window,id); }

bool Hotkeys::save(const HotkeyList& next) {
    StoredKeys saved{};
    for (size_t i=0;i<next.size();++i) saved[i]=MAKELONG(next[i].mods,next[i].key);
    return RegSetKeyValueW(HKEY_CURRENT_USER,settingsPath,keyName,REG_BINARY,saved.data(),sizeof(saved))
        ==ERROR_SUCCESS;
}

int Hotkeys::lookup(WPARAM id, LPARAM chord) const {
    // Ignore delayed WM_HOTKEY messages for a previously assigned combination.
    for (size_t i=0;i<keys.size();++i) {
        if (ids[i] && id==static_cast<WPARAM>(ids[i]) &&
            keys[i]==Hotkey{LOWORD(chord)&~UINT(MOD_NOREPEAT),HIWORD(chord)}) return static_cast<int>(i);
    }
    return -1;
}

KeyResult Hotkeys::change(size_t index, Hotkey key) {
    if (index>=keys.size()) return KeyResult::Invalid;
    auto next=keys;
    next[index]=key;
    return apply(next,false,index);
}

KeyResult Hotkeys::restore() { return apply(defaultKeys,false,keys.size()); }

KeyResult Hotkeys::apply(const HotkeyList& next, bool initial, size_t retry) {
    const auto result=validate(next);
    if (result!=KeyResult::Applied) return result;

    // Reserve first, persist all four chords in one value, then retire unused
    // registrations. Reuse keys when restoring defaults swaps two actions.
    Ids staged{};
    auto discard=[this,&staged] {
        for (int id:staged) if (id && !contains(ids,id)) release(id);
    };
    for (size_t i=0;i<next.size();++i) {
        if (!next[i].key) continue;
        if (retry<keys.size() && retry!=i) { staged[i]=ids[i]; continue; }
        for (size_t old=0;old<keys.size();++old) {
            if (keys[old]==next[i]) staged[i]=ids[old];
        }
        if (staged[i]) continue;
        int id=1;
        while (contains(ids,id) || contains(staged,id)) ++id;
        if (reserve(id,next[i])) staged[i]=id;
        else if (!initial) { discard(); return KeyResult::Unavailable; }
    }
    if (!initial && !save(next)) { discard(); return KeyResult::WriteFailed; }
    for (int id:ids) if (id && !contains(staged,id)) release(id);
    ids=staged;
    keys=next;
    return KeyResult::Applied;
}

} // namespace snaplite
