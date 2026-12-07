import SwiftUI
import CoreText

struct StudioBanner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("creativeRoomAnimateBanners") private var animateBanners = true
    @AppStorage(StudioTheme.preference) private var theme = StudioTheme.device
    @State private var exposure = 0
    @State private var replay: UUID?
    enum Artwork {
        case studio, favorites(Int), templates(Int), designChat, settings, slides, vector
        var cornerRadius: CGFloat {
            if case .designChat = self { return 10 }
            return 14
        }

        var title: String {
            switch self {
            case .slides: "Slides"
            case .vector: "Vector"
            case .settings: "Settings"
            case .studio: "CreativeRoom"
            case .designChat: "Design chat"
            case .favorites: "Favorites"
            case .templates: "Templates"
            }
        }
    }
    var artwork: Artwork = .studio
    private static let last = 16

    var body: some View {
        let showStill = (reduceMotion || !animateBanners) && replay == nil
        Button {
            exposure = 0
            replay = UUID()
        } label: {
            Group {
                let frame = showStill ? Self.last : exposure
                switch artwork {
                case .slides:
                    WorkspaceBannerArtwork(slides: true, exposure: frame)
                case .vector:
                    WorkspaceBannerArtwork(slides: false, exposure: frame)
                case .favorites(let count):
                    FavoriteBannerArtwork(exposure: frame, count: count)
                case .templates(let count):
                    TemplateBannerArtwork(exposure: frame, count: count)
                case .designChat:
                    DesignChatBannerArtwork(exposure: frame)
                case .settings:
                    SettingsBannerArtwork(exposure: frame)
                case .studio:
                    StudioBannerArtwork(exposure: frame)
                }
            }.modifier(OptiFlowzBannerColors(enabled: theme == .optiFlowz))
                .clipShape(RoundedRectangle(cornerRadius: artwork.cornerRadius))
                .contentShape(Rectangle())
        }
        .buttonStyle(BannerButtonStyle())
        .accessibilityLabel("Replay " + artwork.title + " banner animation")
        .help("Replay animation")
        .onChange(of: animateBanners) { replay = nil }
        .onChange(of: reduceMotion) { replay = nil }
        .task(id: Playback(replay: replay, showStill: showStill)) {
            guard !showStill else { exposure = Self.last; return }
            // Discrete exposures like replacement animation; no running clock once settled.
            exposure = 0
            for step in 1...Self.last {
                do { try await Task.sleep(for: .milliseconds(step == 1 ? 150 : 92)) }
                catch { return }
                exposure = step
            }
        }
    }

    private struct BannerButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
        }
    }

    private struct Playback: Equatable {
        let replay: UUID?
        let showStill: Bool
    }
}

private struct OptiFlowzBannerColors: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            // Use the animated artwork as an ink mask over the black banner surface.
            content.compositingGroup().grayscale(1).colorInvert().contrast(1.35)
                .luminanceToAlpha()
                .overlay {
                    LinearGradient(colors: [.white, Color(nsColor: NSColor(hex: "A6CFFF")), Color(nsColor: NSColor(hex: "599DFF"))],
                                   startPoint: .leading, endPoint: .trailing)
                        .blendMode(.sourceAtop)
                }.compositingGroup()
                .background(Color.black)
        } else {
            content
        }
    }
}

