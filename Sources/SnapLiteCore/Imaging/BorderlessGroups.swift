import CoreGraphics
import Foundation

/// Only rectangles survive the background pass. Positions are display-local points.
struct BorderlessGroup: Sendable {
    let lines: [CGRect]
    let paragraph: CGRect
    let block: CGRect?
    let attachment: CGRect?

    // A wide paragraph can have a short last line. Don't let empty space to
    // the right of that line claim an unrelated button or column.
    func prefersParagraph(at point: CGPoint) -> Bool {
        guard lines.count <= 18 else { return false }
        return lines.contains { line in
            line.insetBy(dx: -3, dy: -min(8, line.height / 2)).contains(point)
        }
    }
}

/// Infer compact reading groups from the existing edge masks. Keep the initial
/// mouse-local pass independent: its crop may cut a line or message in half.
enum BorderlessGroups {
    private struct Scope: Hashable {
        let window: Int?
        let panel: Int?
    }

    private struct Paragraph {
        var rows: [CGRect]
        var bounds: CGRect

        init(_ line: CGRect) {
            rows = [line]
            bounds = line
        }

        mutating func append(_ line: CGRect) {
            rows.append(line)
            bounds = bounds.union(line)
        }
    }

    static func detect(_ layout: SelectionEdges.Layout, canvas: CGRect, windows: [CGRect]) -> [BorderlessGroup] {
        // Dense photos and patterns can produce thousands of spurious components.
        // Fall back to the ordinary edge targets rather than pairing them all.
        guard !Task.isCancelled, layout.text.count + layout.fragments.count <= 1800,
              layout.outlines.count <= 1200, layout.dividers.count < 512 else { return [] }
        let panels = layout.outlines.filter { $0.width >= 24 && $0.height >= 22 }
            .sorted { $0.width * $0.height < $1.width * $1.height }
        let walls = layout.dividers
        let horizontal = walls.filter { $0.width > $0.height }
        let vertical = walls.filter { $0.height > $0.width }

        // Reject a fragment that spans visible windows. Two controls or cards
        // also form distinct scopes, even if their labels happen to align.
        func scope(_ rect: CGRect) -> Scope? {
            let inside = rect.insetBy(dx: 1, dy: 1)
            let win = windows.firstIndex { $0.intersects(inside) }
            if let win, !windows[win].contains(inside) { return nil }
            let panel = panels.firstIndex { $0.height >= rect.height + 4 && $0.contains(inside) }
            return Scope(window: win, panel: panel)
        }

        var byScope: [Scope: [CGRect]] = [:]
        for line in layout.text + layout.fragments {
            guard line.height <= 40, line.width > 1.25 * line.height,
                  let key = scope(line) else { continue }
            if line.height >= 22 && panels.contains(line) { continue }
            byScope[key, default: []].append(line)
        }
        let textPanels = byScope.compactMap { key, lines -> CGRect? in
            guard let i = key.panel, lines.contains(where: { $0.height >= 11 && $0.width >= 30 }) else { return nil }
            return panels[i]
        }
        var graphics: [Scope: [CGRect]] = [:]
        for image in panels + layout.illustrations + layout.markers {
            guard let key = scope(image), byScope[key] != nil else { continue }
            graphics[key, default: []].append(image)
        }
        var groups: [BorderlessGroup] = []
        for (key, fragments) in byScope {
            if Task.isCancelled { return [] }
            let region = (key.window.map { windows[$0] } ?? canvas)
                .intersection(key.panel.map { panels[$0] } ?? canvas)
            let pictures = graphics[key] ?? []
            let icons = pictures.filter {
                (12...70).contains($0.height) && (0.78...1.25).contains($0.width / $0.height)
            }
            let art = pictures.filter { $0.height >= 45 && $0.width >= 84 && !textPanels.contains($0) }
            let rows = joinFragments(fragments, dividers: vertical)
            let paragraphs = groupRows(rows, icons: icons, dividers: horizontal)
            for para in paragraphs {
                guard let first = para.rows.first, para.bounds.width >= 44 else { continue }
                let body = para.bounds
                let pad = min(6, max(3, (first.height / 4).rounded()))
                if para.rows.count > 1 {
                    let inner = body.insetBy(dx: 1, dy: 1)
                    if pictures.contains(where: { $0.height >= 22 && $0.intersects(inner) }) { continue }
                    if rows.contains(where: { $0.intersects(inner) && !para.rows.contains($0) }) { continue }
                }
                let lines = para.rows.map { $0.insetBy(dx: -2, dy: -2).intersection(region) }
                let text = lines.count > 1 ? body.insetBy(dx: -pad, dy: -pad).intersection(region) : lines[0]
                var block = body
                // An avatar can be aligned with the author above the first line.
                // Never reach beyond a separator or take the next message's icon.
                if let icon = nearbyIcon(for: first, icons: icons, allowHeader: true),
                   !separated(icon, body, by: walls) {
                    block = block.union(icon)
                    for label in rows where label.minY >= icon.minY - 4 && label.maxY < first.minY &&
                        label.minX >= first.minX - 5 && label.maxX <= max(body.maxX, first.minX + 160) {
                        block = block.union(label)
                    }
                }

                // Aligned wide artwork directly below a paragraph belongs to its
                // outer selection level. A neighbouring text panel does not.
                let image = art.lazy.filter {
                    let gap = $0.minY - body.maxY
                    return gap >= 0 && gap <= min(20, 1.3 * first.height) &&
                        $0.width <= max(320, body.width * 2) &&
                        abs($0.minX - body.minX) <= 10 && !separated(body, $0, by: horizontal)
                }.min { $0.minY < $1.minY }
                if let image { block = block.union(image) }
                let outer = block == body ? nil : block.insetBy(dx: -pad, dy: -pad).intersection(region)
                // Single, uninterrupted lines already have their own edge target.
                if para.rows.count > 1 || outer != nil || !fragments.contains(first) {
                    groups.append(BorderlessGroup(lines: lines, paragraph: text, block: outer, attachment: image))
                }
            }
        }
        return groups
    }

