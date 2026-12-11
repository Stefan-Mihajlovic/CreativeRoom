import SwiftUI
import UniformTypeIdentifiers
import ImageIO

extension UTType {
    static let creativeVector = UTType(exportedAs: "studio.creativeroom.vector", conformingTo: .json)
    static let creativeSlides = UTType(exportedAs: "studio.creativeroom.slides", conformingTo: .json)
    static let creativeRoom = UTType(exportedAs: "studio.creativeroom.document", conformingTo: .json)
}

enum ShapeKind: String, Codable, CaseIterable {
    case rectangle, ellipse, polygon, star, line, arrow, text, pencil, image, video, frame, pen

    var symbol: String {
        switch self {
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .polygon: "triangle"
        case .star: "star"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .text: "textformat"
        case .pencil: "scribble"
        case .image: "photo"
        case .video: "film"
        case .pen: "point.topleft.down.to.point.bottomright.curvepath"
        case .frame: "number"
        }
    }
}

struct PenNode: Codable, Equatable {
    var point: CGPoint
    var handle = CGSize.zero
}

struct CornerRadii: Codable, Equatable {
    var topLeft, topRight, bottomRight, bottomLeft: Double
    var clockwise: [Double] { [topLeft, topRight, bottomRight, bottomLeft] }
    var uniform: Double? { topLeft == topRight && topLeft == bottomRight && topLeft == bottomLeft ? topLeft : nil }
    static func all(_ r: Double) -> Self { Self(topLeft: r, topRight: r, bottomRight: r, bottomLeft: r) }

    func path(in rect: CGRect) -> NSBezierPath {
        if let uniform {
            let r = max(0, min(uniform, rect.width / 2, rect.height / 2))
            return NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r)
        }
        // Scale all four together if adjacent arcs would meet beyond an edge.
        let horizontal = max(topLeft + topRight, bottomLeft + bottomRight)
        let vertical = max(topLeft + bottomLeft, topRight + bottomRight)
        let scale = min(1, horizontal > 0 ? rect.width / horizontal : 1, vertical > 0 ? rect.height / vertical : 1)
        let tl = CGPoint(x: rect.minX, y: rect.minY), tr = CGPoint(x: rect.maxX, y: rect.minY)
        let bl = CGPoint(x: rect.minX, y: rect.maxY), br = CGPoint(x: rect.maxX, y: rect.maxY)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: tl.x + topLeft * scale, y: tl.y))
        for (vertex, next, radius) in [(tr, br, topRight), (br, bl, bottomRight), (bl, tl, bottomLeft), (tl, tr, topLeft)] {
            if radius > 0 { path.addArc(tangent1End: vertex, tangent2End: next, radius: radius * scale) }
            else { path.addLine(to: vertex) }
        }
        path.closeSubpath()
        return NSBezierPath(cgPath: path)
    }
}

struct Layer: Identifiable, Codable, Equatable {
    var id = UUID()
    var kind: ShapeKind
    var name: String
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var fill = "7554F8"
    var paint: LayerPaint?
    var numberVariables: [String: UUID]?
    var extraFills: [LayerPaint]?
    var noFill: Bool?
    var strokes: [LayerStroke]?
    var effects: [LayerEffect]?
    var stroke = "222038"
    var strokeWidth = 0.0
    // Document coordinates point down; the inspector measures positive angles counterclockwise.
    var rotation: Double?
    var flippedX: Bool?
    var flippedY: Bool?
    var angle: Double { rotation ?? 0 }
    static func normalizedAngle(_ degrees: Double) -> Double {
        let a = degrees.truncatingRemainder(dividingBy: 360)
        return a > 180 ? a - 360 : a < -180 ? a + 360 : a
    }
    mutating func setAngle(_ degrees: Double) {
        let a = Self.normalizedAngle(degrees)
        rotation = abs(a) < 1e-9 ? nil : a
    }
    static func turn(_ degrees: Double, about center: CGPoint) -> CGAffineTransform {
        guard degrees != 0 else { return .identity }
        return CGAffineTransform(translationX: center.x, y: center.y).rotated(by: -degrees * .pi / 180)
            .translatedBy(x: -center.x, y: -center.y)
    }
    var hasTransform: Bool { angle != 0 || flippedX == true || flippedY == true }
    var turn: CGAffineTransform {
        guard hasTransform else { return .identity }
        return CGAffineTransform(translationX: rect.midX, y: rect.midY).rotated(by: -angle * .pi / 180)
            .scaledBy(x: flippedX == true ? -1 : 1, y: flippedY == true ? -1 : 1)
            .translatedBy(x: -rect.midX, y: -rect.midY)
    }