private struct WorkspaceBannerArtwork: View {
    let slides: Bool
    let exposure: Int
    private func ink(_ hex: String) -> Color { Color(nsColor: NSColor(hex: hex)) }
    var body: some View {
        GeometryReader { geo in
            let progress = CGFloat(exposure) / 16
            let dark = ink(slides ? "57233B" : "20385F")
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    StudioWordmark(exposure: exposure, bannerWidth: geo.size.width, style: slides ? .slides : .vector)
                        .accessibilityLabel(slides ? "Slides" : "Vector")
                    Text(slides ? "Your presentation library." : "Your vector artwork.")
                        .font(.system(size: geo.size.width < 700 ? 12 : 15, weight: .medium))
                }.foregroundStyle(dark).padding(.leading, geo.size.width < 700 ? 18 : 32)
                Spacer(minLength: 6)
                Canvas { context, size in
                    let scale = min(size.width / 410, size.height / 142)
                    context.translateBy(x: size.width / 2, y: size.height / 2)
                    context.scaleBy(x: scale, y: scale)
                    let palette = slides ? ["FFE5A5", "FC927C", "B69CE5", "78C8AE"] : ["D5EEFF", "A1CEFF", "6EA4F6", "4575D2"]
                    func plate(_ rect: CGRect, _ color: String, radius: CGFloat = 3) {
                        let shape = Path(roundedRect: rect, cornerRadius: radius)
                        context.fill(shape.offsetBy(dx: 2, dy: 3), with: .color(dark.opacity(0.22)))
                        context.fill(shape, with: .color(ink(color)))
                        context.stroke(shape, with: .color(dark), lineWidth: 1.5)
                    }
                    func rule(_ start: CGPoint, _ end: CGPoint, _ width: CGFloat = 1) {
                        var line = Path(); line.move(to: start); line.addLine(to: end)
                        context.stroke(line, with: .color(dark), lineWidth: width)
                    }
                    if slides {
                        // A tabletop slide projector, its light cone and pull-down screen.
                        let beam = Path { p in
                            p.move(to: CGPoint(x: -88, y: 13)); p.addLine(to: CGPoint(x: 12, y: -48))
                            p.addLine(to: CGPoint(x: 12, y: 35)); p.closeSubpath()
                        }
                        context.fill(beam, with: .color(.white.opacity(0.22 + progress * 0.48)))
                        rule(CGPoint(x: 80, y: 31), CGPoint(x: 80, y: 52), 3)
                        for x in [53, 107] { rule(CGPoint(x: 80, y: 44), CGPoint(x: x, y: 62), 3) }
                        plate(CGRect(x: 5, y: -55, width: 150, height: 93), "FFF1D5")
                        plate(CGRect(x: 0, y: -59, width: 160, height: 7), "B69CE5")
                        for i in 0..<3 {
                            let h = CGFloat(13 + i * 11) * (0.3 + 0.7 * progress)
                            plate(CGRect(x: 90 + CGFloat(i * 17), y: 23 - h, width: 12, height: h), palette[i])
                        }
                        context.fill(Path(ellipseIn: CGRect(x: 22, y: -34, width: 44, height: 44)), with: .color(ink("FC927C")))
                        for i in 0..<2 { rule(CGPoint(x: 23, y: 17 + i * 6), CGPoint(x: 70 - i * 9, y: 17 + i * 6), 2) }
                        plate(CGRect(x: -171, y: 9, width: 72, height: 35), "FFB979")
                        plate(CGRect(x: -106, y: 10, width: 17, height: 15), "8C72B3")
                        for x in [-158, -115] { rule(CGPoint(x: x, y: 44), CGPoint(x: x - 3, y: 52), 4) }
                        for i in 0..<5 { rule(CGPoint(x: -160 + i * 5, y: 27), CGPoint(x: -160 + i * 5, y: 36), 2) }
                        for x: CGFloat in [-155, -122] {
                            let cy: CGFloat = -5
                            let reel = Path(ellipseIn: CGRect(x: x - 18, y: cy - 18, width: 36, height: 36))
                            context.fill(reel, with: .color(ink("BDACE2"))); context.stroke(reel, with: .color(dark), lineWidth: 2)
                            for i in 0..<5 {
                                let angle = CGFloat(i) * 2 * .pi / 5 + progress * 1.6
                                context.fill(Path(ellipseIn: CGRect(x: x + cos(angle)*10 - 3, y: cy + sin(angle)*10 - 3, width: 6, height: 6)), with: .color(dark))
                            }
                        }
                    } else {
                        plate(CGRect(x: -134, y: -54, width: 221, height: 105), "EAF3FF", radius: 5)
                        for i in 0..<14 { rule(CGPoint(x: -124 + i * 15, y: -53), CGPoint(x: -124 + i * 15, y: -49 + (i % 3 == 0 ? 4 : 0))) }
                        for i in 0..<6 { rule(CGPoint(x: -133, y: -36 + i * 14), CGPoint(x: -128, y: -36 + i * 14)) }
                        let a = CGPoint(x: -96, y: 30), b = CGPoint(x: 51, y: -28)
                        let c = CGPoint(x: -76, y: -35 * progress), d = CGPoint(x: 5, y: 37 * progress)
                        var leaf = Path(); leaf.move(to: a); leaf.addCurve(to: b, control1: c, control2: CGPoint(x: 12, y: -44))
                        leaf.addQuadCurve(to: a, control: d); leaf.closeSubpath()
                        context.fill(leaf, with: .color(ink("72AEF1"))); context.stroke(leaf, with: .color(dark), lineWidth: 2)
                        rule(a, b); rule(a, c); rule(b, d)
                        for pt in [a,b,c,d] { plate(CGRect(x: pt.x-3, y: pt.y-3, width: 6, height: 6), "FFF2B3", radius: 1) }
                        for i in 0..<4 { plate(CGRect(x: 107 + CGFloat(i*8), y: -44 + CGFloat(i*5), width: 34, height: 20), palette[i]) }
                        var pen = context
                        pen.translateBy(x: 93 - progress*18, y: 7); pen.rotate(by: .degrees(-34))
                        let grip = Path(roundedRect: CGRect(x: -7,y: -6,width: 78,height: 13), cornerRadius: 5)
                        pen.fill(grip, with: .color(ink("B69CE5"))); pen.stroke(grip, with: .color(dark), lineWidth: 2)
                        let nib = Path { p in
                            p.move(to: CGPoint(x: -31, y: 0)); p.addLine(to: CGPoint(x: -14, y: -8))
                            p.addLine(to: CGPoint(x: -5, y: -5)); p.addLine(to: CGPoint(x: -5,y: 6))
                            p.addLine(to: CGPoint(x: -15,y: 8)); p.closeSubpath()
                        }
                        pen.fill(nib, with: .color(ink("FFD588"))); pen.stroke(nib, with: .color(dark), lineWidth: 1.5)
                    }
                }.frame(width: min(geo.size.width * 0.48, 560)).accessibilityHidden(true)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                Canvas { context, size in
                    let start = max(230, size.width * 0.38)
                    var lines = Path()
                    if slides {
                        for row in 0..<9 {
                            lines.move(to: CGPoint(x: start, y: size.height * 1.3))
                            lines.addLine(to: CGPoint(x: start + CGFloat(row + 1) * size.width * 0.11, y: -12))
                        }
                    } else {
                        for x in stride(from: start, through: size.width, by: 22) {
                            lines.move(to: CGPoint(x: x, y: 0))
                            lines.addLine(to: CGPoint(x: x, y: size.height))
                        }
                        for y in stride(from: 10.0, through: size.height, by: 22) {
                            lines.move(to: CGPoint(x: start, y: y))
                            lines.addLine(to: CGPoint(x: size.width, y: y))
                        }
                    }
                    context.stroke(lines, with: .color(dark.opacity(slides ? 0.15 : 0.12)), lineWidth: 0.8)
                }.accessibilityHidden(true)
            }
            .background(LinearGradient(colors: slides ? [ink("FFEAD0"), ink("FFBC9E")] : [ink("E2F3FF"), ink("96BCFA")],
                                       startPoint: .leading, endPoint: .trailing))
        }.frame(height: 142)
    }
}

struct StudioBannerArtwork: View {
    let exposure: Int
    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 700
            ZStack(alignment: .leading) {
                LinearGradient(colors: [Color(nsColor:NSColor(hex:"F1EBFF")), Color(nsColor:NSColor(hex:"D9CBFF")), Color(nsColor:NSColor(hex:"C9B7F7"))],
                               startPoint:.leading,endPoint:.trailing)
                HStack(spacing:0) {
                    Spacer(minLength:0)
                    StudioScene(exposure: exposure)
                        .frame(width:min(geo.size.width * (compact ? 0.47 : 0.55), 590))
                        .accessibilityHidden(true)
                }
                VStack(alignment:.leading,spacing:5) {
                    StudioWordmark(exposure: exposure, bannerWidth: geo.size.width)
                        .accessibilityLabel("CreativeRoom")
                    Text("Your local design studio.").font(.system(size:compact ? 12 : 15,weight:.medium))
                }.foregroundStyle(Color(nsColor:NSColor(hex:"34234D")))
                 .padding(.leading,compact ? 18 : 32).frame(width:geo.size.width*0.53,alignment:.leading)
            }
        }.frame(height:142).accessibilityElement(children:.combine)
    }
}

