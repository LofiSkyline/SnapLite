#pragma once

#include "annotations.h"
#include "selection.h"

namespace snaplite {
enum class Button {
    None,Hand,Rectangle,Ellipse,Arrow,Pen,Text,Number,Mosaic,Cover,
    Color,Weight,Undo,Redo,OCR,Pin,Save,Cancel,Copy,Red,Orange,Blue,Green,Black,White
};

Tool drawingTool(Button id);
struct Toolbar {
    struct Item { Button id; RECT r; };
    std::vector<Item> items;
    RECT frame{},swatches{};
    Button hot{},down{};
    bool colors{};
    int dpi=96;
    int px(int n) const { return MulDiv(n,dpi,96); }
    void layout(RECT selection,RECT area,int scale,const Annotations& notes);
    bool contains(POINT p) const { return PtInRect(&frame,p) || PtInRect(&swatches,p); }
    Button hit(POINT p) const;
    void paint(Drawing& draw,const Annotations& notes,RECT area) const;
    bool activate(Button id,Annotations& notes);
};
} // namespace snaplite