    /// Keep the orientation (including handedness) when moving between coordinate systems.
    mutating func setOrientation(_ t: CGAffineTransform, flipX: Bool) {
        let mirrored = t.a*t.d - t.b*t.c < 0
        flippedX = flipX ? true : nil
        flippedY = mirrored != flipX ? true : nil
        let sign = flipX ? -1.0 : 1.0
        setAngle(-atan2(sign*t.b, sign*t.a) * 180 / .pi)
    }
    var corner = 0.0
    var cornerRadii: CornerRadii?
    var resolvedCorners: CornerRadii { cornerRadii ?? .all(corner) }
    var hasRoundedCorners: Bool { cornerRadii.map { $0.clockwise.contains { $0 > 0 } } ?? (corner > 0) }
    mutating func setAllCorners(_ radius: Double) {
        corner = radius
        cornerRadii = nil
        for key in NumberProperty.cornerFields { numberVariables?[key.rawValue] = nil }
    }
    mutating func setCorner(_ key: WritableKeyPath<CornerRadii, Double>, _ radius: Double) {
        var radii = resolvedCorners
        radii[keyPath: key] = radius
        cornerRadii = radii
        numberVariables?[NumberProperty.radius.rawValue] = nil
    }
    var opacity = 1.0
    var text = "Text"
    var fontSize = 44.0
    var bold = false
    var visible = true
    var locked = false
    var supportsCornerRadius: Bool { [.rectangle, .frame, .image, .video].contains(kind) }
    var mockup: MockupRecipe?
    var originalImageData: Data?
    var imageData: Data?
    var movie: EmbeddedMovie?
    var videoPlaying: Bool?
    var videoLoop: Bool?
    var videoMuted: Bool?
    var points: [CGPoint] = []
    var parentID: UUID?
    var clipsContent: Bool?
    var frameFill: Bool?
    var stack: StackLayout?
    var isGroup: Bool?
    var visibilityVariable: UUID?
    var textRuns: [TextRun]?
    var textVariable: UUID?
    var speakerNotes: String?
    var isSlideNumber: Bool?
    var slideEffects: [SlideEffect]?
    var slideTransition: SlideTransition?
    var prototypeTarget: UUID?
    var prototypeInteractions: [PrototypeInteraction]?
    var isSection: Bool?
    var sides: Int?
    var nodes: [PenNode]?
    var contours: [VectorContour]?
    var closedPath: Bool?
    var styleBindings: [String:UUID]?
    var handoff: DevHandoff?
    var booleanOperation: PathOperation?
    var maskMode: MaskMode?
    var layoutGuides: [LayoutGuide]?
    var typeSettings: TypeSettings?
    var fontName: String?
    var autoWidth: Bool?
    var fixedTextHeight: Bool?
    var horizontalConstraint: ResizeConstraint?
    var verticalConstraint: ResizeConstraint?
    var widthMode: Sizing?
    var heightMode: Sizing?
    var absolutePosition: Bool?
    var minWidth: Double?
    var maxWidth: Double?
    var minHeight: Double?
    var maxHeight: Double?
    var gridColumn: Int?
    var gridRow: Int?
    var columnSpan: Int?
    var rowSpan: Int?
    var componentSource: UUID?
    var componentValues: [UUID:ComponentPropertyValue]?
    var isComponentSlot: Bool?
    var componentSet: UUID?
    var component: ComponentDefinition?
    var instanceOf: UUID?
    var slot: UUID?
    var overrides: Set<OverrideField>?

    var font: NSFont {
        guard let weight = typeSettings?.weight else { return baseFont }
        let descriptor = baseFont.fontDescriptor.addingAttributes([.variation: [NSNumber(value: 0x77676874): weight]])
        return NSFont(descriptor: descriptor, size: fontSize) ?? baseFont
    }

    private var baseFont: NSFont {
        guard let fontName, let selected = NSFont(name:fontName,size:fontSize) else {
            if let fontName, let familyFont = NSFontManager.shared.font(withFamily:fontName,traits:bold ? .boldFontMask : [],weight:bold ? 9 : 5,size:fontSize) { return familyFont }
            return .systemFont(ofSize:fontSize,weight:bold ? .bold : .regular)
        }
        return bold ? NSFontManager.shared.convert(selected,toHaveTrait:.boldFontMask) : selected
    }

    var textResizing: TextResizing {
        get { autoWidth == true ? .autoWidth : fixedTextHeight == true ? .fixed : .autoHeight }
        set {
            autoWidth = newValue == .autoWidth
            fixedTextHeight = newValue == .fixed
        }
    }