// Draw the lettering like the paper shapes in StudioScene. Keeping the outlines in
// type coordinates lets the face, edges and cast shadow scale together.
private struct StudioWordmark: View {
    enum Style { case studio, favorites, templates, designChat, settings, slides, vector }
    let exposure: Int
    let bannerWidth: CGFloat
    var style: Style = .studio
    private struct Lettering {
        let faces: [(path: CGPath, color: CGColor)]
        let silhouette: CGPath
        let bounds: CGRect

        init(_ style: Style) {
            let base = NSFont.systemFont(ofSize: 100, weight: .black)
            let rounded = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 100) } ?? base
            let slab = NSFont(name: "Georgia-BoldItalic", size: 100) ?? base
            let condensed = NSFont(name: "AvenirNextCondensed-Heavy", size: 100) ?? base
            let geometric = NSFont(name: "Futura-Bold", size: 100) ?? base
            let violet = "A28AFF", coral = "FF9178", yellow = "FFBD48", mint = "66DDCC"

            func glyph(_ letter: Character, _ font: NSFont) -> CGPath {
                let text = NSAttributedString(string: String(letter), attributes: [.font: font])
                let line = CTLineCreateWithAttributedString(text)
                let run = (CTLineGetGlyphRuns(line) as! [CTRun])[0]
                var id = CGGlyph()
                CTRunGetGlyphs(run, CFRange(location: 0, length: 1), &id)
                return CTFontCreatePathForGlyph(font as CTFont, id, nil)!
            }

            func polygon(_ vertices: [CGPoint]) -> CGMutablePath {
                let path = CGMutablePath()
                path.addLines(between: vertices)
                path.closeSubpath()
                return path
            }
            func octagon(_ rect: CGRect, cut: CGFloat) -> [CGPoint] {
                let x = rect.minX, y = rect.minY, w = rect.width, h = rect.height
                return [CGPoint(x: x + cut, y: y), CGPoint(x: x + w - cut, y: y),
                        CGPoint(x: x + w, y: y + cut), CGPoint(x: x + w, y: y + h - cut),
                        CGPoint(x: x + w - cut, y: y + h), CGPoint(x: x + cut, y: y + h),
                        CGPoint(x: x, y: y + h - cut), CGPoint(x: x, y: y + cut)]
            }

            let cutO = polygon(octagon(CGRect(x: 0, y: 0, width: 53, height: 54), cut: 13))
            cutO.addPath(polygon(octagon(CGRect(x: 16, y: 13, width: 21, height: 28), cut: 5).reversed()))
            let diamondI = polygon([CGPoint(x: 10, y: 53), CGPoint(x: 21, y: 64),
                                    CGPoint(x: 10, y: 75), CGPoint(x: -1, y: 64)])
            diamondI.addRect(CGRect(x: 2, y: 0, width: 16, height: 48))

            // Fit the visible ink to a common x-height so the different type styles read as one word.
            let letters: [(outline: CGPath, height: CGFloat, lift: CGFloat, ink: String)]
            switch style {
            case .slides:
                letters = [(glyph("S", slab), 73, 0, coral), (glyph("l", condensed), 73, 0, yellow),
                           (diamondI, 75, 0, mint), (glyph("d", rounded), 73, 0, violet),
                           (glyph("e", geometric), 54, 1, yellow), (glyph("s", slab), 53, 0, coral)]
            case .vector:
                letters = [(glyph("V", geometric), 73, 0, "71BDFF"), (glyph("e", slab), 55, 1, yellow),
                           (glyph("c", rounded), 54, 0, "8498FF"), (glyph("t", condensed), 65, 0, "A7DFFF"),
                           (cutO, 53, 0, "71BDFF"), (glyph("r", slab), 55, 0, yellow)]
            case .settings:
                letters = [
                    (glyph("S", rounded), 73, 0, coral), (glyph("e", slab), 54, 1, yellow),
                    (glyph("t", condensed), 67, 0, violet), (glyph("t", rounded), 65, 0, mint),
                    (diamondI, 75, 0, yellow), (glyph("n", rounded), 53, 0, coral),
                    (glyph("g", geometric), 67, -13, violet), (glyph("s", slab), 53, 0, mint)
                ]
            case .studio:
                letters = [
                    (glyph("C", rounded), 73, 0, violet),
                    (glyph("r", slab), 55, 0, violet),
                    (glyph("e", rounded), 53, 2, yellow),
                    (glyph("a", geometric), 55, 0, coral),
                    (glyph("t", condensed), 66, 0, violet),
                    (diamondI, 75, 0, mint),
                    (glyph("v", geometric), 55, 0, violet),
                    (glyph("e", slab), 55, 1, violet),
                    (glyph("R", condensed), 74, 0, coral),
                    (glyph("o", rounded), 55, 0, coral),
                    (cutO, 53, 1, mint),
                    (glyph("m", rounded), 53, 0, coral)
                ]
            case .designChat:
                letters = [
                    (glyph("D", rounded), 72, 0, violet), (glyph("e", slab), 53, 1, yellow),
                    (glyph("s", rounded), 53, 0, coral), (diamondI, 75, 0, mint),
                    (glyph("g", geometric), 67, -13, violet), (glyph("n", rounded), 53, 0, coral),
                    (glyph("c", slab), 52, 1, mint), (glyph("h", condensed), 72, 0, violet),
                    (glyph("a", geometric), 54, 0, yellow), (glyph("t", rounded), 67, 0, coral)
                ]
            case .templates:
                // A notched printer's rule doubles as the tall lowercase l.
                let ruler = CGMutablePath()
                ruler.addRect(CGRect(x: 0, y: 0, width: 17, height: 72))
                for y in [16, 31, 46, 61] {
                    ruler.addRect(CGRect(x: y == 31 ? 5 : 9, y: y, width: y == 31 ? 9 : 5, height: 2),
                                  transform: .identity)
                }
                let ruleOutline = ruler.normalized(using: .evenOdd)
                letters = [
                    (glyph("T", condensed), 74, 0, "91C6AF"), (glyph("e", slab), 53, 1, "F3B388"),
                    (glyph("m", rounded), 53, 0, "B6ADDE"), (glyph("p", geometric), 65, -13, "78CDB5"),
                    (ruleOutline, 72, 0, "F5CE76"), (glyph("a", rounded), 54, 0, "91C6AF"),
                    (glyph("t", condensed), 65, 0, "B6ADDE"), (glyph("e", slab), 53, 1, "F3B388"),
                    (glyph("s", rounded), 54, 0, "78CDB5")
                ]
            case .favorites:
                let heartI = CGMutablePath()
                heartI.addRect(CGRect(x: 2, y: 0, width: 16, height: 48))
                heartI.move(to: CGPoint(x: 10, y: 53))
                heartI.addQuadCurve(to: CGPoint(x: -3, y: 70), control: CGPoint(x: -3, y: 64))
                heartI.addQuadCurve(to: CGPoint(x: 10, y: 73), control: CGPoint(x: -1, y: 83))
                heartI.addQuadCurve(to: CGPoint(x: 23, y: 70), control: CGPoint(x: 21, y: 83))
                heartI.addQuadCurve(to: CGPoint(x: 10, y: 53), control: CGPoint(x: 23, y: 64))
                heartI.closeSubpath()
                letters = [
                    (glyph("F", slab), 74, 0, "FF9CA7"), (glyph("a", rounded), 53, 1, "FFC881"),
                    (glyph("v", slab), 54, 0, "EB91B4"), (glyph("o", rounded), 53, 1, "C6A6DF"),
                    (glyph("r", slab), 55, 0, "FF9CA7"), (heartI, 75, 0, "F986A4"),
                    (glyph("t", condensed), 65, 0, "FFC881"), (glyph("e", slab), 55, 1, "C6A6DF"),
                    (glyph("s", rounded), 53, 0, "FF9CA7")
                ]
            }

