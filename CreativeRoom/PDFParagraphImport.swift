import AppKit
import CoreText

/// PDF paint commands describe glyphs, not editable paragraphs. Reconstruct only
/// adjacent horizontal text in paint order, keeping page artwork and columns apart.
enum PDFParagraphImport {
    private struct Fragment {
        let layer: Layer
        let baseline: CGPoint
        let right: CGFloat
    }

    private struct Line {
        var spans: [Fragment]
        var first: Fragment { spans[0] }
        var last: Fragment { spans[spans.count - 1] }
        var width: CGFloat { last.right - first.baseline.x }

        func accepts(_ next: Fragment) -> Bool {
            let size = first.layer.fontSize
            let gap = next.baseline.x - last.right
            return abs(next.baseline.y - first.baseline.y) < size * 0.06 &&
                next.baseline.x > last.baseline.x && (-size * 0.3 ... size * 0.72).contains(gap)
        }

        func continues(after previous: Line, widest: CGFloat, leading: CGFloat?) -> Bool {
            let size = first.layer.fontSize
            let step = first.baseline.y - previous.first.baseline.y
            guard (size * 0.98 ... size * 1.7).contains(step),
                  abs(first.baseline.x - previous.first.baseline.x) <= size * 0.15,
                  leading.map({ abs(step - $0) < size * 0.18 }) ?? true,
                  !first.layer.text.trimmingCharacters(in: .whitespaces).hasPrefix("•") else { return false }
            // Keep a standalone heading separate from the following body copy.
            let faces = Set(previous.spans.map { $0.layer.fontName })
            guard spans.contains(where: { faces.contains($0.layer.fontName) }) else { return false }
            let word = first.layer.text.split(whereSeparator: \.isWhitespace).first ?? ""
            let advance = (String(word) as NSString).size(withAttributes: [.font: first.layer.font]).width
            return previous.width + advance + size * 0.8 >= max(widest, width)
        }
    }

    static func place(_ layers: [Layer], geometry: [String: PDFLineLayout]) -> [Layer] {
        var result = [Layer]()
        var lines = [Line]()
        var current: Line?
        var widest: CGFloat = 0

        func finishParagraph() {
            if !lines.isEmpty { result.append(combine(lines)) }
            lines.removeAll(keepingCapacity: true)
            widest = 0
        }
        func finishLine() {
            guard let line = current else { return }
            if let last = lines.last {
                let leading = lines.count > 1 ? (last.first.baseline.y - lines[0].first.baseline.y) / Double(lines.count - 1) : nil
                if !line.continues(after: last, widest: widest, leading: leading) { finishParagraph() }
            }
            lines.append(line)
            widest = max(widest, line.width)
            current = nil
        }

        for var layer in layers {
            guard let metrics = geometry[layer.id.uuidString.lowercased()] else {
                finishLine(); finishParagraph()
                result.append(layer)
                continue
            }
            let right = metrics.x + layer.width - 0.1 * layer.fontSize
            metrics.place(&layer)
            guard abs(layer.angle) < 0.001, !layer.text.contains(where: \.isNewline) else {
                finishLine(); finishParagraph()
                result.append(layer)
                continue
            }
            let fragment = Fragment(layer: layer, baseline: CGPoint(x: metrics.x, y: metrics.y), right: right)
            if let first = current?.first, first.layer.parentID != layer.parentID ||
                abs(first.layer.fontSize - layer.fontSize) > 0.05 || first.layer.opacity != layer.opacity {
                finishLine(); finishParagraph()
            }
            if current?.accepts(fragment) == true { current!.spans.append(fragment) }
            else { finishLine(); current = Line(spans: [fragment]) }
        }
        finishLine(); finishParagraph()
        return result
    }

