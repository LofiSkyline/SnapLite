#include "hotkeys.h"

#include <map>

namespace snaplite {
namespace {
// Exercise registration conflicts and persistence failures without touching
// the desktop hotkeys or the current user's registry.
struct TestHotkeys final : Hotkeys {
    std::map<int,Hotkey> active;
    HotkeyList stored{};
    Hotkey blocked{};
    bool writable=true;

    bool reserve(int id, Hotkey key) override {
        if (key==blocked) return false;
        for (const auto& item:active) if (item.second==key) return false;
        return active.emplace(id,key).second;
    }
    void release(int id) override { active.erase(id); }
    bool save(const HotkeyList& bindings) override {
        if (!writable) return false;
        stored=bindings;
        return true;
    }
};
} // namespace

bool runHotkeyChecks() {
    constexpr Hotkey ctrl1{MOD_CONTROL,'1'}, f8{0,VK_F8};
    using enum KeyResult;
    TestHotkeys keys;
    if (!validKeys(defaultKeys) || keys.restore()!=Applied || keys.stored!=defaultKeys ||
        keys.active.size()!=3 || keys.bound(3)) return false;
    if (formatKey(ctrl1)!=L"Ctrl + 1" || formatKey(f8)!=L"F8" ||
        formatKey({MOD_CONTROL|MOD_SHIFT,'Q'})!=L"Ctrl + Shift + Q") return false;
    if (keys.change(0,{0,'1'})!=Invalid || keys.change(0,{0,VK_F12})!=Invalid ||
        keys.change(0,{MOD_SHIFT,'C'})!=Invalid || keys.change(0,{MOD_WIN,'A'})!=Invalid ||
        keys.change(0,defaultKeys[1])!=Duplicate || keys.stored!=defaultKeys) return false;
    if (keys.change(0,ctrl1)!=Applied || keys.change(3,f8)!=Applied || keys.active.size()!=4) return false;
    for (const auto& [id,key]:keys.active) {
        const int row=keys.lookup(id,MAKELPARAM(key.mods,key.key));
        if (row<0 || keys.get(row)!=key || keys.lookup(id,MAKELPARAM(MOD_CONTROL,'9'))!=-1) return false;
    }
    keys.blocked=defaultKeys[2];
    if (keys.change(2,{})!=Applied || keys.bound(2)) return false;
    const auto saved=keys.stored;
    const auto active=keys.active;
    if (keys.change(0,keys.blocked)!=Unavailable || keys.restore()!=Unavailable ||
        keys.stored!=saved || keys.active!=active || keys.get(0)!=ctrl1) return false;
    keys.blocked={};
    keys.writable=false;
    if (keys.restore()!=WriteFailed || keys.stored!=saved || keys.active!=active) return false;
    keys.writable=true;
    if (keys.change(2,defaultKeys[0])!=Applied || keys.restore()!=Applied ||
        keys.active.size()!=3 || keys.stored!=defaultKeys) return false;
    keys.stop();
    return keys.active.empty();
}
} // namespace snaplite