            let combined = CGMutablePath()
            var placed: [(CGPath, CGColor)] = []
            var x: CGFloat = 0
            for (index, letter) in letters.enumerated() {
                if style == .designChat && index == 6 { x += 24 }
                let box = letter.outline.boundingBoxOfPath
                let scale = letter.height / box.height
                var transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                    tx: x - box.minX * scale, ty: letter.lift - box.minY * scale)
                let path = letter.outline.copy(using: &transform)!
                combined.addPath(path)
                placed.append((path, NSColor(hex: letter.ink).cgColor))
                x += box.width * scale + 3
            }
            silhouette = combined
            faces = placed
            bounds = combined.boundingBoxOfPath
        }
    }

    private static let slides = Lettering(.slides)
    private static let vector = Lettering(.vector)
    private static let settings = Lettering(.settings)
    private static let chat = Lettering(.designChat)
    private static let studio = Lettering(.studio)
    private static let favorites = Lettering(.favorites)
    private static let templates = Lettering(.templates)

    private var lettering: Lettering {
        switch style {
        case .slides: Self.slides
        case .vector: Self.vector
        case .settings: Self.settings
        case .designChat: Self.chat
        case .studio: Self.studio
        case .favorites: Self.favorites
        case .templates: Self.templates
        }
    }

    private var inks: (edge: String, shadow: String) {
        switch style {
        case .settings: ("493450", "DDBCA8")
        case .studio, .designChat: ("493272", "BDACDF")
        case .vector: ("233E78", "94B6DE")
        case .templates: ("24534E", "9ECDB2")
        case .slides, .favorites: ("643348", "E6ACA9")
        }
    }
    // Allow the scattered glyphs and their extruded shadows to extend past the resting title.
    private static let bleed: CGFloat = 32

    var body: some View {
        let type = lettering
        let bounds = type.bounds
        let reference = Self.studio.bounds
        let compact = bannerWidth < 700
        let titleHeight: CGFloat = compact ? 35 : 55
        let availableWidth = bannerWidth * 0.53 - (compact ? 18 : 32)
        // Size all three alphabets against the same cap height and width budget.
        // Descenders draw into the canvas bleed while captions share the same baseline.
        let scale = style == .designChat ? min(bannerWidth * 0.53 / (bounds.width + 17), 0.4) : min(availableWidth / (reference.width + 17), titleHeight / (reference.height + 18))
        Canvas { context, _ in
            context.withCGContext { cg in
                cg.translateBy(x: Self.bleed, y: Self.bleed)
                cg.translateBy(x: (2 - bounds.minX) * scale, y: (2 + reference.maxY) * scale)
                cg.scaleBy(x: scale, y: -scale)
                cg.setLineJoin(.round)
                var faces = type.faces
                var silhouette = type.silhouette
                if exposure < 8 {
                    // Hand-placed starting poses, followed by a small overshoot on landing.
                    let settle: [CGFloat] = [1, 0.88, 0.56, 0.22, -0.11, 0.035, 0]
                    let poses: [(CGFloat, CGFloat, CGFloat)] = [
                        (-10,20,13), (-9,-15,-18), (3,27,14), (-6,12,-12),
                        (6,-20,13), (-2,26,-18), (4,-12,16), (4,18,-15),
                        (10,26,11), (-4,-18,-14), (10,15,19), (10,-9,-10)
                    ]
                    let combined = CGMutablePath()
                    for i in faces.indices {
                        let (x,y,angle) = poses[i]
                        let delay = 3 * i / faces.count
                        let t = settle[min(6, max(0, exposure - delay))]
                        let lift = style == .templates ? abs(y) + 7 : y
                        let path = faces[i].path, box = path.boundingBoxOfPath
                        var move = CGAffineTransform(translationX:box.midX+x*t,y:box.midY+lift*t)
                            .rotated(by:angle*t * .pi/180).translatedBy(x:-box.midX,y:-box.midY)
                        if let placed = path.copy(using:&move) { faces[i].path = placed }
                        combined.addPath(faces[i].path)
                    }
                    silhouette = combined
                }
                func plate(_ dx: CGFloat, _ dy: CGFloat, _ hex: String) {
                    cg.saveGState()
                    cg.translateBy(x: dx, y: -dy)
                    cg.setFillColor(NSColor(hex: hex).cgColor)
                    cg.addPath(silhouette)
                    cg.fillPath()
                    cg.restoreGState()
                }
                plate(12, 14, inks.shadow)
                // Overlapping silhouettes connect the face to its dark side wall.
                for depth in stride(from: 7, through: 0, by: -1) {
                    plate(CGFloat(depth), CGFloat(depth), inks.edge)
                }
                for (path, ink) in faces {
                    cg.addPath(path)
                    cg.setLineWidth(2)
                    cg.setStrokeColor(NSColor(hex: inks.edge).cgColor)
                    cg.setFillColor(ink)
                    cg.drawPath(using: .fillStroke)
                }
            }
        }
        .padding(-Self.bleed)
        .frame(width: (bounds.width + 17) * scale, height: titleHeight)
        .accessibilityElement(children: .ignore)
    }
}