    /// Measure in document points so zoom never changes where a paragraph wraps.
    private func textExtent(wrappingAt available: CGFloat) -> CGSize {
        var attributes = textAttributes()
        if let paragraph = (attributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
            paragraph.alignment = .left
            attributes[.paragraphStyle] = paragraph
        }
        let sample = NSMutableAttributedString(attributedString:attributedText)
        if text.isEmpty || text.hasSuffix("\n") { sample.append(NSAttributedString(string:" ",attributes:attributes)) }
        sample.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: sample.length)) { value, range, _ in
            guard let current = value as? NSParagraphStyle, current.alignment != .left,
                  let measured = current.mutableCopy() as? NSMutableParagraphStyle else { return }
            measured.alignment = .left
            sample.addAttribute(.paragraphStyle, value: measured, range: range)
        }
        return sample.boundingRect(with: CGSize(width: available, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]).size
    }

    var measuredTextSize: CGSize {
        let measured = textExtent(wrappingAt: textResizing == .autoWidth ? .greatestFiniteMagnitude : max(1, width))
        return CGSize(width: max(2, ceil(measured.width) + 2), height: max(resolvedLineHeight > 0 ? 1 : fontSize * 1.3, ceil(measured.height) + 2))
    }

    mutating func sizeToText() {
        guard kind == .text, autoWidth == true || fixedTextHeight == false else { return }
        fitEditedText()
    }

    mutating func fitEditedText() {
        guard kind == .text, textResizing != .fixed else { return }
        let size = measuredTextSize
        if textResizing == .autoWidth { width = size.width }
        height = size.height
    }

    /// Origin of the first line and enough room to draw the full paragraph, in parent coordinates.
    var textDrawingRect: CGRect {
        let automatic = textResizing == .autoWidth
        let measured = textExtent(wrappingAt: automatic ? .greatestFiniteMagnitude : max(1, width))
        let drawingWidth = automatic ? max(width, ceil(measured.width) + 2) : width
        let lineBlockHeight = measured.height
        let offset = typography.resolvedVerticalAlignment.offset(for: height - lineBlockHeight)
        // TextKit takes all negative leading from above the baseline. Distribute it
        // across both sides of the line box so tightly spaced text stays centered.
        let natural = NSLayoutManager().defaultLineHeight(for: font)
        let shift = resolvedLineHeight > 0 ? max(0, natural - resolvedLineHeight) / 2 : 0
        return CGRect(x: x, y: y + offset + shift, width: drawingWidth, height: ceil(lineBlockHeight) + 1)
    }

    var textInkBounds: CGRect {
        let rect = textDrawingRect
        guard resolvedLineHeight > 0 else { return rect }
        return GlyphLayout(attributedText, width: rect.width).bounds(at: rect.origin)
    }

    mutating func resizeTextBox(widthChanged: Bool, heightChanged: Bool) {
        guard kind == .text else { return }
        if heightChanged { textResizing = .fixed }
        else if widthChanged && textResizing != .fixed {
            textResizing = .autoHeight
            fitEditedText()
        }
    }

    var typeName: String {
        if componentSet != nil { return "Component set" }
        if component != nil { return "Main component" }
        if instanceOf != nil { return "Instance" }
        if isSection == true { return "Section" }
        return isGroup == true ? "Group" : kind.rawValue.capitalized
    }
    var icon: String {
        if componentSet != nil { return "square.grid.2x2" }
        if component != nil { return "diamond.fill" }
        if instanceOf != nil { return "diamond" }
        if isSection == true { return "square.dashed.inset.filled" }
        return isGroup == true ? "square.dashed" : kind.symbol
    }

    func penPoint(_ node: PenNode, tangent: Double = 0) -> CGPoint {
        CGPoint(x:x + (node.point.x + tangent*node.handle.width)*width,
                y:y + (node.point.y + tangent*node.handle.height)*height)
    }

    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    var hasClosedOutline: Bool {
        ![.line, .arrow, .pencil].contains(kind) && (kind != .pen || closedPath == true)
    }

    /// Subpaths in the layer's parent coordinate system, shared with hit testing and SVG export.
    var shapeContours: [[CGPoint]] {
        if kind == .line || kind == .arrow {
            let axis = points.count == 2 ? points : [CGPoint.zero, CGPoint(x: 1, y: 0)]
            let ends = axis.map { CGPoint(x: x+$0.x*width, y: y+$0.y*height) }
            guard kind == .arrow else { return [ends] }
            let a = ends[0], b = ends[1]
            let angle = atan2(b.y-a.y, b.x-a.x)
            let length = min(hypot(b.x-a.x, b.y-a.y)*0.45, max(9, strokeWidth*4))
            func wing(_ offset: Double) -> CGPoint {
                CGPoint(x: b.x-length*cos(angle+offset), y: b.y-length*sin(angle+offset))
            }
            return [ends, [wing(-0.47), b, wing(0.47)]]
        }
        let star = kind == .star
        let count = max(3, min(32, sides ?? (star ? 5 : 3))) * (star ? 2 : 1)
        let vertices = (0..<count).map { i -> CGPoint in
            let angle = Double(i)*2*Double.pi/Double(count) - .pi/2
            let radius = star && !i.isMultiple(of: 2) ? 0.44 : 1
            return CGPoint(x: cos(angle)*radius, y: sin(angle)*radius)
        }
        let xs = vertices.map(\.x), ys = vertices.map(\.y)
        let left = xs.min()!, top = ys.min()!
        let w = xs.max()!-left, h = ys.max()!-top
        return [vertices.map { CGPoint(x: x+($0.x-left)/w*width, y: y+($0.y-top)/h*height) }]
    }

    func path() -> NSBezierPath {
        if booleanOperation != nil {
            let path = NSBezierPath()
            for contour in contours ?? [] { contour.append(to:path,in:rect) }
            return path
        }
        switch kind {
        case .line, .arrow, .polygon, .star:
            let path = NSBezierPath()
            for contour in shapeContours {
                guard let first = contour.first else { continue }
                path.move(to: first)
                for p in contour.dropFirst() { path.line(to: p) }
                if hasClosedOutline { path.close() }
            }
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            return path
        case .ellipse: return NSBezierPath(ovalIn: rect)
        case .frame, .rectangle, .text, .image, .video:
            return resolvedCorners.path(in: rect)
        case .pen:
            let path = NSBezierPath()
            if let contours {
                for contour in contours { contour.append(to: path, in: rect) }
                return path
            }
            guard let nodes, let first = nodes.first else { return path }
            path.move(to:penPoint(first))
            var previous = first
            for node in nodes.dropFirst() {
                path.curve(to:penPoint(node),controlPoint1:penPoint(previous,tangent:1),controlPoint2:penPoint(node,tangent:-1))
                previous = node
            }
            if closedPath == true {
                path.curve(to:penPoint(first),controlPoint1:penPoint(previous,tangent:1),controlPoint2:penPoint(first,tangent:-1))
                path.close()
            }
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            return path
        case .pencil:
            let path = NSBezierPath()
            for (i, p) in points.enumerated() {
                let point = CGPoint(x: x + p.x * width, y: y + p.y * height)
                if i == 0 { path.move(to: point) } else { path.line(to: point) }
            }
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            return path
        }
    }
    // A group without its own fill can only be hit through a child or a painted stroke.
    var isUnpaintedGroupBody: Bool { isGroup == true && (frameFill == false || !hasVisibleFill) }

    func contains(_ point: CGPoint, tolerance: Double, includingLocked: Bool = false) -> Bool {
        guard visible, includingLocked || !locked else { return false }
        if isUnpaintedGroupBody {
            return strokes?.contains { $0.visible && strokeOutline($0).contains(point) } == true
        }
        if kind == .text { return rect.contains(point) }
        let path = path().cgPath
        if let regions = vectorFillPaths {
            if regions.contains(where: { $0.path.contains(point) }) { return true }
        } else if hasClosedOutline && (kind == .frame || hasVisibleFill) && path.contains(point) { return true }
        if let strokes, strokes.contains(where: { $0.visible && strokeOutline($0).contains(point) }) { return true }
        let hitWidth = hasClosedOutline && hasVisibleFill ? 0.5 : max(0.5, tolerance)
        let legacyWidth = strokes == nil ? strokeWidth : 0
        return path.copy(strokingWithWidth: max(legacyWidth, hitWidth),
                         lineCap: .round, lineJoin: .round, miterLimit: 2).contains(point)
    }
}

