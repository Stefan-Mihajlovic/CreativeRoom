import AppKit
import CoreText

struct TextRun: Codable, Equatable {
    var location: Int
    var length: Int
    var fontName: String
    var size: Double
    var color: String
    var opacity: Double?
    var underline: Int = 0
    var strike: Int = 0
    var tracking: Double = 0
    var weight: Double?
    var systemBold: Bool?
    var italic: Bool?
    var strokePercent: Double?

    var face: (font: NSFont, stroke: Double) {
        // AppKit can resolve a saved private system face to Times New Roman. Recreate
        // that face through the system font API when editing an imported paragraph.
        let system = fontName.hasPrefix(".SF") || fontName.hasPrefix(".AppleSystemUIFont")
        let fallbackWeight: NSFont.Weight = systemBold == true || (system && fontName.localizedCaseInsensitiveContains("bold")) ? .bold : .regular
        var base = (system ? nil : NSFont(name: fontName, size: size)) ?? NSFont.systemFont(ofSize: size, weight: fallbackWeight)
        var stroke = strokePercent ?? 0
        if systemBold == true && !NSFontManager.shared.traits(of: base).contains(.boldFontMask) {
            // PowerPoint emboldens an explicitly named face in place, preserving its advances.
            if italic != nil, fontName.caseInsensitiveCompare(base.displayName ?? "") == .orderedSame,
               fontName.caseInsensitiveCompare(base.familyName ?? "") != .orderedSame {
                stroke = -3
            } else {
                base = NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask)
            }
        }
        if italic == true || (system && italic == nil && fontName.localizedCaseInsensitiveContains("italic")) {
            base = NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
        }
        if let weight {
            let descriptor = base.fontDescriptor.addingAttributes([.variation: [NSNumber(value: 0x77676874): weight]])
            base = NSFont(descriptor: descriptor, size: size) ?? base
        }
        return (base, stroke)
    }

    var font: NSFont { face.font }

    var valid: Bool { strokePercent?.isFinite != false && weight?.isFinite != false && (0...1).contains(opacity ?? 1) && location >= 0 && length >= 0 && location < Int.max-length && size.isFinite && (1...2048).contains(size) && tracking.isFinite }
}
extension Layer {
    var attributedText: NSAttributedString {
        let result = NSMutableAttributedString(string:text,attributes:textAttributes())
        for run in textRuns ?? [] where run.valid && run.location+run.length <= result.length {
            let face = run.face
            result.addAttributes([.font:face.font, .strokeWidth:face.stroke,
                                  .foregroundColor:NSColor(hex:run.color).withAlphaComponent(run.opacity ?? 1),.underlineStyle:run.underline,
                                  .strikethroughStyle:run.strike,.kern:run.tracking],range:NSRange(location:run.location,length:run.length))
        }
        if text.contains("•"), let base = textAttributes()[.paragraphStyle] as? NSParagraphStyle {
            for (range, bullet) in listParagraphs(in: nil) {
                guard let bullet, range.length > 0 else { continue }
                result.addAttribute(.paragraphStyle, value: bullet.style(base: base, font: font), range: range)
            }
        }
        return result
    }
    mutating func readRichText(_ value: NSAttributedString) {
        text = value.string
        var runs: [TextRun] = []
        value.enumerateAttributes(in:NSRange(location:0,length:value.length)) { attributes,range,_ in
            let font = attributes[.font] as? NSFont ?? self.font
            let ink = attributes[.foregroundColor] as? NSColor
            runs.append(TextRun(location:range.location,length:range.length,fontName:font.fontName,size:font.pointSize,
                                color:ink?.hex ?? fill, opacity: ink.flatMap { $0.alphaComponent == 1 ? nil : $0.alphaComponent },
                                underline:attributes[.underlineStyle] as? Int ?? 0,strike:attributes[.strikethroughStyle] as? Int ?? 0,
                                tracking:attributes[.kern] as? Double ?? 0,
                                weight: font.axisWeight,
                                systemBold: font.fontName.hasPrefix(".") && NSFontManager.shared.traits(of: font).contains(.boldFontMask) ? true : nil,
                                strokePercent: attributes[.strokeWidth] as? Double))
        }
        textRuns = runs.isEmpty ? nil : runs
    }
}

private extension NSFont {
    var axisWeight: Double? {
        (CTFontCopyVariation(self as CTFont) as? [NSNumber: Double])?[NSNumber(value: 0x77676874)]
    }
}

/// TextKit reports UTF-16 offsets. Keep the source string so a stale selection
/// cannot format different characters after a collaborator replaces the text.
struct CanvasTextSelection: Equatable {
    let layerID: UUID
    let source: String
    let range: NSRange

    func applies(to layer: Layer) -> Bool {
        layerID == layer.id && source == layer.text && range.length > 0 &&
            range.location >= 0 && NSMaxRange(range) <= source.utf16.count
    }
}

extension Layer {
    func characterStyle(at index: Int) -> Layer {
        characterStyle(from: attributedText.attributes(at: index, effectiveRange: nil))
    }

    private func characterStyle(from attributes: [NSAttributedString.Key: Any]) -> Layer {
        var style = self
        let face = attributes[.font] as? NSFont ?? font
        style.fontName = face.fontName.hasPrefix(".") ? nil : face.fontName
        style.fontSize = face.pointSize
        style.bold = NSFontManager.shared.traits(of: face).contains(.boldFontMask) || (attributes[.strokeWidth] as? Double ?? 0) < 0
        var settings = typography
        settings.tracking = attributes[.kern] as? Double ?? 0
        settings.weight = face.axisWeight
        style.typeSettings = settings
        let ink = attributes[.foregroundColor] as? NSColor ?? NSColor(hex: fill)
        var paint = LayerPaint(ink.hex)
        paint.opacity = ink.alphaComponent
        style.setFills([paint])
        return style
    }

