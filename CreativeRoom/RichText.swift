import AppKit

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
    var valid: Bool { (0...1).contains(opacity ?? 1) && location >= 0 && length >= 0 && location < Int.max-length && size.isFinite && (1...2048).contains(size) && tracking.isFinite }
}
extension Layer {
    var attributedText: NSAttributedString {
        let result = NSMutableAttributedString(string:text,attributes:textAttributes())
        for run in textRuns ?? [] where run.valid && run.location+run.length <= result.length {
            result.addAttributes([.font:NSFont(name:run.fontName,size:run.size) ?? NSFont.systemFont(ofSize:run.size),
                                  .foregroundColor:NSColor(hex:run.color).withAlphaComponent(run.opacity ?? 1),.underlineStyle:run.underline,
                                  .strikethroughStyle:run.strike,.kern:run.tracking],range:NSRange(location:run.location,length:run.length))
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
                                tracking:attributes[.kern] as? Double ?? 0))
        }
        textRuns = runs.isEmpty ? nil : runs
    }
}