enum Sizing: String, Codable, CaseIterable { case fixed, hug, fill }
enum LayoutAlign: String, Codable, CaseIterable { case start, center, end }

struct GridTrack: Codable, Equatable {
    var mode: Sizing = .fill
    var size = 100.0
}

struct StackLayout: Codable, Equatable {
    enum Axis: String, Codable, CaseIterable { case horizontal, vertical, grid }
    var axis: Axis = .vertical
    var gap = 16.0
    var padding = 24.0
    var top: Double?
    var right: Double?
    var bottom: Double?
    var left: Double?
    var crossGap: Double?
    var columns: Int?
    var rows: Int?
    var columnTracks: [Int:GridTrack]?
    var rowTracks: [Int:GridTrack]?
    var wrap: Bool?
    var spaceBetween: Bool?
    var horizontalAlign: LayoutAlign?
    var verticalAlign: LayoutAlign?
}

struct Artboard: Codable, Identifiable, Equatable {
    static let defaultCanvasBackground = "29282C"
    static let lightCanvasBackground = "F7F7F9"
    var id = UUID()
    var name = "Artboard 1"
    var width = 800.0
    var height = 600.0
    var background = "FFFFFF"
    var startingFrame: UUID?
    var customCanvasBackground: Bool?
    var transparent: Bool?
    var layout: StackLayout?
    var layers: [Layer] = []
    var guides: [CanvasGuide]?
    var comments: [CanvasThread]?

    var rect: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }

    func canvasBackground(dark: Bool, theme: StudioTheme = .device) -> String {
        // Older documents identify the default canvas by its original color.
        guard customCanvasBackground != true,
              background.uppercased() == Self.defaultCanvasBackground else { return background }
        return theme.canvasBackground(dark: dark)
    }
}

struct Design: FileDocument, Codable, Equatable {
    static let readableContentTypes: [UTType] = [.creativeRoom, .creativeSlides, .creativeVector]
    var styles: [DesignStyle]?
    var variableCollections: [VariableCollection]?
    var variableModes: [UUID:UUID]?
    var variables: [DesignVariable]?
    var workspace: DesignWorkspace?
    var version = 3
    var boards = [Artboard(name: "Page 1", background: Artboard.defaultCanvasBackground)]

