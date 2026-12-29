#pragma once

#include <d2d1.h>
#include <dwrite.h>
#include <wrl/client.h>
#include <algorithm>
#include <map>
#include <string_view>

namespace snaplite {
using Microsoft::WRL::ComPtr;

inline constexpr unsigned ink = 0x1B1C20;
inline constexpr unsigned paper = 0xFFFFFF;
inline constexpr unsigned yellow = 0xFFCB36;
inline constexpr unsigned muted = 0x979AA4;

inline D2D1_RECT_F rectF(RECT r) {
    return D2D1::RectF(float(r.left), float(r.top), float(r.right), float(r.bottom));
}

// One retained target per visible tool. All coordinates are physical pixels.
// Drop the target when a tool closes or Direct2D signals a device reset.
struct Drawing {
    ComPtr<ID2D1Factory> factory;
    ComPtr<IDWriteFactory> type;
    ComPtr<ID2D1HwndRenderTarget> target;
    ComPtr<ID2D1SolidColorBrush> brush;
    std::map<int, ComPtr<IDWriteTextFormat>> fonts;

    bool prepare(HWND window) {
        RECT client{};
        GetClientRect(window, &client);
        const auto size = D2D1::SizeU(client.right, client.bottom);
        if (!size.width || !size.height) return false;
        if (target) {
            const auto old = target->GetPixelSize();
            if (size.width == old.width && size.height == old.height) return true;
            return SUCCEEDED(target->Resize(size));
        }
        if (FAILED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, factory.ReleaseAndGetAddressOf())) ||
            FAILED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
                reinterpret_cast<IUnknown**>(type.ReleaseAndGetAddressOf())))) return false;
        auto properties = D2D1::RenderTargetProperties();
        properties.dpiX = properties.dpiY = 96;
        const auto windowProperties = D2D1::HwndRenderTargetProperties(window, size);
        if (FAILED(factory->CreateHwndRenderTarget(properties, windowProperties, &target))) return false;
        if (FAILED(target->CreateSolidColorBrush(D2D1::ColorF(paper), &brush))) {
            target.Reset();
            return false;
        }
        return true;
    }
    ID2D1Brush* color(unsigned rgb, float alpha = 1.f) {
        brush->SetColor(D2D1::ColorF(rgb, alpha));
        return brush.Get();
    }
    void fill(RECT r, unsigned rgb, float radius = 0, float alpha = 1) {
        if (r.left >= r.right || r.top >= r.bottom) return;
        if (radius > 0) target->FillRoundedRectangle(D2D1::RoundedRect(rectF(r), radius, radius), color(rgb, alpha));
        else target->FillRectangle(rectF(r), color(rgb, alpha));
    }
    void stroke(RECT r, unsigned rgb, float weight = 1, float radius = 0) {
        target->DrawRoundedRectangle(D2D1::RoundedRect(rectF(r), radius, radius), color(rgb), weight);
    }
    void line(float x1, float y1, float x2, float y2, unsigned rgb, float weight = 1) {
        target->DrawLine({x1,y1}, {x2,y2}, color(rgb), weight);
    }
    void text(std::wstring_view value, RECT r, int px, unsigned rgb, bool bold = false,
              DWRITE_TEXT_ALIGNMENT align = DWRITE_TEXT_ALIGNMENT_CENTER) {
        auto& font = fonts[bold ? -px : px];
        if (!font) {
            if (FAILED(type->CreateTextFormat(L"Microsoft YaHei UI", nullptr,
                bold ? DWRITE_FONT_WEIGHT_SEMI_BOLD : DWRITE_FONT_WEIGHT_NORMAL,
                DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, float(px), L"zh-CN", &font))) return;
            font->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
            font->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
        }
        font->SetTextAlignment(align);
        target->DrawText(value.data(), static_cast<UINT32>(value.size()), font.Get(),
                         rectF(r), color(rgb), D2D1_DRAW_TEXT_OPTIONS_CLIP);
    }
};

inline RECT monitorArea(POINT p, bool work) {
    MONITORINFO m{};
    m.cbSize = sizeof(m);
    if (GetMonitorInfoW(MonitorFromPoint(p, MONITOR_DEFAULTTONEAREST), &m)) return work ? m.rcWork : m.rcMonitor;
    return {0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN)};
}
} // namespace snaplite