    private static func joinFragments(_ fragments: [CGRect], dividers: [CGRect]) -> [CGRect] {
        let ordered = fragments.sorted { $0.midY < $1.midY }
        var bands: [[CGRect]] = []
        var start = 0
        while start < ordered.count {
            let first = ordered[start]
            var end = start + 1
            while end < ordered.count && ordered[end].midY - first.midY <= min(5, first.height * 0.35) {
                end += 1
            }
            bands.append(ordered[start..<end].sorted { $0.minX < $1.minX })
            start = end
        }
        var rows: [CGRect] = []
        for (i, band) in bands.enumerated() {
            var row = band[0]
            for fragment in band.dropFirst() {
                // Bridge spaces and CJK punctuation, but leave column gutters intact.
                let gap = fragment.minX - row.maxX
                let height = min(row.height, fragment.height)
                if gap <= min(18, height * 1.05), height >= max(row.height, fragment.height) * 0.63,
                   !repeatedGutter(before: fragment, band: i, in: bands),
                   !separated(row, fragment, by: dividers) {
                    row = row.union(fragment)
                } else {
                    rows.append(row)
                    row = fragment
                }
            }
            rows.append(row)
        }
        return rows
    }

    /// A gap repeated at the same x on a neighbouring row is more likely a
    /// column gutter than a word space or punctuation.
    private static func repeatedGutter(before fragment: CGRect, band: Int, in bands: [[CGRect]]) -> Bool {
        for i in [band - 1, band + 1] where bands.indices.contains(i) {
            let neighbor = bands[i]
            for j in neighbor.indices.dropFirst() {
                let piece = neighbor[j]
                if abs(piece.minX - fragment.minX) <= 2, abs(piece.midY - fragment.midY) < fragment.height * 2.5,
                   piece.minX - neighbor[j - 1].maxX >= 8 { return true }
            }
        }
        return false
    }

    private static func groupRows(_ rows: [CGRect], icons: [CGRect], dividers: [CGRect]) -> [Paragraph] {
        var paragraphs: [Paragraph] = []
        var active: [Int] = []
        for row in rows where row.width >= 18 && row.height >= 9 {
            if Task.isCancelled { return [] }
            active.removeAll { row.minY - paragraphs[$0].bounds.maxY > 16 }
            let startsItem = nearbyIcon(for: row, icons: icons, allowHeader: false) != nil
            let match = startsItem ? nil : active.last { index in
                let p = paragraphs[index]
                guard let previous = p.rows.last else { return false }
                let height = max(row.height, previous.height)
                let gap = row.minY - previous.maxY
                let left = abs(row.minX - p.bounds.minX)
                let right = abs(row.maxX - p.bounds.maxX)
                let indent = p.rows.count == 1 && previous.minX > row.minX && left <= 2.3 * height && right < height
                guard gap >= -1, gap <= min(16, height * 0.84),
                      min(row.height, previous.height) >= height * 0.68,
                      min(left, right) <= max(5, height * 0.52) || indent,
                      previous.width >= min(44, row.width * 0.55),
                      !separated(previous, row, by: dividers) else { return false }
                // A short last line followed by a return to full width usually
                // begins a new paragraph, even without an extra blank line.
                if previous.width < p.bounds.width * 0.6 && row.width > previous.width * 1.5 { return false }
                return true
            }
            if let match {
                paragraphs[match].append(row)
            } else {
                active.append(paragraphs.count)
                paragraphs.append(Paragraph(row))
            }
        }
        return paragraphs
    }

    private static func nearbyIcon(for row: CGRect, icons: [CGRect], allowHeader: Bool) -> CGRect? {
        icons.lazy.filter { icon in
            if allowHeader && icon.height < 22 { return false }
            let gap = max(row.minX - icon.maxX, icon.minX - row.maxX)
            let dy = row.minY - icon.minY
            return gap >= 2 && gap <= 28 && dy >= -5 && dy <= (allowHeader ? icon.height + 3 : 7)
        }.min { abs(row.minY - $0.minY) < abs(row.minY - $1.minY) }
    }

    private static func separated(_ a: CGRect, _ b: CGRect, by rules: [CGRect]) -> Bool {
        guard !rules.isEmpty else { return false }
        let extent = a.union(b)
        return rules.contains { $0.intersects(extent) && !$0.intersects(a) && !$0.intersects(b) }
    }
}