    init() {}

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self = try Self.decode(data)
    }

    static func decode(_ data: Data) throws -> Design {
        var design = try JSONDecoder().decode(Self.self, from: data)
        guard design.hasReadableStructure else { throw CocoaError(.fileReadCorruptFile) }
        if design.version == 1 {
            var page = Artboard(name: "Page 1", background: Artboard.defaultCanvasBackground)
            var left = 0.0
            for board in design.boards {
                var frame = Layer(kind: .frame, name: board.name, x: left, y: 0, width: board.width,
                                  height: board.height, fill: board.background)
                frame.stack = board.layout
                page.layers.append(frame)
                var children = board.layers
                for i in children.indices { children[i].parentID = frame.id }
                // Legacy IDs only had to be unique within one artboard.
                if !Set(page.layers.map(\.id)).isDisjoint(with: children.map(\.id)) {
                    for i in children.indices { children[i].id = UUID() }
                }
                page.layers += children
                left += board.width + 96
            }
            design.boards = [page]
        }
        for page in design.boards.indices {
            for index in design.boards[page].layers.indices {
                design.boards[page].layers[index].migrateImageFill()
                if design.version < 14 { design.boards[page].layers[index].migrateGlassTint() }
            }
        }
        design.refreshSlideNumbers()
        design.version = max(3, design.version)
        return design
    }

    var hasReadableStructure: Bool {
        (1...23).contains(version) && validVariableLibrary && !boards.isEmpty && Set(boards.map(\.id)).count == boards.count &&
        boards.allSatisfy { board in
            (1...8192).contains(board.width) && (1...8192).contains(board.height) && Artboard.validLayers(board.layers) && board.validComments && (board.guides ?? []).allSatisfy { $0.position.isFinite }
        }
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard hasReadableStructure else { throw CocoaError(.fileWriteUnknown) }
        var saved = self
        if boards.contains(where: { $0.layers.contains { $0.paint != nil || $0.effects?.isEmpty == false } }) {
            saved.version = max(saved.version, 4)
        }
        if boards.contains(where: { $0.layers.contains { $0.prototypeTarget != nil || $0.horizontalConstraint != nil || $0.verticalConstraint != nil || $0.isSection == true || [.polygon,.star,.line,.arrow].contains($0.kind) } }) {
            saved.version = 5
        }
        if boards.contains(where: { $0.layers.contains { $0.kind == .video } }) { saved.version = 6 }
        if boards.contains(where: { $0.comments?.isEmpty == false || $0.layers.contains { $0.noFill == true || $0.strokes != nil } }) { saved.version = 7 }
        if boards.contains(where: { board in board.layers.contains { layer in
            layer.paint?.kind == .image || layer.extraFills?.contains { $0.kind == .image } == true ||
            layer.strokes?.contains { $0.paint.kind == .image } == true
        } }) { saved.version = 8 }
        if boards.contains(where: { board in board.layers.contains { layer in
            let paints = [layer.paint].compactMap { $0 } + (layer.extraFills ?? []) + (layer.strokes ?? []).map(\.paint)
            return paints.contains { $0.isGradient && ($0.radialAspect != nil || !(0...1).contains($0.centerX) ||
                !(0...1).contains($0.centerY) || !(0.01...20).contains($0.length)) }
        } }) { saved.version = 9 }
        if boards.contains(where: { board in board.layers.contains { layer in
            layer.paint?.imagePlacement != nil || layer.extraFills?.contains { $0.imagePlacement != nil } == true ||
            layer.strokes?.contains { $0.paint.imagePlacement != nil } == true
        } }) { saved.version = 10 }
        if boards.contains(where: { $0.layers.contains { $0.contours != nil } }) { saved.version = 11 }
        if boards.contains(where: { $0.layers.contains { $0.effects?.contains { $0.kind == .shader } == true } }) { saved.version = 12 }
        if boards.contains(where: { $0.layers.contains { $0.effects?.contains { $0.shader?.parameters != nil } == true } }) { saved.version = 13 }
        if boards.contains(where: { $0.layers.contains { $0.effects?.contains { $0.kind == .glass } == true } }) { saved.version = 14 }
        if boards.contains(where: { $0.layers.contains { $0.effects?.contains { $0.kind == .glass && $0.optics?.usesExtendedRange == true } == true } }) { saved.version = 15 }
        if boards.contains(where: { board in board.layers.contains { layer in
            layer.strokes?.contains { $0.widthPoints?.isEmpty == false } == true ||
            layer.contours?.contains { $0.excludesFill != nil || $0.regionPaint != nil || $0.mirroring != nil || $0.radii != nil } == true
        } }) { saved.version = 16 }
        if workspace != nil || variables?.isEmpty == false { saved.version = 17 }
        if (variables ?? []).contains(where: { if case .fill = $0.value { return true }; return false }) ||
            boards.contains(where: { $0.startingFrame != nil || $0.layers.contains { $0.prototypeInteractions?.isEmpty == false } }) { saved.version = 18 }
        if (variables ?? []).contains(where: { $0.stringValue != nil || $0.fill?.adjustments != nil }) ||
            boards.contains(where: { $0.layers.contains { layer in
                layer.slideEffects != nil || layer.slideTransition != nil || layer.textVariable != nil ||
                layer.paint?.adjustments != nil || layer.extraFills?.contains { $0.adjustments != nil } == true ||
                layer.strokes?.contains { $0.paint.adjustments != nil } == true ||
                layer.contours?.contains { $0.regionPaint?.adjustments != nil } == true
            } }) { saved.version = 19 }
        if boards.contains(where: { $0.layers.contains { layer in
            layer.slideTransition?.kind == .smart || layer.slideEffects?.contains { $0.direction != nil } == true
        } }) { saved.version = 20 }
        if styles?.isEmpty == false || variableCollections?.isEmpty == false ||
            (variables ?? []).contains(where:{ $0.aliasID != nil || ["boolean","timing","easing"].contains($0.value.typeKey) }) ||
            boards.contains(where:{ $0.guides?.isEmpty == false || $0.layers.contains { layer in
                layer.booleanOperation != nil || layer.maskMode != nil || layer.textRuns != nil || layer.layoutGuides != nil ||
                layer.handoff != nil || layer.styleBindings != nil || layer.component?.exposed != nil || layer.componentSource != nil ||
                layer.componentValues != nil || layer.isComponentSlot != nil || layer.visibilityVariable != nil ||
                layer.prototypeInteractions?.contains { [.setVariable,.conditional,.setMode,.openLink,.scrollTo,.changeTo].contains($0.action) } == true
            } }) { saved.version = 21 }
        if boards.contains(where: { $0.layers.contains { $0.speakerNotes != nil || $0.isSlideNumber == true } }) { saved.version = 22 }
        // Older builds would silently drop voice attachments on the next save.
        if boards.contains(where: { $0.comments?.contains { $0.messages.contains { $0.voiceNote != nil } } == true }) {
            saved.version = 23
        }
        saved.version = max(version,saved.version)
        return try encoder.encode(saved)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try encoded())
    }
}

