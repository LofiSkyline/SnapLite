#include "../src/image.h"
#include <cstring>
#include <limits>
#include <vector>

namespace snaplite {
namespace image_io {
HGLOBAL encodeDib(const Image&);
Image decodeDib(const BYTE*, size_t);
Image decodePng(BYTE*, size_t);
}

// Exercise the exact clipboard codecs without opening the system clipboard.
// The caller initializes COM on the test thread.
bool runImageChecks() {
    const Image original{3, 2, {
        0xffff0000u, 0xff00ff00u, 0xff0000ffu,
        0xff000000u, 0xff990044u, 0xffffffffu
    }};
    auto matches = [&](const Image& image) {
        return image.width == original.width && image.height == original.height &&
               image.pixels == original.pixels;
    };
    const HGLOBAL dib = image_io::encodeDib(original);
    if (!dib) return false;
    const auto* data = static_cast<const BYTE*>(GlobalLock(dib));
    const size_t length = sizeof(BITMAPINFOHEADER) + original.pixels.size() * 4;
    const bool dibOK = data && GlobalSize(dib) >= length &&
        matches(image_io::decodeDib(data, length)) && !image_io::decodeDib(data, length - 1).valid();
    if (data) GlobalUnlock(dib);
    GlobalFree(dib);
    if (!dibOK) return false;

    struct { BITMAPINFOHEADER header; BYTE bytes[8]; } topDown{};
    topDown.header.biSize = sizeof(BITMAPINFOHEADER);
    topDown.header.biWidth = 1;
    topDown.header.biHeight = -2;
    topDown.header.biPlanes = 1;
    topDown.header.biBitCount = 24;
    topDown.bytes[2] = 255;
    topDown.bytes[4] = 255;
    auto decode = [&] { return image_io::decodeDib(reinterpret_cast<const BYTE*>(&topDown), sizeof(topDown)); };
    if (decode().pixels != std::vector<std::uint32_t>{0xffff0000u, 0xff0000ffu}) return false;
    topDown.header.biHeight = (std::numeric_limits<LONG>::min)();
    if (decode().valid()) return false;

    struct { BITMAPV5HEADER header; DWORD pixel; } alpha{};
    alpha.header.bV5Size = sizeof(BITMAPV5HEADER);
    alpha.header.bV5Width = alpha.header.bV5Height = 1;
    alpha.header.bV5Planes = 1;
    alpha.header.bV5BitCount = 32;
    alpha.header.bV5Compression = BI_BITFIELDS;
    alpha.header.bV5RedMask = 0x00ff0000;
    alpha.header.bV5GreenMask = 0x0000ff00;
    alpha.header.bV5BlueMask = 0x000000ff;
    alpha.header.bV5AlphaMask = 0xff000000;
    alpha.pixel = 0x80ff0000;
    auto blended = image_io::decodeDib(reinterpret_cast<const BYTE*>(&alpha), sizeof(alpha));
    if (blended.pixels != std::vector<std::uint32_t>{0xffff7f7fu}) return false;

    wchar_t folder[MAX_PATH]{}, path[MAX_PATH]{};
    const DWORD n = GetTempPathW(MAX_PATH, folder);
    if (!n || n >= MAX_PATH || !GetTempFileNameW(folder, L"SLT", 0, path)) return false;
    const bool saved = savePng(original, path);
    const HANDLE file = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, nullptr,
                                    OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    BYTE png[4096]{};
    DWORD size = 0;
    bool refusedReplacement = false;
    if (file != INVALID_HANDLE_VALUE) {
        // The open handle denies delete sharing. Replacement must fail while
        // preserving the original image at the destination.
        refusedReplacement = !savePng(Image{1, 1, {0xff000000u}}, path);
        ReadFile(file, png, sizeof(png), &size, nullptr);
        CloseHandle(file);
    }
    DeleteFileW(path);
    return saved && refusedReplacement && size > 8 && matches(image_io::decodePng(png, size)) &&
           !image_io::decodePng(png, 6).valid();
}

} // namespace snaplite