private struct StudioScene: View {
    let exposure: Int

    var body: some View {
        Image("StudioScene").resizable().scaledToFit()
            .overlay {
                Canvas { context, size in
                    context.scaleBy(x:size.width/520, y:size.height/184)
                    func ink(_ hex: String) -> GraphicsContext.Shading { .color(Color(nsColor:NSColor(hex:hex))) }
                    func pt(_ x:CGFloat, _ y:CGFloat) -> CGPoint { CGPoint(x:x,y:y) }
                    // Approach, hold the knot, pull the ribbon taut, release, then park.
                    let drag: [CGFloat] = [1,1,1,1,1,1,1,0.86,0.64,0.39,0.13,-0.065,0,0,0,0,0]
                    let f = drag[exposure]
                    let end = pt(362-29*f,130-49*f)
                    func ribbon(_ dy:CGFloat) -> Path {
                        Path { p in
                            p.move(to:pt(104,119+dy))
                            p.addCurve(to:pt(166,96+dy),control1:pt(111,90+dy),control2:pt(143,80+dy))
                            p.addCurve(to:pt(223,113+dy),control1:pt(189,112+dy),control2:pt(198,121+dy))
                            p.addCurve(to:pt(275,105+dy+5*f),control1:pt(248,105+dy),control2:pt(263,97+dy+3*f))
                            p.addCurve(to:pt(319-4*f,150+dy-27*f),control1:pt(293,118+dy+5*f),control2:pt(289,148+dy-16*f))
                            p.addCurve(to:pt(end.x,end.y+dy),control1:pt(340-6*f,152+dy-34*f),control2:pt(end.x-12+7*f,end.y+dy+9+13*f))
                        }
                    }
                    context.stroke(ribbon(4),with:ink("34305C"),style:StrokeStyle(lineWidth:13,lineCap:.round))
                    context.stroke(ribbon(0),with:ink("66DDCC"),style:StrokeStyle(lineWidth:12,lineCap:.round))
                    let handles = [(pt(80,129),pt(125,110)), (pt(end.x-22+13*f,end.y+16+10*f),pt(end.x+23-13*f,end.y-15-10*f))]
                    for (a,b) in handles {
                        context.stroke(Path { $0.move(to:a); $0.addLine(to:b) },with:ink("312653"),lineWidth:1.4)
                        for p in [a,b] {
                            let dot = Path(ellipseIn:CGRect(x:p.x-2.8,y:p.y-2.8,width:5.6,height:5.6))
                            context.fill(dot,with:ink("F7F1FF")); context.stroke(dot,with:ink("382752"),lineWidth:1.3)
                        }
                    }
                    for p in [pt(104,119),end] {
                        let box = Path(CGRect(x:p.x-3.5,y:p.y-3.5,width:7,height:7))
                        context.fill(box,with:ink("F7F1FF")); context.stroke(box,with:ink("382752"),lineWidth:1.3)
                    }
                    let tip: CGPoint
                    switch exposure {
                    case 0...1: tip = pt(397,27)
                    case 2: tip = pt(388,31)
                    case 3: tip = pt(367,43)
                    case 4: tip = pt(346,66)
                    case 5...12: tip = end
                    case 13: tip = pt(371,113)
                    case 14: tip = pt(390,76)
                    case 15: tip = pt(400,39)
                    default: tip = pt(397,27)
                    }
                    context.translateBy(x:tip.x,y:tip.y)
                    let cursor = Path { path in
                        path.addLines([pt(0,0),pt(3,26),pt(10,19),pt(17,27),pt(22,23),pt(15,15),pt(25,12)])
                        path.closeSubpath()
                    }
                    var shadow = context
                    let held = (5...12).contains(exposure)
                    shadow.translateBy(x:held ? 1 : 3,y:held ? 1 : 4)
                    shadow.fill(cursor,with:ink("34264F"))
                    context.fill(cursor,with:ink("FFF4CA"))
                    context.stroke(cursor,with:ink("47335D"),style:StrokeStyle(lineWidth:1.4,lineJoin:.round))
                }.allowsHitTesting(false)
            }
    }
}

