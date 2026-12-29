#include "image.h"

#include <objidl.h>
#include <ole2.h>
#include <wincodec.h>
#include <wrl/client.h>
#include <cstring>
#include <memory>
#include <type_traits>

namespace snaplite {
namespace {

using Microsoft::WRL::ComPtr;

// Validate dimensions before allocating a bitmap or passing sizes to WIC.
bool supported(UINT width, UINT height) {
    return width > 0 && height > 0 && width <= 65535 && height <= 65535 &&
           width <= (64u * 1024u * 1024u) / height;
}

struct FreeGlobal {
    void operator()(HGLOBAL memory) const { GlobalFree(memory); }
};
using Memory = std::unique_ptr<std::remove_pointer_t<HGLOBAL>, FreeGlobal>;

struct Locked {
    HGLOBAL handle;
    BYTE* data;
    explicit Locked(HGLOBAL h) : handle(h), data(h ? static_cast<BYTE*>(GlobalLock(h)) : nullptr) {}
    ~Locked() { if (data) GlobalUnlock(handle); }
};

struct Clipboard {
    bool open = false;
    explicit Clipboard(HWND owner) {
        for (int i = 0; i < 5; ++i) {
            if (OpenClipboard(owner)) { open = true; break; }
            Sleep(8);
        }
    }
    ~Clipboard() { if (open) CloseClipboard(); }
};

UINT pngFormat() {
    static const UINT format = RegisterClipboardFormatW(L"PNG");
    return format;
}

ComPtr<IWICImagingFactory> factory() {
    ComPtr<IWICImagingFactory> wic;
    CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&wic));
    return wic;
}

Image pixelsFromSource(IWICImagingFactory* wic, IWICBitmapSource* source) {
    UINT width = 0, height = 0;
    if (FAILED(source->GetSize(&width, &height)) || !supported(width, height)) return {};
    ComPtr<IWICFormatConverter> converter;
    if (FAILED(wic->CreateFormatConverter(&converter)) ||
        FAILED(converter->Initialize(source, GUID_WICPixelFormat32bppPBGRA, WICBitmapDitherTypeNone,
                                     nullptr, 0, WICBitmapPaletteTypeCustom))) return {};
    Image image{static_cast<int>(width), static_cast<int>(height), {}};
    image.pixels.resize(static_cast<size_t>(width) * height);
    if (FAILED(converter->CopyPixels(nullptr, width * 4, width * height * 4,
                                     reinterpret_cast<BYTE*>(image.pixels.data())))) return {};
    // WIC premultiplies the RGB channels. Add the remaining white background.
    for (auto& pixel : image.pixels) {
        const auto white = 255u - (pixel >> 24);
        pixel = 0xff000000u | ((pixel & 0x00ffffffu) + white * 0x010101u);
    }
    return image;
}

bool writePng(IStream* stream, const Image& image) {
    auto wic = factory();
    ComPtr<IWICBitmapEncoder> encoder;
    ComPtr<IWICBitmapFrameEncode> frame;
    WICPixelFormatGUID format = GUID_WICPixelFormat24bppBGR;
    if (!wic || FAILED(wic->CreateEncoder(GUID_ContainerFormatPng, nullptr, &encoder)) ||
        FAILED(encoder->Initialize(stream, WICBitmapEncoderNoCache)) ||
        FAILED(encoder->CreateNewFrame(&frame, nullptr)) || FAILED(frame->Initialize(nullptr)) ||
        FAILED(frame->SetSize(image.width, image.height)) || FAILED(frame->SetPixelFormat(&format)) ||
        !IsEqualGUID(format, GUID_WICPixelFormat24bppBGR)) return false;
    // Feed rows in order without making another full-frame RGB copy.
    const UINT stride = static_cast<UINT>(image.width) * 3;
    std::vector<BYTE> row(stride);
    const auto* src = reinterpret_cast<const BYTE*>(image.pixels.data());
    for (int y = 0; y < image.height; ++y) {
        for (UINT x = 0; x < stride; x += 3, src += 4) std::memcpy(row.data() + x, src, 3);
        if (FAILED(frame->WritePixels(1, stride, stride, row.data()))) return false;
    }
    return SUCCEEDED(frame->Commit()) && SUCCEEDED(encoder->Commit());
}