    mutating func formatCharacters(_ selection: CanvasTextSelection, change: (inout Layer) -> Void) {
        guard selection.applies(to: self) else { return }
        let original = attributedText
        let result = NSMutableAttributedString(attributedString: original)
        original.enumerateAttributes(in: selection.range) { attributes, range, _ in
            let old = characterStyle(from: attributes)
            var new = old
            change(&new)
            if old.fontName != new.fontName || old.bold != new.bold || old.typography.weight != new.typography.weight || old.fontSize != new.fontSize {
                result.addAttribute(.font, value: new.font, range: range)
                if old.fontName != new.fontName || old.bold != new.bold { result.removeAttribute(.strokeWidth, range: range) }
            }
            if old.typography.tracking != new.typography.tracking {
                result.addAttribute(.kern, value: new.typography.tracking, range: range)
            }
            if old.fill != new.fill || old.paint != new.paint, let paint = new.paint, let stop = paint.stops.first {
                result.addAttribute(.foregroundColor, value: NSColor(hex: stop.hex).withAlphaComponent(stop.alpha * (paint.opacity ?? 1)), range: range)
            }
        }
        readRichText(result)
        fitEditedText()
    }
}

extension Layer {
    mutating func reconcileTextStyle(afterEditing old: Layer) {
        guard kind == .text else { return }
        let faceChanged = old.fontName != fontName || old.bold != bold
        let sizeChanged = old.fontSize != fontSize
        let weightChanged = old.typography.weight != typography.weight
        let spacingChanged = old.typography.tracking != typography.tracking
        let fillChanged = (old.paint != paint || old.fill != fill) && (paint?.kind ?? .solid) == .solid
        if textRuns != nil, text == old.text, faceChanged || sizeChanged || weightChanged || spacingChanged || fillChanged {
            let target = self
            let all = CanvasTextSelection(layerID: id, source: text, range: NSRange(location: 0, length: text.utf16.count))
            formatCharacters(all) { style in
                if faceChanged { style.fontName = target.fontName; style.bold = target.bold }
                if sizeChanged { style.fontSize = target.fontSize }
                if weightChanged || spacingChanged {
                    var settings = style.typography
                    if weightChanged { settings.weight = target.typography.weight }
                    if spacingChanged { settings.tracking = target.typography.tracking }
                    style.typeSettings = settings
                }
                if fillChanged { style.setFills([target.paint ?? LayerPaint(target.fill)]) }
            }
        } else if old.text != text {
            textRuns = nil
            fitEditedText()
        } else if faceChanged || sizeChanged || old.typeSettings != typeSettings {
            fitEditedText()
        }
    }
}

/// The marker stays in the editable string, so selection ranges, copying and older documents agree.
struct BulletParagraph {
    let level: Int
    let prefix: String
    init?(_ line: String) {
        let tabs = line.prefix { $0 == "\t" }
        let rest = line.dropFirst(tabs.count)
        guard rest.hasPrefix("•\t") || rest.hasPrefix("• ") else { return nil }
        level = tabs.count
        prefix = String(tabs) + String(rest.prefix(2))
    }

    static func prefix(level: Int) -> String { String(repeating: "\t", count: max(0, min(level, 8))) + "•\t" }

    func style(base: NSParagraphStyle, font: NSFont) -> NSParagraphStyle {
        let style = base.mutableCopy() as! NSMutableParagraphStyle
        let step = max(6, font.pointSize * 1.25)
        style.defaultTabInterval = step
        style.tabStops = (1...9).map { NSTextTab(textAlignment: .left, location: CGFloat($0) * step) }
        let hanging = prefix.hasSuffix("\t") ? step : ("• " as NSString).size(withAttributes: [.font: font]).width
        style.headIndent = CGFloat(level) * step + hanging
        return style
    }
}

extension Layer {
    enum BulletEdit { case toggle, indent, outdent }

    func listParagraphs(in range: NSRange?) -> [(NSRange, BulletParagraph?)] {
        let source = text as NSString
        let selection = range ?? NSRange(location: 0, length: source.length)
        let span = source.paragraphRange(for: selection)
        var lines: [(NSRange, BulletParagraph?)] = []
        var position = span.location
        repeat {
            let line = source.paragraphRange(for: NSRange(location: position, length: 0))
            lines.append((line, BulletParagraph(source.substring(with: line))))
            position = NSMaxRange(line)
        } while position < NSMaxRange(span)
        return lines
    }

    mutating func formatBullets(_ action: BulletEdit, selection: CanvasTextSelection?) {
        guard kind == .text, selection?.applies(to: self) != false else { return }
        let paragraphs = listParagraphs(in: selection?.range)
        let removing = action == .toggle && paragraphs.allSatisfy { $0.1 != nil }
        let result = NSMutableAttributedString(attributedString: attributedText)
        for (range, bullet) in paragraphs.reversed() {
            let prefix: String
            switch action {
            case .toggle:
                if bullet != nil && !removing { continue }
                prefix = removing ? "" : BulletParagraph.prefix(level: 0)
            case .indent, .outdent:
                guard let bullet else { continue }
                prefix = BulletParagraph.prefix(level: bullet.level + (action == .indent ? 1 : -1))
            }
            result.replaceCharacters(in: NSRange(location: range.location, length: bullet?.prefix.utf16.count ?? 0), with: prefix)
        }
        if textRuns == nil { text = result.string } else { readRichText(result) }
        textVariable = nil
        fitEditedText()
    }
}