private struct FavoriteBannerArtwork: View {
    let exposure: Int
    let count: Int
    private let ink = Color(nsColor: NSColor(hex: "542542"))

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 700
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    StudioWordmark(exposure: exposure, bannerWidth: geo.size.width, style: .favorites)
                        .accessibilityLabel("Favorites")
                    Text(count == 1 ? "1 saved design" : "\(count) saved designs")
                        .font(.system(size: compact ? 12 : 15, weight: .medium))
                        .foregroundStyle(ink)
                }.padding(.leading, compact ? 18 : 32)
                Spacer(minLength: 6)
                prints.frame(width: min(geo.size.width * 0.48, 560))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LinearGradient(colors: ["FFF0DB", "FFDCD4", "F6C0D2"].map { Color(nsColor: NSColor(hex: $0)) },
                                       startPoint: .leading, endPoint: .trailing))
        }.frame(height: 142)
    }

    // Draw in print-sized coordinates so the whole edition scales together in a narrow window.
    private var prints: some View {
        Canvas { ctx, size in
            let scale = min(size.width / 330, size.height / 142)
            ctx.translateBy(x: size.width / 2, y: size.height / 2)
            ctx.scaleBy(x: scale, y: scale)
            let mint = Color(nsColor: NSColor(hex: "75DCCA"))
            let lilac = Color(nsColor: NSColor(hex: "AD95FF"))
            let cream = Color(nsColor: NSColor(hex: "FFF4CE"))
            let pink = Color(nsColor: NSColor(hex: "F8618D"))
            let paper = Path(roundedRect: CGRect(x: -45, y: -50, width: 90, height: 100), cornerRadius: 6)
            func phase(_ start: Int, _ length: Int) -> CGFloat {
                min(1, max(0, CGFloat(exposure - start) / CGFloat(length)))
            }
            func line(_ c: GraphicsContext, _ a: CGPoint, _ b: CGPoint, _ color: Color, _ width: CGFloat) {
                var p = Path(); p.move(to: a); p.addLine(to: b)
                c.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
            }
            var heart = Path()
            heart.move(to: CGPoint(x: 0, y: 23))
            heart.addQuadCurve(to: .init(x: -26,y: -6), control: .init(x: -24,y: 5))
            heart.addQuadCurve(to: .init(x: 0,y: -15), control: .init(x: -28,y: -33))
            heart.addQuadCurve(to: .init(x: 26,y: -6), control: .init(x: 28,y: -33))
            heart.addQuadCurve(to: .init(x: 0,y: 23), control: .init(x: 24,y: 5))
            heart.closeSubpath()
            for index in 0..<3 {
                let t = phase(index, 6)
                let ease = 1 - (1-t)*(1-t)
                let x: CGFloat = [-58, 58, 0][index]
                let angle: Double = [-17, 16, -4][index]
                var c = ctx
                c.translateBy(x: x * ease, y: (1-ease)*21 + (index == 2 ? -2 : 4))
                c.rotate(by: .degrees(angle * ease + 8 * (1-ease)))
                var shadow = c; shadow.translateBy(x: 3, y: 4)
                shadow.fill(paper, with: .color(ink.opacity(0.26)))
                c.fill(paper, with: .color([mint, lilac, cream][index]))
                c.stroke(paper, with: .color(ink), lineWidth: 1.5)
                c.stroke(Path(roundedRect: CGRect(x: -39, y: -44, width: 78, height: 88), cornerRadius: 3),
                         with: .color(ink.opacity(0.55)), lineWidth: 0.9)
                if index == 0 {
                    for r in [30, 23, 16, 9] {
                        c.stroke(Path(ellipseIn: CGRect(x: -r, y: -r, width: 2*r, height: 2*r)),
                                 with: .color(ink), lineWidth: 2.5)
                    }
                } else if index == 1 {
                    for i in 0..<14 {
                        var ray = c; ray.rotate(by: .degrees(Double(i)*360/14))
                        line(ray, .init(x: 0,y: 8), .init(x: 0,y: 32), ink, 2)
                    }
                } else {
                    var stamp = c
                    let drop = phase(6, 5)
                    let bounce: CGFloat = [0, 0.10, -0.04, 0][min(3, max(0, exposure-11))]
                    stamp.translateBy(x: (1-drop)*24, y: -(1-drop)*35 - 2)
                    stamp.rotate(by: .degrees(Double(1-drop)*23))
                    stamp.scaleBy(x: 1+bounce, y: 1-bounce)
                    var edge = stamp; edge.translateBy(x: 1.6, y: 3)
                    edge.fill(heart, with: .color(ink))
                    stamp.fill(heart, with: .color(pink)); stamp.stroke(heart, with: .color(ink), lineWidth: 1.5)
                    line(c, .init(x: -15,y: 33), .init(x: 15,y: 33), ink, 1.5)
                }
            }
            if exposure >= 11 {
                let accents: [(x: CGFloat, y: CGFloat, scale: CGFloat, tilt: Double)] = [
                    (-125, -24, 0.32, -18), (123, -34, 0.39, 14), (137, -16, 0.21, 24)
                ]
                let pop: CGFloat = exposure == 12 ? 1.22 : 1
                for accent in accents {
                    var print = ctx
                    print.translateBy(x: accent.x, y: accent.y)
                    print.rotate(by: .degrees(accent.tilt))
                    let scale = accent.scale * pop
                    print.scaleBy(x: scale, y: scale)
                    print.fill(heart, with: .color(pink))
                    print.stroke(heart, with: .color(ink), lineWidth: 1 / scale)
                }
            }
        }.accessibilityHidden(true)
    }
}

