#pragma once
#include "image.h"
#include <memory>

namespace snaplite {

namespace ocr {
struct Prepared;
using Prefetch = std::shared_ptr<Prepared>;

// Call on the UI thread. Preparation never opens a viewer or accesses the
// clipboard. Release the handle when the selection changes to drop queued work.
Prefetch prepare(Image image);

// Creates the viewer hidden. A passive viewer never changes the clipboard
// automatically, including on retries.
HWND createViewer(HWND owner, Image image, bool autoCopy, Prefetch prepared = {});

struct Result {
    std::wstring text, language, error;
    std::vector<std::wstring> languages;
    bool scaled{};
};

// Synchronous entry point for the background worker and synthetic OCR checks.
// Must run on a dedicated thread, never the UI's single-threaded apartment.
Result recognize(const Image& image, const std::wstring& language = {});
} // namespace ocr

// UI-thread operations. Closing a result cancels its pending clipboard write.
void showOCR(HWND owner, Image image, ocr::Prefetch prepared = {});
void closeOCR();
} // namespace snaplite
