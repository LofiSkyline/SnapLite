#pragma once
#include "image.h"

namespace snaplite {

inline constexpr wchar_t kPinClass[] = L"SnapLite.Pin";
inline constexpr wchar_t kOverlayClass[] = L"SnapLite.Overlay";
inline constexpr wchar_t kTrayClass[] = L"SnapLite.Tray";
inline constexpr int kAppIcon = 101;
inline constexpr UINT overlayClosed = WM_APP + 4;
inline constexpr UINT statusEvent = WM_APP + 3;

// Call on the UI thread. saveAs returns false on cancel or failure.
bool saveAs(HWND owner, const Image& image);
void reportError(HWND owner, const wchar_t* message);
HWND showPin(Image image, POINT center);
void closeAllPins();
void closeLastPin();
void setPinsVisible(bool visible);

} // namespace snaplite