Memory pngForClipboard(const Image& image) {
    ComPtr<IStream> stream;
    STATSTG stat{};
    if (FAILED(CreateStreamOnHGlobal(nullptr, TRUE, &stream)) || !writePng(stream.Get(), image) ||
        FAILED(stream->Stat(&stat, STATFLAG_NONAME)) || stat.cbSize.HighPart || !stat.cbSize.LowPart ||
        FAILED(stream->Seek({}, STREAM_SEEK_SET, nullptr))) return {};
    const ULONG size = stat.cbSize.LowPart;
    Memory memory(GlobalAlloc(GHND, size));
    Locked dest(memory.get());
    ULONG copied = 0;
    if (!dest.data || FAILED(stream->Read(dest.data, size, &copied)) || copied != size) return {};
    return memory;
}

} // namespace

namespace image_io {

Image decodePng(BYTE* bytes, size_t size) {
    if (!bytes || size < 8 || size > 320u * 1024u * 1024u) return {};
    auto wic = factory();
    ComPtr<IWICStream> stream;
    ComPtr<IWICBitmapDecoder> decoder;
    ComPtr<IWICBitmapFrameDecode> frame;
    if (!wic || FAILED(wic->CreateStream(&stream)) ||
        FAILED(stream->InitializeFromMemory(bytes, static_cast<DWORD>(size))) ||
        FAILED(wic->CreateDecoder(GUID_ContainerFormatPng, nullptr, &decoder)) ||
        FAILED(decoder->Initialize(stream.Get(), WICDecodeMetadataCacheOnDemand)) ||
        FAILED(decoder->GetFrame(0, &frame))) return {};
    return pixelsFromSource(wic.Get(), frame.Get());
}

HGLOBAL encodeDib(const Image& image) {
    if (!image.valid() || !supported(image.width, image.height)) return nullptr;
    BITMAPINFOHEADER header{};
    header.biSize = sizeof(header);
    header.biWidth = image.width;
    header.biHeight = image.height;
    header.biPlanes = 1;
    header.biBitCount = 32;
    header.biCompression = BI_RGB;
    header.biSizeImage = static_cast<DWORD>(image.pixels.size() * 4);
    Memory memory(GlobalAlloc(GHND, sizeof(header) + header.biSizeImage));
    Locked dest(memory.get());
    if (!dest.data) return nullptr;
    std::memcpy(dest.data, &header, sizeof(header));
    const size_t stride = static_cast<size_t>(image.width) * 4;
    for (int y = 0; y < image.height; ++y) {
        const auto* row = image.pixels.data() + static_cast<size_t>(image.height - 1 - y) * image.width;
        std::memcpy(dest.data + sizeof(header) + stride * y, row, stride);
    }
    return memory.release();
}

Image decodeDib(const BYTE* bytes, size_t size) {
    BITMAPINFOHEADER header{};
    if (!bytes || size < sizeof(header)) return {};
    std::memcpy(&header, bytes, sizeof(header));
    const DWORD length = header.biSize;
    if (length > size || (length != sizeof(header) && length != sizeof(BITMAPV4HEADER) &&
                          length != sizeof(BITMAPV5HEADER))) return {};
    const UINT width = static_cast<UINT>(header.biWidth);
    const UINT height = header.biHeight < 0 ? 0u - static_cast<UINT>(header.biHeight)
                                            : static_cast<UINT>(header.biHeight);
    if (!supported(width, height) || header.biPlanes != 1 ||
        (header.biBitCount != 24 && header.biBitCount != 32) || header.biClrUsed != 0) return {};
    size_t offset = length;
    bool hasAlpha = false;
    if (header.biCompression == BI_BITFIELDS && header.biBitCount == 32) {
        DWORD masks[4]{};
        const size_t maskBytes = length == sizeof(header) ? 3 * sizeof(DWORD) : sizeof(masks);
        if (size - sizeof(header) < maskBytes) return {};
        std::memcpy(masks, bytes + sizeof(header), maskBytes);
        if (length == sizeof(header)) offset += maskBytes;
        if (masks[0] != 0x00ff0000 || masks[1] != 0x0000ff00 || masks[2] != 0x000000ff ||
            (masks[3] != 0xff000000 && masks[3] != 0)) return {};
        hasAlpha = masks[3] != 0;
    } else if (header.biCompression != BI_RGB) return {};
    if (length == sizeof(BITMAPV5HEADER)) {
        BITMAPV5HEADER v5{};
        std::memcpy(&v5, bytes, sizeof(v5));
        if (v5.bV5ProfileData || v5.bV5ProfileSize) return {};
    }
    const UINT step = header.biBitCount / 8;
    const size_t stride = (width * step + 3u) & ~3u;
    if (height > (size - offset) / stride) return {};
    Image image{static_cast<int>(width), static_cast<int>(height), {}};
    image.pixels.resize(static_cast<size_t>(width) * height);
    for (UINT y = 0; y < height; ++y) {
        const auto* p = bytes + offset + stride * (header.biHeight < 0 ? y : height - 1 - y);
        auto* dest = image.pixels.data() + static_cast<size_t>(y) * width;
        for (UINT x = 0; x < width; ++x, p += step) {
            const UINT alpha = hasAlpha ? p[3] : 255u;
            auto overWhite = [alpha](UINT c) { return 255u - ((255u - c) * alpha + 127u) / 255u; };
            dest[x] = 0xff000000u | (overWhite(p[2]) << 16) | (overWhite(p[1]) << 8) | overWhite(p[0]);
        }
    }
    return image;
}

} // namespace image_io

