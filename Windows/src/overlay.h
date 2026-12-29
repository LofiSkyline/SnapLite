#pragma once
#include "capture.h"
#include "ocr.h"

namespace snaplite {
enum class Action { None, Pin, Save, Cancel, Copy, OCR };
HWND createOverlay(HWND owner, Snapshot snapshot, bool ocrOnly=false);
void completeCapture(HWND owner, Action action, Image image, POINT location, ocr::Prefetch prepared={});
} // namespace snaplite
