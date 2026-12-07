import SwiftUI
import UniformTypeIdentifiers

extension Design {
    var nativeType: UTType { workspace == .vector ? .creativeVector : workspace == .slides ? .creativeSlides : .creativeRoom }
}

enum DesignWorkspace: String, CaseIterable, Codable {
    case design = "Design", slides = "Slides", vector = "Vector"

    var tabIcon: String {
        switch self {
        case .design: "square.on.square"
        case .slides: "play.rectangle"
        case .vector: "point.topleft.down.to.point.bottomright.curvepath"
        }
    }

    func newDocument() -> Design {
        var design = Design()
        design.workspace = self == .design ? nil : self
        switch self {
        case .design: break
        case .slides:
            design.boards[0].name = "Presentation"
            design.boards[0].addSlide()
        case .vector:
            design.boards[0].name = "Artwork"
            design.boards[0].layers = [Layer(kind: .frame, name: "Artboard 1", x: 0, y: 0,
                                             width: 1024, height: 1024, fill: "FFFFFF")]
        }
        return design
    }
}

extension Artboard {
    var slides: [Layer] { layers.filter { $0.parentID == nil && $0.kind == .frame && $0.isGroup != true && $0.isSection != true } }

    @discardableResult mutating func addSlide(following selectedID: UUID? = nil) -> UUID {
        let existing = slides
        let reference = existing.first { $0.id == selectedID } ?? existing.last
        let usedNames = Set(existing.map(\.name))
        var name = reference?.name ?? "Slide 0"
        repeat { name = Self.nextSlideName(after: name) } while usedNames.contains(name)
        let bottom = existing.map { $0.rect.maxY }.max()
        let frame = Layer(kind: .frame, name: name, x: reference?.x ?? 0,
                          y: bottom.map { $0 + 96 } ?? 0, width: 1280, height: 720, fill: "FFFFFF")
        let title = Layer(kind: .text, name: "Title", x: 80, y: 82, width: 1120, height: 92,
                          fill: "212125", text: "Slide title", fontSize: 64, bold: true, parentID: frame.id)
        let body = Layer(kind: .text, name: "Body", x: 80, y: 202, width: 1120, height: 90,
                         fill: "50505B", text: "Add your text", fontSize: 32, parentID: frame.id)
        layers.append(contentsOf: [frame, title, body])
        return frame.id
    }

    private static func nextSlideName(after name: String) -> String {
        let base = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var digits = Array(base.utf8.reversed().prefix { (48...57).contains($0) })
        guard !digits.isEmpty else { return (base.isEmpty ? "Slide" : base) + " 2" }
        let prefix = base.dropLast(digits.count)
        for i in digits.indices {
            if digits[i] < 57 {
                digits[i] += 1
                return prefix + String(decoding: digits.reversed(), as: UTF8.self)
            }
            digits[i] = 48
        }
        return prefix + "1" + String(decoding: digits.reversed(), as: UTF8.self)
    }

}

struct DevInspector: View {
    let layer: Layer?
    let board: Artboard
    let onError: (String) -> Void
    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    static func css(_ layer: Layer) -> String {
        func n(_ value: Double) -> String {
            value.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(0...3)))
        }
        var lines = ["width: " + n(layer.width) + "px", "height: " + n(layer.height) + "px"]
        if layer.hasTransform {
            var transforms: [String] = []
            if layer.angle != 0 { transforms.append("rotate(" + n(-layer.angle) + "deg)") }
            if layer.flippedX == true { transforms.append("scaleX(-1)") }
            if layer.flippedY == true { transforms.append("scaleY(-1)") }
            lines.append("transform: " + transforms.joined(separator: " "))
        }
        if layer.hasRoundedCorners {
            let r = layer.resolvedCorners
            lines.append("border-radius: " + (r.uniform.map { [$0] } ?? r.clockwise).map { n($0) + "px" }.joined(separator: " "))
        }
        if layer.opacity < 1 { lines.append("opacity: " + n(layer.opacity)) }
        if let fill = layer.fillStack.last(where: { $0.hidden != true }), fill.kind == .solid, let stop = fill.stops.first {
            let alpha = (fill.opacity ?? 1) * stop.alpha
            let suffix = alpha < 1 ? String(format: "%02X", Int((alpha * 255).rounded())) : ""
            lines.append((layer.kind == .text ? "color: #" : "background-color: #") + stop.hex + suffix)
        }
        if layer.kind == .text {
            lines.append("font-size: " + n(layer.fontSize) + "px")
            lines.append("text-align: " + (layer.typography.alignment == .justified ? "justify" : layer.typography.alignment.rawValue))
        }
        if let flow = layer.stack {
            lines += flow.axis == .grid ? ["display: grid"] : ["display: flex", "flex-direction: " + (flow.axis == .horizontal ? "row" : "column")]
            lines += ["gap: " + n(flow.gap) + "px", "padding: " + [flow.top,flow.right,flow.bottom,flow.left].map { n($0 ?? flow.padding) + "px" }.joined(separator: " ")]
        }
        return lines.map { $0 + ";" }.joined(separator: "\n")
    }

    var body: some View {
        if let layer {
            Label(layer.name, systemImage: layer.icon).font(.headline)
            LabeledContent("Type", value: layer.typeName)
            LabeledContent("Position", value: "\(layer.x.formatted()) × \(layer.y.formatted())")
            if let parent = layer.parentID.flatMap({ board.scene.byID[$0]?.layer.name }) {
                LabeledContent("Parent", value: parent)
            }
            Divider()
            Text("CSS properties").font(.headline)
            Text(Self.css(layer)).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            HStack {
                Button("Copy CSS") { copy(Self.css(layer)) }
                Button("Copy SVG") {
                    do { copy(String(decoding: try SVGExport.data(for: board.exportArea(selection: [layer.id])), as: UTF8.self)) }
                    catch { onError(error.localizedDescription) }
                }
            }
        } else {
            Text("Select a layer to inspect its dimensions, CSS and SVG.").foregroundStyle(.secondary)
        }
    }
}