bool copyImage(HWND owner, const Image& image) try {
    if (!owner || !image.valid() || !supported(image.width, image.height)) return false;
    Memory dib(image_io::encodeDib(image));
    if (!dib) return false;
    Memory png = pngForClipboard(image);
    Clipboard clipboard(owner);
    if (!clipboard.open || !EmptyClipboard()) return false;
    if (!SetClipboardData(CF_DIB, dib.get())) return false;
    dib.release();
    const UINT format = pngFormat();
    if (png && format && SetClipboardData(format, png.get())) png.release();
    return true;
} catch (...) { return false; }

Image readImage(HWND owner) try {
    Clipboard clipboard(owner);
    if (!clipboard.open) return {};
    for (const UINT format : {pngFormat(), UINT(CF_DIBV5), UINT(CF_DIB)}) {
        if (!format || !IsClipboardFormatAvailable(format)) continue;
        const auto memory = static_cast<HGLOBAL>(GetClipboardData(format));
        if (!memory) continue;
        Locked source(memory);
        if (!source.data) continue;
        const size_t size = GlobalSize(memory);
        Image image = format == pngFormat() ? image_io::decodePng(source.data, size)
                                           : image_io::decodeDib(source.data, size);
        if (image.valid()) return image;
    }
    // Also handles indexed and compressed DIBs converted by Windows.
    if (!IsClipboardFormatAvailable(CF_BITMAP)) return {};
    const auto bitmap = static_cast<HBITMAP>(GetClipboardData(CF_BITMAP));
    BITMAP info{};
    if (!bitmap || !GetObjectW(bitmap, sizeof(info), &info) || !supported(info.bmWidth, info.bmHeight)) return {};
    auto wic = factory();
    ComPtr<IWICBitmap> source;
    if (!wic || FAILED(wic->CreateBitmapFromHBITMAP(bitmap, nullptr, WICBitmapIgnoreAlpha, &source))) return {};
    return pixelsFromSource(wic.Get(), source.Get());
} catch (...) { return {}; }

bool savePng(const Image& image, const std::wstring& filename) try {
    if (!image.valid() || filename.empty() || !supported(image.width, image.height)) return false;
    // Stage on the same volume. Close the encoder and stream before renaming,
    // and remove only the file we created if encoding or replacement fails.
    GUID id{};
    wchar_t name[40]{};
    if (FAILED(CoCreateGuid(&id)) || !StringFromGUID2(id, name, 40)) return false;
    const auto separator = filename.find_last_of(L"/\\");
    const auto prefix = separator != std::wstring::npos ? separator + 1 :
        (filename.size() > 1 && filename[1] == L':' ? 2u : 0u);
    const auto stage = filename.substr(0, prefix) + L".SnapLite-" + name + L".tmp";
    const HANDLE file = CreateFileW(stage.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW,
                                    FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) return false;
    struct Cleanup {
        const wchar_t* path;
        ~Cleanup() { if (path) DeleteFileW(path); }
    } cleanup{stage.c_str()};
    if (!CloseHandle(file)) return false;
    auto wic = factory();
    ComPtr<IWICStream> stream;
    if (!wic || FAILED(wic->CreateStream(&stream)) ||
        FAILED(stream->InitializeFromFilename(stage.c_str(), GENERIC_WRITE)) ||
        !writePng(stream.Get(), image)) return false;
    stream.Reset();
    if (!MoveFileExW(stage.c_str(), filename.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
        return false;
    cleanup.path = nullptr;
    return true;
} catch (...) { return false; }

} // namespace snaplite
