#pragma once
#include <windows.h>
#include <cstdint>
#include <string>
#include <vector>

namespace snaplite {

// Opaque, top-down BGRA in physical pixels. Row stride is exactly width * 4.
struct Image {
    int width = 0;
    int height = 0;
    std::vector<std::uint32_t> pixels;

    bool valid() const noexcept {
        return width > 0 && height > 0 && pixels.size() == static_cast<std::size_t>(width) * height;
    }
};

bool copyImage(HWND owner, const Image& image);
Image readImage(HWND owner);
bool savePng(const Image& image, const std::wstring& filename);

} // namespace snaplite