    private static func combine(_ lines: [Line]) -> Layer {
        let first = lines[0].first
        var layer = first.layer
        guard lines.count > 1 || lines[0].spans.count > 1 else { return layer }
        var text = "", runs = [TextRun](), length = 0
        var breaks = [Int](), width: CGFloat = 0
        for (row, line) in lines.enumerated() {
            if row > 0 {
                // Start with a real paragraph that can reflow when resized. If the PDF
                // used manual line ends, restore them after measuring the native layout.
                breaks.append(length)
                // Keep a printed hyphen or a script without interword spaces at its original line end.
                let last = text.last
                let next = line.first.layer.text.first
                let boundaryNeedsSpace = last != "-" && last != "‐" && last != "\u{00ad}" &&
                    !(last?.isCJK == true && next?.isCJK == true)
                text += boundaryNeedsSpace ? " " : "\n"
                length += 1
            }
            for (index, span) in line.spans.enumerated() {
                let source = span.layer
                // PDFium can attach a separator to both neighboring paint commands.
                // Crop only boundary padding and keep run offsets in UTF-16 coordinates.
                let raw = source.text as NSString
                var kept = NSRange(location: 0, length: raw.length)
                if index > 0 && text.last?.isWhitespace == true {
                    while kept.length > 0 && raw.character(at: kept.location) == 32 {
                        kept.location += 1
                        kept.length -= 1
                    }
                }
                if index == line.spans.count - 1 {
                    while kept.length > 0 && raw.character(at: NSMaxRange(kept) - 1) == 32 { kept.length -= 1 }
                }
                guard kept.length > 0 else { continue }
                let value = raw.substring(with: kept)
                if index > 0, let a = text.last, let b = value.first,
                   !a.isWhitespace, !b.isWhitespace, !",.;:!?)]}".contains(b),
                   span.baseline.x - line.spans[index-1].right > source.fontSize * 0.19 {
                    text += " "
                    length += 1
                }
                let styles = source.textRuns ?? [TextRun(location: 0, length: source.text.utf16.count,
                    fontName: source.fontName ?? source.font.fontName, size: source.fontSize, color: source.fill,
                    systemBold: source.bold)]
                for var run in styles {
                    let range = NSIntersectionRange(kept, NSRange(location: run.location, length: run.length))
                    guard range.length > 0 else { continue }
                    run.location = length + range.location - kept.location
                    run.length = range.length
                    runs.append(run)
                }
                text += value
                length += kept.length
            }
            width = max(width, line.width)
        }
        layer.text = text
        layer.name = String(text.prefix(80))
        layer.textRuns = runs
        if lines.count > 1 {
            var settings = layer.typography
            settings.lineHeight = (lines.last!.first.baseline.y - first.baseline.y) / Double(lines.count - 1)
            layer.typeSettings = settings
            layer.textResizing = .autoHeight
            layer.width = ceil(width) + 2
            let attributed = layer.attributedText
            let glyphs = GlyphLayout(attributed, width: layer.width)
            var starts = [Int]()
            glyphs.layout.enumerateLineFragments(forGlyphRange: glyphs.range) { _, _, _, range, _ in
                starts.append(glyphs.layout.characterIndexForGlyph(at: range.location))
            }
            if Array(starts.dropFirst()) != breaks.map({ $0 + 1 }) {
                let explicit = NSMutableString(string: text)
                var start = 0
                for end in breaks + [length] {
                    let row = attributed.attributedSubstring(from: NSRange(location: start, length: end-start))
                    width = max(width, CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(row), nil, nil, nil)))
                    if end < length { explicit.replaceCharacters(in: NSRange(location: end, length: 1), with: "\n") }
                    start = end + 1
                }
                layer.text = explicit as String
                layer.width = ceil(width) + 2
            }
        }
        layer.fitEditedText()
        let rect = layer.textDrawingRect
        let layout = GlyphLayout(layer.attributedText, width: rect.width)
        let glyphBaseline = layout.layout.location(forGlyphAt: 0).y
        layer.x = first.baseline.x
        layer.y += first.baseline.y - rect.minY - glyphBaseline
        return layer
    }
}

private extension Character {
    var isCJK: Bool {
        guard let scalar = unicodeScalars.first else { return false }
        return scalar.properties.isIdeographic || (0x3040...0x30FF).contains(scalar.value)
    }
}