private struct TemplateBannerArtwork: View {
    let exposure: Int
    let count: Int
    private let ink = Color(nsColor: NSColor(hex: "173F40"))

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 700
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    StudioWordmark(exposure: exposure, bannerWidth: geo.size.width, style: .templates)
                        .accessibilityLabel("Templates")
                    Text(count == 1 ? "1 saved template" : "\(count) saved templates")
                        .font(.system(size: compact ? 12 : 15, weight: .medium))
                }.foregroundStyle(ink).padding(.leading, compact ? 18 : 32)
                Spacer(minLength: 6)
                stamp.frame(width: min(geo.size.width * 0.48, 560)).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LinearGradient(colors: ["EBF8DF", "CAEFDA", "A3DDCC"].map { Color(nsColor: NSColor(hex: $0)) },
                                       startPoint: .leading, endPoint: .trailing))
        }.frame(height: 142)
    }

    private func drawDraftingTools(in context: GraphicsContext) {
        var mat = context
        mat.rotate(by: .degrees(-8))
        func progress(start: CGFloat, duration: CGFloat) -> CGFloat {
            let t = min(1, max(0, (CGFloat(exposure) - start) / duration))
            return t * t * (3 - 2 * t)
        }

        let grid = Path { path in
            for x in stride(from: -192, through: 192, by: 16) {
                let column = CGFloat(x + 192) / 384
                let length = 96 * progress(start: 1 + 5 * column, duration: 5)
                path.move(to: CGPoint(x: x, y: -46))
                path.addLine(to: CGPoint(x: CGFloat(x), y: -46 + length))
            }
            for y in stride(from: -46, through: 50, by: 16) {
                let row = CGFloat(y + 46) / 96
                let length = 384 * progress(start: 2 * row, duration: 8)
                path.move(to: CGPoint(x: -192, y: y))
                path.addLine(to: CGPoint(x: -192 + length, y: CGFloat(y)))
            }
        }
        mat.stroke(grid, with: .color(ink.opacity(0.14)), lineWidth: 0.75)

        var ruler = context
        let remaining = 1 - progress(start: 0, duration: 8)
        ruler.translateBy(x: -103 - 14 * remaining, y: 3 + 6 * remaining)
        ruler.rotate(by: .degrees(-19 + 8 * Double(remaining)))
        let body = Path(roundedRect: CGRect(x: -75, y: -10, width: 150, height: 20), cornerRadius: 3)
        ruler.fill(body.offsetBy(dx: 1, dy: 3), with: .color(ink.opacity(0.16)))
        ruler.fill(body, with: .color(Color(nsColor: NSColor(hex: "D8EABC"))))
        ruler.stroke(body, with: .color(ink.opacity(0.8)), lineWidth: 1.2)
        let divisions = Path { path in
            for i in 0...25 {
                let x = -57 + i * 5
                path.move(to: CGPoint(x: x, y: -10))
                path.addLine(to: CGPoint(x: x, y: i.isMultiple(of: 5) ? 1 : -5))
            }
        }
        ruler.stroke(divisions, with: .color(ink), lineWidth: 1)
        ruler.stroke(Path(ellipseIn: CGRect(x: -70, y: -2, width: 4, height: 4)), with: .color(ink), lineWidth: 1)
    }

    private var stamp: some View {
        Canvas { context, size in
            let scale = min(size.width / 395, size.height / 142)
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: scale, y: scale)
            drawDraftingTools(in: context)
            context.rotate(by: .degrees(-8))
            let coral = Color(nsColor: NSColor(hex: "EB705F"))
            let cream = Color(nsColor: NSColor(hex: "FFEDBC"))
            let violet = Color(nsColor: NSColor(hex: "A49CE6"))
            let teal = Color(nsColor: NSColor(hex: "77C7AC"))
            func piece(_ path: Path, color: Color, in ctx: GraphicsContext) {
                ctx.fill(path, with: .color(color))
                ctx.stroke(path, with: .color(ink), lineWidth: 1.6)
            }
            let ticket = Path(roundedRect: CGRect(x: -95, y: -20, width: 195, height: 66), cornerRadius: 5)
            var paper = context
            paper.translateBy(x: 0, y: 6)
            paper.rotate(by: .degrees(8))
            paper.fill(ticket.offsetBy(dx: 4, dy: 6), with: .color(ink.opacity(0.16)))
            piece(ticket, color: teal, in: paper)
            piece(ticket, color: cream, in: context)
            let seam = Path { p in p.move(to: CGPoint(x: 63, y: -19)); p.addLine(to: CGPoint(x: 63, y: 45)) }
            context.stroke(seam, with: .color(ink.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            for x in [-80, -74, -70, -63, -59, -51, -46] {
                context.fill(Path(CGRect(x: x, y: 5, width: x.isMultiple(of: 2) ? 2 : 4, height: 20)), with: .color(ink))
            }
            piece(Path(ellipseIn: CGRect(x: 75, y: 6, width: 13, height: 13)), color: teal, in: context)

            // The impression appears on contact, then the block lifts away from the paper.
            if exposure >= 7 {
                var impression = context
                impression.translateBy(x: 16, y: 13)
                for _ in 0..<6 {
                    impression.fill(Path(ellipseIn: CGRect(x: -7, y: -20, width: 14, height: 23)), with: .color(coral))
                    impression.rotate(by: .degrees(60))
                }
                impression.fill(Path(ellipseIn: CGRect(x: -4, y: -4, width: 8, height: 8)), with: .color(cream))
            }
            let drop: [CGFloat] = [0, 0, 1, 4, 10, 21, 32, 43, 43, 39, 29, 16, 6, -1, -3, -1, 0]
            var block = context
            block.translateBy(x: 16, y: -25 + drop[exposure])
            block.rotate(by: .degrees(Double(43 - drop[exposure]) * 0.2))
            let handle = Path { p in
                p.move(to: CGPoint(x: -13, y: -4))
                p.addQuadCurve(to: CGPoint(x: -9, y: -20), control: CGPoint(x: -7, y: -11))
                p.addQuadCurve(to: CGPoint(x: -15, y: -31), control: CGPoint(x: -17, y: -24))
                p.addQuadCurve(to: CGPoint(x: 15, y: -31), control: CGPoint(x: 0, y: -51))
                p.addQuadCurve(to: CGPoint(x: 9, y: -20), control: CGPoint(x: 17, y: -24))
                p.addQuadCurve(to: CGPoint(x: 13, y: -4), control: CGPoint(x: 7, y: -11))
                p.closeSubpath()
            }
            piece(handle, color: violet, in: block)
            piece(Path(roundedRect: CGRect(x: -29, y: -6, width: 58, height: 12), cornerRadius: 3), color: coral, in: block)
            block.fill(Path(roundedRect: CGRect(x: -26, y: 5, width: 52, height: 4), cornerRadius: 1), with: .color(ink))
        }
    }
}

