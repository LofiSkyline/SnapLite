#pragma once
#include <windows.h>
#include <array>
#include <string>

namespace snaplite {

// Slots follow the order of the four actions in the palette.
struct Hotkey {
    UINT mods{}, key{};
    bool operator==(const Hotkey&) const = default;
};
using HotkeyList = std::array<Hotkey,4>;
inline constexpr HotkeyList defaultKeys{{
    {MOD_CONTROL|MOD_ALT,'1'}, {MOD_CONTROL|MOD_ALT,'2'}, {MOD_CONTROL|MOD_ALT,'3'}, {}
}};
enum class KeyResult { Applied, Invalid, Duplicate, Unavailable, WriteFailed };

bool validKeys(const HotkeyList& keys);
std::wstring formatKey(Hotkey key);

class Hotkeys {
public:
    void start(HWND owner);
    void stop();
    Hotkey get(size_t index) const { return keys[index]; }
    bool bound(size_t index) const { return ids[index]!=0; }
    int lookup(WPARAM id, LPARAM chord) const;
    KeyResult change(size_t index, Hotkey key);
    KeyResult restore();

    // A failed change must leave every previous registration in place.
    virtual ~Hotkeys() = default;
private:
    using Ids = std::array<int,defaultKeys.size()>;
    HWND window{};
    HotkeyList keys{};
    Ids ids{};
    KeyResult apply(const HotkeyList& next, bool initial, size_t retry);
    virtual bool reserve(int id, Hotkey key);
    virtual void release(int id);
    virtual bool save(const HotkeyList& next);
};

} // namespace snaplite