extension NSColor {
    convenience init(hex: String) {
        let value = UInt32(hex, radix: 16) ?? 0
        self.init(srgbRed: CGFloat((value >> 16) & 255) / 255,
                  green: CGFloat((value >> 8) & 255) / 255,
                  blue: CGFloat(value & 255) / 255, alpha: 1)
    }
    var hex: String {
        let c = usingColorSpace(.sRGB) ?? .black
        let channels = [c.redComponent, c.greenComponent, c.blueComponent]
        return channels.map { String(format: "%02X", Int((min(1, max(0, $0)) * 255).rounded())) }.joined()
    }
}

/// The container controls wrapping. Glyphs may extend above and below its line fragments.
struct GlyphLayout {
    let storage: NSTextStorage
    let layout = NSLayoutManager()
    let container: NSTextContainer
    let range: NSRange

    init(_ text: NSAttributedString, width: CGFloat) {
        storage = NSTextStorage(attributedString: text)
        container = NSTextContainer(size: CGSize(width: max(1, width), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        range = layout.glyphRange(for: container)
    }

    func bounds(at origin: CGPoint) -> CGRect {
        layout.boundingRect(forGlyphRange: range, in: container).offsetBy(dx: origin.x, dy: origin.y)
    }

    func draw(at origin: CGPoint) {
        layout.drawGlyphs(forGlyphRange: range, at: origin)
    }
}

// View-local TextKit objects. Never share them with background Metal preparation
// or export jobs. Reuse the same metrics for clipping and drawing during gestures.
final class CanvasTextCache {
    final class Entry {
        let layer: Layer
        let rect: CGRect
        let text: NSAttributedString
        let tight: GlyphLayout?
        let ink: CGRect

        init(_ layer: Layer) {
            self.layer = layer
            rect = layer.textDrawingRect
            text = layer.attributedText
            tight = layer.resolvedLineHeight > 0 ? GlyphLayout(text, width: rect.width) : nil
            ink = tight?.bounds(at: rect.origin) ?? rect
        }
    }
    private let entries = NSCache<NSUUID, Entry>()
    init() { entries.countLimit = 1024; entries.totalCostLimit = 2_000_000 }
    func clear() { entries.removeAllObjects() }
    func layout(_ layer: Layer) -> Entry {
        let key = layer.id as NSUUID
        if let entry = entries.object(forKey: key), entry.layer == layer { return entry }
        let entry = Entry(layer)
        entries.setObject(entry, forKey: key, cost: entry.text.length)
        return entry
    }
}

enum Tool: String, CaseIterable {
    case select, direct, scale, hand, frame, section, rectangle, ellipse, line, arrow, polygon, star, pen, text, pencil, comment
    var symbol: String {
        switch self {
        case .comment: "bubble.left"
        case .section: "square.dashed.inset.filled"
        case .scale: "arrow.up.left.and.arrow.down.right"
        case .select: "cursorarrow"
        case .direct: "cursorarrow.rays"
        case .hand: "hand.raised"
        default: ShapeKind(rawValue: rawValue)?.symbol ?? "square"
        }
    }
    var key: String {
        switch self {
        case .comment: "c"
        case .scale: "k"
        case .select: "v"
        case .direct: "a"
        case .hand: "h"
        case .frame: "f"
        case .section: "⇧s"
        case .line: "l"
        case .arrow: "⇧l"
        case .polygon, .star: ""
        case .pen: "p"
        case .rectangle: "r"
        case .ellipse: "o"
        case .text: "t"
        case .pencil: "⇧p"
        }
    }
}

enum BoardRenderer {
    static func cachedImage(data: Data) -> NSImage? {
        ImageRasterCache.image(data)
    }

    static func cachedImage(data: Data, in rect: CGRect, context: CGContext) -> NSImage? {
        ImageRasterCache.image(data, pixels: ImageRasterCache.pixels(in:rect,context:context))
    }

    static func draw(_ board: Artboard, forPDF: Bool = false, video: ((Layer) -> NSImage?)? = nil) {
        NSGraphicsContext.saveGraphicsState()
        board.rect.clip()
        if board.transparent != true {
            NSColor(hex: board.background).setFill()
            board.rect.fill()
        }
        drawLayers(board.layers, background: board.transparent == true ? nil : board.background, forPDF: forPDF, video:video)
        NSGraphicsContext.restoreGraphicsState()
    }

    static func drawLayers(_ layers: [Layer], excluding editingID: UUID? = nil, background: String? = nil, children existing: [UUID?:[Layer]]? = nil, effectsCache: CanvasEffectCache? = nil, textCache: CanvasTextCache? = nil, forPDF: Bool = false, video: ((Layer) -> NSImage?)? = nil) {
        let children = existing ?? Dictionary(grouping: resolvedBooleanLayers(layers), by: \.parentID)

        func fill(_ layer: Layer, in cg: CGContext) {
            cg.saveGState()
            if layer.kind == .frame && layer.hasRoundedCorners {
                cg.addPath(layer.path().cgPath)
                cg.clip()
            }
            if let legacyAlpha = layer.effects?.last(where: { $0.enabled && $0.kind == .glass })?.tintOpacity {
                cg.setAlpha(legacyAlpha)
                cg.beginTransparencyLayer(auxiliaryInfo: nil)
                layer.drawPaint(in: layer.rect, context: cg)
                cg.endTransparencyLayer()
            } else {
                layer.drawPaint(in: layer.rect, context: cg)
            }
            cg.restoreGState()
        }
        func drawList(_ list: [Layer], through count: Int, omittingGlass: Bool = false, backdrop: (Bool) -> Void) {
            guard count > 0, let cg = NSGraphicsContext.current?.cgContext else { return }
            let clip = cg.boundingBoxOfClipPath
            for index in 0..<count {
                let layer = list[index]
                guard layer.visible, layer.id != editingID else { continue }
                let layout = layer.kind == .text ? textCache?.layout(layer) : nil
                let bounds = EffectRenderer.visualBounds(layer, children: children, rotated: false, textInk: layout?.ink)
                let turn = layer.turn
                guard (layer.hasTransform ? bounds.applying(turn) : bounds).intersects(clip) else { continue }
                func behind(omittingGlass: Bool) {
                    guard let target = NSGraphicsContext.current?.cgContext else { return }
                    target.saveGState(); defer { target.restoreGState() }
                    if layer.hasTransform { target.concatenate(turn.inverted()) }
                    backdrop(omittingGlass)
                    drawList(list, through: index, omittingGlass: omittingGlass, backdrop: backdrop)
                }
                func drawFrameChildren(in gc: CGContext) {
                    gc.saveGState()
                    defer { gc.restoreGState() }
                    if layer.clipsContent != false {
                        if layer.hasRoundedCorners {
                            gc.addPath(layer.path().cgPath)
                            gc.clip()
                        } else {
                            gc.clip(to: layer.rect)
                        }
                    }
                    gc.translateBy(x: layer.x, y: layer.y)
                    let list = children[layer.id] ?? []
                    if let mode = layer.maskMode, let mask = list.first {
                        if mode == .vector {
                            var transform = mask.turn
                            gc.addPath(mask.path().cgPath.copy(using:&transform)!); gc.clip()
                            drawList(Array(list.dropFirst()),through:max(0,list.count-1),omittingGlass:omittingGlass,backdrop:{ _ in })
                        } else {
                            gc.beginTransparencyLayer(auxiliaryInfo:nil)
                            drawList(Array(list.dropFirst()),through:max(0,list.count-1),omittingGlass:omittingGlass,backdrop:{ _ in })
                            gc.setBlendMode(.destinationIn)
                            gc.beginTransparencyLayer(auxiliaryInfo:nil)
                            drawList([mask],through:1,omittingGlass:true,backdrop:{ _ in })
                            gc.endTransparencyLayer(); gc.endTransparencyLayer()
                        }
                        return
                    }
                    drawList(list, through: list.count, omittingGlass: omittingGlass) { omit in
                        guard let target = NSGraphicsContext.current?.cgContext else { return }
                        target.saveGState()
                        target.translateBy(x: -layer.x, y: -layer.y)
                        behind(omittingGlass: omit)
                        if layer.frameFill != false { fill(layer, in: target) }
                        target.restoreGState()
                    }
                }
                func content() {
                    guard let gc = NSGraphicsContext.current?.cgContext else { return }
                    gc.saveGState()
                    defer {
                        gc.restoreGState()
                        if let strokes = layer.strokes { layer.drawStrokes(strokes, in: gc) }
                    }
                    if layer.booleanOperation != nil {
                        layer.path().addClip(); fill(layer,in:gc)
                    } else if layer.kind == .frame {
                        if layer.frameFill != false { fill(layer, in: gc) }
                        drawFrameChildren(in: gc)
                    } else if layer.kind == .video || (layer.kind == .image && layer.paint == nil && layer.noFill != true), let image = (layer.kind == .video ? video?(layer) : nil) ?? layer.imageData.flatMap({ cachedImage(data:$0,in:layer.rect,context:gc) }) {
                        if layer.hasRoundedCorners { layer.path().addClip() }
                        image.draw(in: layer.rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                    } else if layer.kind == .text {
                        drawText(layer, in: gc, forPDF: forPDF, layout: layout)
                    } else if (layer.kind == .rectangle || layer.kind == .image), !layer.hasRoundedCorners,
                              layer.strokeWidth == 0, layer.contours == nil {
                        // All paints already fill or clip to the target rectangle.
                        fill(layer, in: gc)
                    } else {
                        let path = layer.path()
                        if let regions = layer.vectorFillPaths {
                            for (paint, region) in regions {
                                gc.saveGState()
                                region.addClip()
                                if let paint {
                                    var painted = layer
                                    painted.setFills([paint])
                                    fill(painted, in: gc)
                                }
                                else { fill(layer, in: gc) }
                                gc.restoreGState()
                            }
                        } else if layer.hasClosedOutline {
                            gc.saveGState()
                            path.addClip()
                            fill(layer, in: gc)
                            gc.restoreGState()
                        }
                        if layer.strokes == nil && layer.strokeWidth > 0 && !(layer.kind == .pencil && layer.noFill == true) {
                            if layer.kind == .pencil, layer.paint != nil {
                                gc.addPath(path.cgPath)
                                gc.setLineWidth(layer.strokeWidth)
                                gc.setLineCap(.round)
                                gc.setLineJoin(.round)
                                gc.replacePathWithStrokedPath()
                                gc.clip()
                                layer.drawPaint(in: layer.rect.insetBy(dx: -layer.strokeWidth/2,dy: -layer.strokeWidth/2), context: gc)
                            } else {
                                NSColor(hex: layer.kind == .pencil ? layer.fill : layer.stroke).setStroke()
                                path.lineWidth = layer.strokeWidth
                                path.stroke()
                            }
                        }
                    }
                }
                cg.saveGState()
                if layer.hasTransform { cg.concatenate(turn) }
                let effects = (layer.effects ?? []).filter { $0.enabled && !(omittingGlass && $0.kind == .glass) }
                cg.setAlpha(effects.contains(where: { $0.kind.usesBackdrop }) ? 1 : layer.opacity)
                if effects.isEmpty {
                    if layer.opacity < 1 { cg.beginTransparencyLayer(auxiliaryInfo: nil) }
                    content()
                    if layer.opacity < 1 { cg.endTransparencyLayer() }
                } else if layer.kind == .frame, layer.opacity == 1, effects.count == 1, effects[0].kind.usesBackdrop {
                    // Only the frame surface samples the backdrop. Draw its foreground at the final transform.
                    EffectRenderer.render(effects, rect: bounds, shape: layer, in: cg, cache: omittingGlass ? nil : effectsCache,
                                          backdrop: { behind(omittingGlass: true) }) {
                        if layer.frameFill != false, let surface = NSGraphicsContext.current?.cgContext {
                            fill(layer, in: surface)
                        }
                    }
                    drawFrameChildren(in: cg)
                    if let strokes = layer.strokes { layer.drawStrokes(strokes, in: cg) }
                } else {
                    EffectRenderer.render(effects, rect: bounds, shape: layer, in: cg, cache:omittingGlass ? nil : effectsCache, backdrop: { behind(omittingGlass: true) }, content: content)
                }
                cg.restoreGState()
            }
        }
        let roots = children[nil] ?? []
        drawList(roots, through: roots.count) { _ in
            if let background, let cg = NSGraphicsContext.current?.cgContext {
                cg.setFillColor(NSColor(hex: background).cgColor)
                cg.fill(cg.boundingBoxOfClipPath)
            }
        }
    }

    private static func drawText(_ layer: Layer, in context: CGContext, forPDF: Bool, layout: CanvasTextCache.Entry?) {
        guard layer.hasVisibleFill else { return }
        let rect = layout?.rect ?? layer.textDrawingRect
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let tightLayout = layout?.tight ?? (layer.resolvedLineHeight > 0 ? GlyphLayout(layer.attributedText, width: rect.width) : nil)
        let inkBounds = layout?.ink ?? tightLayout?.bounds(at: rect.origin) ?? rect
        if tightLayout == nil { context.clip(to: rect) }
        func drawGlyphs() {
            if let tightLayout { tightLayout.draw(at: rect.origin) }
            else { (layout?.text ?? layer.attributedText).draw(with: rect, options: options) }
        }
        guard layer.paint != nil, layer.textRuns == nil else {
            drawGlyphs()
            return
        }

        if forPDF {
            let fills = layer.fillStack.filter { $0.hidden != true }
            if fills.count == 1, let paint = fills.first, paint.kind == .solid, let ink = paint.stops.first {
                var attributes = layer.textAttributes()
                attributes[.foregroundColor] = ink.color.withAlphaComponent(ink.alpha * (paint.opacity ?? 1))
                if tightLayout != nil {
                    GlyphLayout(NSAttributedString(string: layer.text, attributes: attributes), width: rect.width).draw(at: rect.origin)
                } else {
                    (layer.text as NSString).draw(with: rect, options: options, attributes: attributes)
                }
                return
            }
        }

        func drawPaintedText(in cg: CGContext) {
            cg.saveGState()
            defer { cg.restoreGState() }
            cg.clip(to: inkBounds)
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            drawGlyphs()
            cg.setBlendMode(.sourceIn)
            layer.drawPaint(in: layer.rect.union(inkBounds), context: cg)
            cg.endTransparencyLayer()
        }
        guard forPDF else { drawPaintedText(in: context); return }

        // PDF cannot encode source-in. Composite just the painted glyphs on a
        // transparent bitmap, retaining TextKit's layout and fallback fonts.
        let bounds = inkBounds.intersection(context.boundingBoxOfClipPath).integral
        guard !bounds.isEmpty else { return }
        let scale = min(3, 4096 / max(bounds.width, bounds.height))
        if let image = try? bitmap(in: bounds, scale: scale, drawContent: drawPaintedText) {
            context.translateBy(x: bounds.minX, y: bounds.minY + CGFloat(image.height) / scale)
            context.scaleBy(x: 1 / scale, y: -1 / scale)
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        } else {
            context.addPath(layer.textOutline())
            context.clip()
            layer.drawPaint(in: layer.rect.union(rect), context: context)
        }
    }

    static func png(_ board: Artboard, scale: CGFloat = 1, bounds: CGRect? = nil) throws -> Data {
        try png(in: bounds ?? board.rect, scale: scale) { draw(board) }
    }

    static func selectionPreview(_ board: Artboard, in bounds: CGRect) throws -> Data {
        let scale = min(2, 1200 / max(bounds.width, bounds.height))
        return try png(in: bounds, scale: scale) {
            NSColor(hex: board.background).setFill()
            bounds.fill()
            drawLayers(board.layers, background: board.background)
        }
    }

    private static func png(in bounds: CGRect, scale: CGFloat, drawContent: () -> Void) throws -> Data {
        let image = try bitmap(in: bounds, scale: scale) { _ in drawContent() }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }

    private static func bitmap(in bounds: CGRect, scale: CGFloat, drawContent: (CGContext) -> Void) throws -> CGImage {
        let width = ceil(bounds.width * scale), height = ceil(bounds.height * scale)
        guard (1...8192).contains(width), (1...8192).contains(height) else { throw CocoaError(.fileWriteOutOfSpace) }
        let w = Int(width), h = Int(height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.fileWriteUnknown)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        context.clip(to: bounds)
        drawContent(context)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        return image
    }
}