// A paper speech balloon becomes a Bézier sketch as the reply arrives.
private struct DesignChatBannerArtwork: View {
    let exposure: Int
    private func color(_ hex: String) -> Color { Color(nsColor: NSColor(hex: hex)) }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                LinearGradient(colors: [color("F4E9FE"), color("DED1F8"), color("C7C0F7")],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Canvas { ctx, size in
                    let width = min(132, size.width * 0.40)
                    ctx.translateBy(x: size.width - width - 5, y: size.height - 53)
                    ctx.scaleBy(x: width / 132, y: 1)
                    let ink = color("493272")
                    var grid = Path()
                    for x in stride(from: -4, through: 155, by: 15) {
                        grid.move(to: CGPoint(x: x, y: 51)); grid.addLine(to: CGPoint(x: x + 49, y: 30))
                    }
                    for x in stride(from: 0, through: 144, by: 15) {
                        grid.move(to: CGPoint(x: x, y: 32)); grid.addLine(to: CGPoint(x: x + 40, y: 51))
                    }
                    ctx.stroke(grid, with: .color(ink.opacity(0.14)), lineWidth: 0.7)
                    let settle: [CGFloat] = [1, 0.84, 0.52, 0.18, -0.08, 0.03, 0]
                    func slip(_ delay: Int) -> CGFloat { settle[min(6, max(0, exposure - delay))] }
                    func balloon(_ w: CGFloat, _ h: CGFloat) -> Path {
                        Path { p in
                            p.move(to: CGPoint(x: 5, y: 0))
                            p.addLine(to: CGPoint(x: w-5, y: 0))
                            p.addQuadCurve(to: CGPoint(x: w, y: 5), control: CGPoint(x: w, y: 0))
                            p.addLine(to: CGPoint(x: w, y: h-5))
                            p.addQuadCurve(to: CGPoint(x: w-5, y: h), control: CGPoint(x: w, y: h))
                            p.addLine(to: CGPoint(x: 17, y: h)); p.addLine(to: CGPoint(x: 8, y: h+6))
                            p.addLine(to: CGPoint(x: 9, y: h)); p.addLine(to: CGPoint(x: 5, y: h))
                            p.addQuadCurve(to: CGPoint(x: 0, y: h-5), control: CGPoint(x: 0, y: h))
                            p.addLine(to: CGPoint(x: 0, y: 5)); p.addQuadCurve(to: CGPoint(x: 5, y: 0), control: .zero)
                            p.closeSubpath()
                        }
                    }
                    func paper(_ path: Path, _ fill: Color, in c: GraphicsContext) {
                        var shadow = c; shadow.translateBy(x: 2, y: 3)
                        shadow.fill(path, with: .color(ink))
                        c.fill(path, with: .color(fill)); c.stroke(path, with: .color(ink), lineWidth: 1.3)
                    }
                    var back = ctx
                    back.translateBy(x: 13 - 9 * slip(1), y: 5 + 8 * slip(1))
                    back.rotate(by: .degrees(-10 - 5 * slip(1)))
                    paper(balloon(45, 24), color("FFBB99"), in: back)
                    for i in 0..<3 {
                        let y = 10 - 3 * sin(Double.pi * min(1, max(0, Double(exposure - 3 - i) / 4)))
                        back.fill(Path(ellipseIn: CGRect(x: CGFloat(10 + 9 * i), y: CGFloat(y), width: 4, height: 4)), with: .color(ink))
                    }
                    var front = ctx
                    front.translateBy(x: 51 + 12 * slip(4), y: 13 + 9 * slip(4))
                    front.rotate(by: .degrees(5 + 5 * slip(4)))
                    paper(balloon(58, 27), color("92E3D4"), in: front)
                    var curve = Path()
                    curve.move(to: CGPoint(x: 8, y: 18))
                    curve.addCurve(to: CGPoint(x: 49, y: 8), control1: CGPoint(x: 22, y: -5), control2: CGPoint(x: 32, y: 33))
                    let t = CGFloat(max(0, min(8, exposure - 8))) / 8
                    front.stroke(curve.trimmedPath(from: 0, to: t), with: .color(ink), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                    for pos in [CGPoint(x: 8, y: 18), curve.trimmedPath(from: 0, to: t).currentPoint ?? CGPoint(x: 8, y: 18)] {
                        let node = Path(CGRect(x: pos.x-2, y: pos.y-2, width: 4, height: 4))
                        front.fill(node, with: .color(.white)); front.stroke(node, with: .color(ink), lineWidth: 1)
                    }
                }
                StudioWordmark(exposure: exposure, bannerWidth: geo.size.width, style: .designChat)
                    .padding(.leading, 12)
            }
        }.frame(height: 78).accessibilityHidden(true)
    }
}

private struct SettingsBannerArtwork: View {
    let exposure: Int
    private func ink(_ hex: String) -> Color { Color(nsColor: NSColor(hex: hex)) }

    // The patch lead disappears behind the fader panel; a small LED meter balances it on the right.
    private func deskDetails(width: CGFloat) -> some View {
        Canvas { context, size in
            let outline = ink("63495F")
            let right = size.width - width * 0.1
            let left = right - 170
            let y = size.height * 0.61
            var lead = Path()
            lead.move(to: CGPoint(x: left + 14, y: y))
            lead.addCurve(to: CGPoint(x: left - 47, y: y + 17),
                          control1: CGPoint(x: left - 28, y: y - 17), control2: CGPoint(x: left - 21, y: y + 44))
            lead.addQuadCurve(to: CGPoint(x: left - 76, y: y - 6), control: CGPoint(x: left - 60, y: y - 6))
            let drawn = lead.trimmedPath(from: 0, to: min(1, CGFloat(exposure + 1) / 11))
            for (weight, color) in [(5.0, outline), (2.5, ink("77CBB9"))] {
                context.stroke(drawn, with: .color(color), style: StrokeStyle(lineWidth: weight, lineCap: .round))
            }
            let plug = Path(roundedRect: CGRect(x: left - 86, y: y - 10, width: 13, height: 8), cornerRadius: 2)
            context.fill(plug, with: .color(ink("EBA989")))
            context.stroke(plug, with: .color(outline), lineWidth: 1.3)
            for i in 0..<4 {
                let bar = Path(roundedRect: CGRect(x: right + 12 + CGFloat(i) * 6, y: 64 - CGFloat(i) * 3,
                                                   width: 4, height: 7 + CGFloat(i) * 3), cornerRadius: 1.5)
                context.fill(bar, with: .color(i * 3 <= exposure ? ink(["75CDB9", "83BFAE", "F4B969", "ED937D"][i]) : outline.opacity(0.18)))
            }
        }
        .frame(width: min(width * 0.49, 430))
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityHidden(true)
    }

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 700
            ZStack(alignment: .leading) {
                LinearGradient(colors: [ink("FFF1DD"), ink("F5D1CD")], startPoint: .leading, endPoint: .trailing)
                deskDetails(width: geo.size.width)
                HStack {
                    Spacer()
                    // A little three-channel mixing desk; each fader settles at its own mark.
                    HStack(spacing: 21) {
                        ForEach(0..<3) { channel in
                            let travel = CGFloat(min(1, max(0, Double(exposure - 2 * channel) / 9)))
                            let position: CGFloat = [-17, 13, -6][channel]
                            ZStack {
                                Capsule().fill(ink("513C58")).frame(width: 4, height: 64)
                                VStack(spacing: 8) {
                                    ForEach(0..<6) { _ in Rectangle().fill(ink("9B839C")).frame(width: 5, height: 1) }
                                }.offset(x: 11)
                                RoundedRectangle(cornerRadius: 4).fill(ink(["FF927A", "AC98F2", "68D5C4"][channel]))
                                    .frame(width: 26, height: 14)
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(ink("513C58"), lineWidth: 1.5))
                                    .offset(y: position * (2 * travel - 1))
                            }.frame(width: 28)
                        }
                    }.padding(.horizontal, 22).padding(.vertical, 14)
                    .background(ink("FFF2CD"), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(ink("513C58"), lineWidth: 2))
                    .shadow(color: ink("B895AE"), radius: 0, x: 4, y: 5)
                    .rotationEffect(.degrees(-7)).padding(.trailing, geo.size.width * 0.1)
                }
                VStack(alignment: .leading, spacing: 5) {
                    StudioWordmark(exposure: exposure, bannerWidth: geo.size.width, style: .settings)
                    Text("Make yourself at home.").font(.system(size: compact ? 12 : 15, weight: .medium))
                }.foregroundStyle(ink("493450")).padding(.leading, compact ? 18 : 32)
            }
        }.frame(height: 142)
    }
}
