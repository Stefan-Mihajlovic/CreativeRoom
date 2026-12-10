import SwiftUI

enum PreviewDevice: String, CaseIterable, Identifiable {
    case automatic = "Automatic", phone = "iPhone", tablet = "iPad", mac = "MacBook", bare = "Frame only"
    var id: Self { self }
    func resolved(for layer: Layer) -> Self {
        guard self == .automatic else { return self }
        let name = layer.name.lowercased()
        for (word, value) in [("iphone", Self.phone), ("ipad", .tablet), ("mac", .mac)] where name.contains(word) { return value }
        let size = [Int(layer.width.rounded().clamped(to: 1...65536)), Int(layer.height.rounded().clamped(to: 1...65536))].sorted()
        for (i, category) in FramePreset.categories.prefix(3).enumerated() {
            if category.presets.contains(where: { [$0.width,$0.height].sorted() == size }) { return [Self.phone,.tablet,.mac][i] }
        }
        if layer.width == layer.height { return .bare }
        if layer.width > layer.height { return .mac }
        return layer.height/layer.width >= 1.65 ? .phone : .tablet
    }
}

private extension Double {
    func clamped(to limits: ClosedRange<Double>) -> Double { min(limits.upperBound, max(limits.lowerBound, self)) }
}

extension PageScene {
    var screens: [Layer] {
        ordered.filter { $0.visible && $0.layer.kind == .frame && $0.layer.isSection != true && $0.layer.isGroup != true && $0.layer.componentSet == nil }.map(\.layer)
    }
}

extension Artboard {
    var screens: [Layer] { scene.screens }
    /// Presentation includes the contents of this frame only, in its own coordinate system.
    func previewPage(_ id: UUID) -> Artboard? {
        guard screens.contains(where: { $0.id == id }) else { return nil }
        return try? exportArea(selection: [id])
    }
    func link(at point: CGPoint) -> UUID? {
        interactions(at: point, in: scene).first(where: { $0.trigger == .tap })?.destination
    }
    func interactions(at point: CGPoint, in graph: PageScene) -> [PrototypeInteraction] {
        for item in graph.ordered.reversed() where item.visible && item.allowsHit(at: point) {
            let local = point.applying(item.toPage.inverted())
            guard item.layer.contains(local, tolerance: 0) else { continue }
            return ([item.id] + graph.ancestors(of: item.id)).flatMap { graph.byID[$0]?.layer.interactions ?? [] }
        }
        return []
    }
}

@MainActor final class PrototypePlayer: NSObject, ObservableObject, NSWindowDelegate {
    @Published var board = Artboard()
    @Published var frameID: UUID?
    @Published var device: PreviewDevice = .automatic
    @Published private(set) var presenting = false
    @Published var rotated = false
    @Published var bars = true
    @Published var history: [UUID] = []
    @Published private(set) var showsNotes = false
    @Published var slideshow = false
    var visibleSlides: [Layer] { pages.flatMap { $0.slides.filter(\.visible) } }
    private(set) var timeline: SlideTimeline?
    @Published private(set) var buildGroup = 0
    @Published private(set) var buildStart = Date()
    private func startBuilds(_ art: Artboard?, delay: Double = 0) {
        timeline = art.map(SlideTimeline.init)
        buildGroup = 0
        buildStart = Date().addingTimeInterval(delay)
    }
    func stepSlide(_ step: Int) {
        guard slideshow, let timeline else { return }
        if !overlays.isEmpty { activate(PrototypeInteraction(action: .close)); return }
        if step > 0, buildGroup < timeline.last {
            buildGroup += 1; buildStart = Date()
        } else if step < 0, buildGroup > 0 {
            buildGroup -= 1; buildStart = .distantPast
        } else if let target = slideOffset(step) {
            let arrival = step > 0 ? target : frameID
            let transition = visibleSlides.first { $0.id == arrival }?.slideTransition ?? SlideTransition()
            switchScreen(target, using: step > 0 ? transition.motion : transition.reversedMotion)
            if step < 0 { buildGroup = self.timeline?.last ?? 0; buildStart = .distantPast }
        }
    }
    func slideOffset(_ offset: Int) -> UUID? {
        let slides = visibleSlides
        guard let i = slides.firstIndex(where: { $0.id == frameID }), slides.indices.contains(i + offset) else { return nil }
        return slides[i + offset].id
    }
    private(set) var pages: [Artboard] = []
    private var runtime = Design()
    @Published private(set) var runtimeError: String?
    private var scrollOffsets: [UUID:CGPoint] = [:]
    func scroll(by delta: CGPoint) {
        guard let id = frameID, let page = page(containing:id), let frame = page.scene.byID[id] else { return }
        guard !slideshow else { return }
        let bounds = page.scene.subtree([id]).dropFirst().filter(\.visible).reduce(CGRect.null) { $0.union($1.visualRect.applying(frame.childToPage.inverted())) }
        guard !bounds.isNull else { return }
        let old = scrollOffsets[id] ?? .zero
        let next = CGPoint(x:max(0,min(max(0,bounds.maxX-frame.layer.width),old.x+delta.x)),y:max(0,min(max(0,bounds.maxY-frame.layer.height),old.y+delta.y)))
        scrollOffsets[id] = next
        var display = page
        for i in display.layers.indices where display.layers[i].parentID == id { display.layers[i].x -= next.x; display.layers[i].y -= next.y }
        board = display
    }
    private func scroll(to target: UUID) {
        guard let id = frameID, let page = page(containing:id), let frame = page.scene.byID[id], let item = page.scene.byID[target], page.scene.ancestors(of:target).contains(id) else { return }
        let current = scrollOffsets[id] ?? .zero
        let local = item.visualRect.applying(frame.childToPage.inverted())
        scroll(by:CGPoint(x:local.minX-current.x,y:local.minY-current.y))
    }
    private func publishRuntime() {
        pages = runtime.boards
        if let id = frameID, let current = page(containing:id) { board = current; scroll(by:.zero) }
        transitionID = UUID()
    }
    @Published private(set) var overlays: [UUID] = []
    @Published private(set) var motion = PrototypeMotion()
    private(set) var outgoing: Artboard?
    private(set) var transitionID = UUID()
    private var window: NSWindow?
    private var presenterWindow: NSWindow?
    private var speakerDisplay: CGDirectDisplayID?
    private var audienceDisplay: CGDirectDisplayID?

    var activeScreen: UUID? { overlays.last ?? frameID }
    func page(containing id: UUID) -> Artboard? {
        pages.first { page in page.layers.contains { $0.id == id } && page.screens.contains { $0.id == id } }
    }
    private var temporaryMonitor: Any?
    private func endTemporaryMonitor() {
        if let temporaryMonitor { NSEvent.removeMonitor(temporaryMonitor); self.temporaryMonitor = nil }
    }
    func activateTemporarily(_ rule: PrototypeInteraction, hotspot: CGRect) {
        guard temporaryMonitor == nil, let window, let previous = frameID else { return }
        let stack = overlays, visits = history
        activate(rule)
        guard frameID != previous || overlays != stack else { return }
        let events: NSEvent.EventTypeMask = rule.trigger == .press ? [.leftMouseUp] : [.mouseMoved, .leftMouseDragged, .mouseExited]
        temporaryMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self, weak window] event in
            guard let self, let window else { return event }
            if rule.trigger == .hover, hotspot.contains(window.mouseLocationOutsideOfEventStream) { return event }
            endTemporaryMonitor()
            if frameID != previous { switchScreen(previous, using: rule.motion) }
            history = visits; overlays = stack
            return rule.trigger == .press ? nil : event
        }
    }
    func activate(_ input: PrototypeInteraction) {
        var rule = input
        if let id = rule.durationVariable, case .timing(let value) = try? runtime.resolvedVariable(id).value { rule.motion.duration = Int(min(10000,max(1,value))) }
        if let id = rule.easingVariable, case .easing(let value) = try? runtime.resolvedVariable(id).value { rule.motion.easing = value }
        runtimeError = nil
        endTemporaryMonitor()
        let target = rule.destination
        if [.navigate,.overlay,.swap].contains(rule.action), target.flatMap(page(containing:)) == nil { return }
        motion = rule.motion
        switch rule.action {
        case .openLink:
            if let raw = rule.url, let url = URL(string:raw), ["https","http","mailto"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) }
        case .scrollTo: if let target { scroll(to:target) }
        case .conditional:
            if let id = rule.variableID, let variable = try? runtime.resolvedVariable(id) {
                let expected = try? variable.value.replacing(with:rule.stateValue ?? "")
                if let destination = variable.value == expected ? target : rule.elseDestination { go(destination,using:rule.motion) }
            }
        case .setVariable:
            do {
                guard let id = rule.variableID, var variable = runtime.variables?.first(where:{ $0.id == id }) else { return }
                variable.value = try variable.value.replacing(with:rule.stateValue ?? ""); variable.aliasID = nil; variable.modeValues = nil
                try runtime.updateVariable(variable); publishRuntime()
            } catch { runtimeError = error.localizedDescription }
        case .setMode:
            do {
                guard let mode = rule.modeID, let collection = rule.collectionID else { return }
                try runtime.setVariableMode(mode,collection:collection); publishRuntime()
            } catch { runtimeError = error.localizedDescription }
        case .changeTo:
            guard let instance = rule.instanceID, let definition = runtime.boards.flatMap(\.layers).first(where:{ $0.id == target })?.component else { return }
            outgoing = frameID.flatMap(board.previewPage)
            for p in runtime.boards.indices {
                if let i = runtime.boards[p].layers.firstIndex(where:{ $0.id == instance }), runtime.canUseComponent(definition.id,inside:instance,on:runtime.boards[p].id) {
                    runtime.boards[p].layers[i].instanceOf = definition.id
                    runtime.boards[p].layers[i].overrides = (runtime.boards[p].layers[i].overrides ?? []).union([.instanceOf])
                }
            }
            runtime.syncInstances(); publishRuntime()
        case .navigate:
            if let target { go(target, using: rule.motion) }
        case .back: back(using: rule.motion)
        case .overlay, .swap:
            guard let target, target != activeScreen, !overlays.contains(target) else { return }
            if rule.action == .swap, !overlays.isEmpty { overlays.removeLast() }
            overlays.append(target)
        case .close: if !overlays.isEmpty { overlays.removeLast() }
        }
    }
    func back(using motion: PrototypeMotion = PrototypeMotion()) {
        guard let target = history.popLast() else { return }
        switchScreen(target, using: motion)
    }
    private func switchScreen(_ target: UUID, using next: PrototypeMotion) {
        guard let page = page(containing: target) else { return }
        endTemporaryMonitor()
        outgoing = next.animation == .instant ? nil : (timeline?.sample(group: buildGroup, elapsed: max(0, -buildStart.timeIntervalSinceNow * 1000)) ?? frameID.flatMap(board.previewPage))
        motion = next; transitionID = UUID()
        overlays = []; board = page; frameID = target; scroll(by:.zero)
        if slideshow {
            startBuilds(page.previewPage(target), delay: next.animation == .instant || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Double(next.duration)/1000)
        }
    }

    func present(_ board: Artboard, frame: UUID, device: PreviewDevice, bars: Bool, slideshow: Bool = false, pages: [Artboard] = [], design: Design? = nil, presenter: Bool = false) {
        let source = NSApp.keyWindow?.screen ?? NSScreen.main
        if presenting { close() }
        runtime = design ?? Design(); runtime.boards = pages.isEmpty ? [board] : pages
        runtimeError = nil; scrollOffsets = [:]
        endTemporaryMonitor()
        self.pages = pages.isEmpty ? [board] : pages
        outgoing = nil; overlays = []; motion = PrototypeMotion(); transitionID = UUID()
        showsNotes = slideshow && presenter
        self.slideshow = slideshow
        startBuilds(slideshow ? board.previewPage(frame) : nil)
        self.board = board; frameID = frame; self.device = device; self.bars = bars; rotated = false; history = []
        speakerDisplay = source?.displayID
        presenting = true
        if slideshow {
            NotificationCenter.default.addObserver(self, selector: #selector(displayConfigurationChanged),
                name: NSApplication.didChangeScreenParametersNotification, object: nil)
        }
        configureWindows(on: NSScreen.screens)
    }

    @objc private func displayConfigurationChanged() {
        guard presenting, slideshow else { return }
        configureWindows(on: NSScreen.screens)
    }

    func configureWindows(on screens: [NSScreen]) {
        guard let speaker = screens.first(where: { $0.displayID == speakerDisplay }) ?? screens.first else { return }
        speakerDisplay = speaker.displayID
        let external = slideshow ? Self.audienceScreen(in: screens, speaker: speaker, preferred: audienceDisplay) : nil
        if let external {
            if presenterWindow == nil {
                closeWindows()
                let audience = AudienceWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
                audience.title = "CreativeRoom Slides"
                audience.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
                audience.backgroundColor = .black
                audience.hasShadow = false
                audience.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                audience.contentView = NSHostingView(rootView: AudienceStage(player: self))
                prepareWindow(audience)
                window = audience
                let console = titledWindow("Presenter Display")
                console.collectionBehavior.insert(.fullScreenAuxiliary)
                console.contentView = NSHostingView(rootView: PresenterDisplay(player: self))
                presenterWindow = console
            }
            audienceDisplay = external.displayID
            window?.setFrame(external.frame, display: true)
            presenterWindow?.setFrame(speaker.visibleFrame, display: true)
            window?.orderFront(nil)
            presenterWindow?.makeKeyAndOrderFront(nil)
        } else if window == nil || presenterWindow != nil {
            closeWindows()
            let stage = titledWindow(slideshow ? "CreativeRoom Slides" : "Prototype")
            stage.contentView = NSHostingView(rootView: PrototypeStage(player: self))
            stage.setFrameOrigin(CGPoint(x: speaker.visibleFrame.midX - stage.frame.width / 2,
                                         y: speaker.visibleFrame.midY - stage.frame.height / 2))
            window = stage
            stage.makeKeyAndOrderFront(nil)
            if slideshow {
                stage.collectionBehavior.insert(.fullScreenPrimary)
                stage.toggleFullScreen(nil)
            }
        }
    }

    static func audienceScreen(in screens: [NSScreen], speaker: NSScreen, preferred: CGDirectDisplayID?) -> NSScreen? {
        let candidates = screens.filter {
            $0.frame != speaker.frame && CGDisplayMirrorsDisplay($0.displayID) == kCGNullDirectDisplay
        }
        return candidates.first { $0.displayID == preferred } ?? candidates.first
    }

    private func titledWindow(_ title: String) -> NSWindow {
        let stage = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 780, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        stage.title = title
        stage.minSize = CGSize(width: 470, height: 340)
        prepareWindow(stage)
        return stage
    }

    private func prepareWindow(_ window: NSWindow) {
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.delegate = self
    }

    func toggleNotes() {
        showsNotes.toggle()
        UserDefaults.standard.set(showsNotes, forKey: "CreativeRoom.showSpeakerNotes")
    }

    func update(_ page: Artboard, pages: [Artboard]) {
        guard presenting else { return }
        runtime.boards = pages
        try? runtime.resolveVariableBindings()
        self.pages = runtime.boards
        if let id = frameID, let current = self.page(containing: id) { board = current; scroll(by:.zero) }
        else { board = page; frameID = page.screens.first?.id; outgoing = nil }
        if slideshow, let id = frameID { timeline = board.previewPage(id).map(SlideTimeline.init); buildGroup = min(buildGroup, timeline?.last ?? 0) }
        overlays = overlays.filter { self.page(containing: $0) != nil }
        history = history.filter { self.page(containing: $0) != nil }
    }
    func go(_ target: UUID) { go(target, using: PrototypeMotion()) }
    func go(_ target: UUID, using motion: PrototypeMotion) {
        guard target != frameID, page(containing: target) != nil else { return }
        if let frameID { history.append(frameID) }
        switchScreen(target, using: motion)
    }
    func runDelays() async {
        guard let id = activeScreen, let art = page(containing: id)?.previewPage(id) else { return }
        let rules = art.scene.ordered.filter(\.visible).flatMap { $0.layer.interactions }.filter { $0.trigger == .delay }
        var waited = 0
        for rule in rules.sorted(by: { $0.delay < $1.delay }) {
            do { try await Task.sleep(for: .milliseconds(max(0, rule.delay-waited))) } catch { return }
            guard activeScreen == id else { return }
            activate(rule); waited = rule.delay
        }
    }
    private func closeWindows(closing: NSWindow? = nil) {
        for stage in [presenterWindow, window].compactMap({ $0 }) {
            stage.delegate = nil
            stage.contentView = nil
            if stage !== closing { stage.close() }
        }
        presenterWindow = nil
        window = nil
        audienceDisplay = nil
    }

    func close() { endPresentation() }
    func windowWillClose(_ notification: Notification) { endPresentation(closing: notification.object as? NSWindow) }

    private func endPresentation(closing: NSWindow? = nil) {
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        endTemporaryMonitor()
        presenting = false
        closeWindows(closing: closing)
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? kCGNullDirectDisplay
    }
}

private final class AudienceWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

struct PrototypeSurface: NSViewRepresentable {
    let art: Artboard
    var playMovies: Bool
    var activate: (PrototypeInteraction) -> Void
    var playback: PrototypePlayer? = nil
    var outgoing: Artboard? = nil
    var motion = PrototypeMotion()
    var transitionID: UUID? = nil
    func makeNSView(context: Context) -> Drawing { Drawing() }
    func updateNSView(_ v: Drawing, context: Context) {
        if v.art != art { v.art = art; v.graph = art.scene }
        v.playMovies = playMovies
        v.activate = activate
        v.playback = playback
        if v.transitionID != transitionID {
            v.transitionID = transitionID
            v.startTransition(from: outgoing, motion: motion)
        }
        v.needsDisplay = true
    }
    static func dismantleNSView(_ view: Drawing, coordinator: ()) { view.stopTransition() }
    final class Drawing: NSView {
        let movies = MoviePlayback()
        var playMovies = false
        var graph: PageScene?
        var art = Artboard()
        var activate: (PrototypeInteraction) -> Void = { _ in }
        weak var playback: PrototypePlayer?
        var transitionID: UUID?
        private var previous: Artboard?
        private var morph: SmartTransition?
        private var motion = PrototypeMotion()
        private var draggedPage: Artboard?
        private var dragFraction = 0.0
        private var startFraction = 0.0
        private var returning = false
        private var start = 0.0
        private var link: CADisplayLink?
        private var hovered: [PrototypeInteraction] = []
        private var pressed: [PrototypeInteraction] = []
        private var downPoint: CGPoint?
        private var dragged = false
        private var tracking: NSTrackingArea?
        func startTransition(from old: Artboard?, motion: PrototypeMotion) {
            let continuation = draggedPage?.layers.first?.id == art.layers.first?.id && draggedPage != nil ? dragFraction : 0
            stopTransition()
            startFraction = continuation
            hovered = []; pressed = []; downPoint = nil
            guard let old, motion.animation != .instant, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            previous = old; self.motion = motion
            if motion.animation == .smart || (motion.animation.directional && motion.matchLayers) { morph = SmartTransition(from: old, to: art) }
            startClock()
        }
        private func startClock() {
            link?.invalidate()
            start = CACurrentMediaTime()
            let timer = displayLink(target: self, selector: #selector(step))
            timer.add(to: .main, forMode: .common); link = timer
        }
        func stopTransition() {
            link?.invalidate(); link = nil; previous = nil; morph = nil
            draggedPage = nil; dragFraction = 0; startFraction = 0; returning = false
        }
        @objc private func step() {
            if elapsed >= 1 { stopTransition() }
            needsDisplay = true
        }
        private var elapsed: Double {
            let remaining = returning ? startFraction : 1-startFraction
            return (CACurrentMediaTime()-start)*1000/max(1, Double(motion.duration)*remaining)
        }
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            guard let cg = NSGraphicsContext.current?.cgContext else { return }
            func drawPage(_ page: Artboard, offset: Double = 0, alpha: Double = 1, video: Bool = false) {
                cg.saveGState()
                let direction = motion.direction.vector
                cg.translateBy(x: offset*direction.width*bounds.width, y: offset*direction.height*bounds.height)
                cg.scaleBy(x: bounds.width/page.width, y: bounds.height/page.height)
                if alpha < 1 { cg.setAlpha(alpha); cg.beginTransparencyLayer(auxiliaryInfo: nil) }
                if video && playMovies {
                    movies.begin(self, on: graph); BoardRenderer.draw(page, video: movies.frame); movies.end()
                } else { BoardRenderer.draw(page) }
                if alpha < 1 { cg.endTransparencyLayer() }
                cg.restoreGState()
            }
            guard previous != nil || draggedPage != nil else { drawPage(art, video: true); return }
            let source = previous ?? art, target = draggedPage ?? art
            let t: Double
            if returning { t = startFraction * (1-motion.progress(elapsed)) }
            else if draggedPage != nil { t = dragFraction }
            else { t = startFraction + (1-startFraction)*motion.progress(elapsed) }
            if let morph { drawPage(morph.sample(t, motion: motion)); return }
            let placement = motion.placement(t)
            func old() { drawPage(source, offset: placement.old, alpha: placement.oldAlpha) }
            func new() { drawPage(target, offset: placement.new, alpha: placement.newAlpha) }
            if placement.oldOnTop { new(); old() } else { old(); new() }
        }
        private func hits(_ event: NSEvent) -> [PrototypeInteraction] {
            let p = convert(event.locationInWindow, from: nil)
            guard bounds.contains(p), let graph else { return [] }
            return art.interactions(at: CGPoint(x: p.x*art.width/bounds.width, y: p.y*art.height/bounds.height), in: graph)
        }
        override func scrollWheel(with event: NSEvent) {
            playback?.scroll(by:CGPoint(x:-event.scrollingDeltaX*art.width/max(1,bounds.width),y:-event.scrollingDeltaY*art.height/max(1,bounds.height)))
        }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
            addTrackingArea(area); tracking = area
        }
        private func temporary(_ rule: PrototypeInteraction) {
            guard let item = graph?.ordered.last(where: { $0.layer.interactions.contains(where: { $0.id == rule.id }) }) else { return }
            let r = item.visualRect.intersection(item.clip)
            let sx = bounds.width/art.width, sy = bounds.height/art.height
            let rect = CGRect(x: r.minX*sx, y: r.minY*sy, width: r.width*sx, height: r.height*sy)
            playback?.activateTemporarily(rule, hotspot: convert(rect, to: nil))
        }
        private func hover(_ next: [PrototypeInteraction]) {
            let old = hovered
            hovered = next
            if let leave = old.first(where: { $0.trigger == .leave && !next.contains($0) }) { activate(leave) }
            else if let rule = next.first(where: { $0.trigger == .hover && !old.contains($0) }) { temporary(rule) }
            else if let enter = next.first(where: { $0.trigger == .enter && !old.contains($0) }) { activate(enter) }
        }
        override func mouseMoved(with event: NSEvent) { hover(hits(event)) }
        override func mouseEntered(with event: NSEvent) { hover(hits(event)) }
        override func mouseExited(with event: NSEvent) { hover([]) }
        override func mouseDown(with event: NSEvent) {
            pressed = hits(event); downPoint = event.locationInWindow; dragged = false
            if let rule = pressed.first(where: { $0.trigger == .press }) { temporary(rule) }
            else if let rule = pressed.first(where: { $0.trigger == .down }) { activate(rule) }
        }
        override func mouseDragged(with event: NSEvent) {
            guard let downPoint else { return }
            let dx = event.locationInWindow.x - downPoint.x, dy = downPoint.y - event.locationInWindow.y
            guard dragged || hypot(dx, dy) > 5 else { return }
            let firstDrag = !dragged
            dragged = true
            guard let rule = pressed.first(where: { $0.trigger == .drag }) else { return }
            if firstDrag {
                guard rule.action == .navigate, rule.motion.animation != .instant, let id = rule.destination,
                      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                      let target = playback?.page(containing: id)?.previewPage(id) else { activate(rule); return }
                stopTransition()
                motion = rule.motion; draggedPage = target
                if motion.animation == .smart || (motion.animation.directional && motion.matchLayers) {
                    morph = SmartTransition(from: art, to: target)
                }
            }
            guard draggedPage != nil else { return }
            let dir = motion.direction.vector
            let movement = motion.animation.directional ? dx*dir.width/max(1,bounds.width) + dy*dir.height/max(1,bounds.height)
                : max(abs(dx)/max(1,bounds.width), abs(dy)/max(1,bounds.height))
            dragFraction = min(1,max(0,movement)); needsDisplay = true
        }
        override func mouseUp(with event: NSEvent) {
            let candidates = hits(event)
            if draggedPage != nil, dragged, let rule = pressed.first(where: { $0.trigger == .drag }) {
                if dragFraction >= 0.35 { activate(rule) }
                else { startFraction = dragFraction; returning = true; startClock() }
            }
            else if let rule = candidates.first(where: { $0.trigger == .up }) { activate(rule) }
            else if !dragged, let tap = pressed.first(where: { $0.trigger == .tap && candidates.contains($0) }) { activate(tap) }
            else if !dragged, downPoint != nil, playback?.slideshow == true { playback?.stepSlide(1) }
            pressed = []; downPoint = nil
        }
    }
}

private struct PrototypeStage: View {
    @ObservedObject var player: PrototypePlayer
    var body: some View {
        Group {
            if player.slideshow { SlideShowStage(player: player) }
            else { prototype }
        }.overlay(alignment:.bottom) {
            if let error = player.runtimeError { Text(error).font(.callout).padding(12).background(.regularMaterial,in:RoundedRectangle(cornerRadius:8)).padding() }
        }.task(id: player.activeScreen) { await player.runDelays() }
    }
    private var prototype: some View {
        VStack(spacing: 0) {
            HStack {
                Button { player.back() } label: { Image(systemName: "chevron.left") }
                    .disabled(player.history.isEmpty).help("Previous screen")
                if player.frameID != nil {
                    FramePicker(title:"Frame",choices:FrameChoice.frames(in:[player.board]),
                        selection:Binding(get:{ player.frameID },set:{ if let id = $0 { player.go(id) } })).frame(maxWidth:240)
                }
                Spacer()
                Picker("Device", selection: $player.device) { ForEach(PreviewDevice.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden()
                if let frame = player.board.screens.first(where: { $0.id == player.frameID }),
                   [.phone,.tablet].contains(player.device.resolved(for: frame)) {
                    Button { player.rotated.toggle() } label: { Image(systemName: "rotate.right") }
                        .help("Rotate device").accessibilityLabel("Rotate device")
                }
                Toggle("System bars", isOn: $player.bars).controlSize(.small)
            }.padding(10)
            Divider()
            if let frame = player.board.screens.first(where: { $0.id == player.frameID }), let art = player.board.previewPage(frame.id) {
                PrototypeDeviceView(art: art, frame: frame, device: player.device.resolved(for: frame),
                                    rotated: player.rotated, bars: player.bars, compact: false, player: player)
                    .background { PrototypeKeys(player: player) }
            } else { ContentUnavailableView("No frame to present", systemImage: "rectangle.dashed") }
        }
    }
}

private struct BuildFrames: TimelineSchedule {
    let start: Date
    let duration: Double
    func entries(from date: Date, mode: Mode) -> AnySequence<Date> {
        let end = start.addingTimeInterval(duration)
        return AnySequence(sequence(first: date) { last in
            if last < start { return start }
            return last < end ? min(end, last.addingTimeInterval(1.0 / 60)) : nil
        })
    }
}

private struct SlidePlayback: View {
    @ObservedObject var player: PrototypePlayer
    var playMovies = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        if let timeline = player.timeline {
            GeometryReader { proxy in
                let size = timeline.art.rect.size
                let scale = min(proxy.size.width / size.width, proxy.size.height / size.height)
                TimelineView(BuildFrames(start: player.buildStart, duration: reduceMotion ? 0 : Double(timeline.duration(of: player.buildGroup))/1000)) { clock in
                    let elapsed = reduceMotion ? Double.greatestFiniteMagnitude : clock.date.timeIntervalSince(player.buildStart)*1000
                    PlaybackScreen(player: player, art: timeline.sample(group: player.buildGroup, elapsed: elapsed),
                                   fitted: size, screen: size, scale: scale, playMovies: playMovies)
                        .clipped()
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else { Spacer() }
    }
}

private struct AudienceStage: View {
    @ObservedObject var player: PrototypePlayer
    var body: some View {
        SlidePlayback(player: player)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .ignoresSafeArea()
            .background { PrototypeKeys(player: player) }
            .task(id: player.activeScreen) { await player.runDelays() }
    }
}

private struct SlideShowStage: View {
    @ObservedObject var player: PrototypePlayer
    var body: some View {
        VStack(spacing: 0) {
            SlidePlayback(player: player)
            if player.showsNotes, let notes = player.visibleSlides.first(where: { $0.id == player.frameID })?.speakerNotes,
               !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                SlideNotesPanel(notes: notes).id(player.frameID)
            }
            SlideControls(player: player)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(.black).preferredColorScheme(.dark)
        .background { PrototypeKeys(player: player) }
    }
}

private struct PresenterDisplay: View {
    @ObservedObject var player: PrototypePlayer

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                VStack(alignment: .leading, spacing: 18) {
                    let slide = player.visibleSlides.first { $0.id == player.frameID }
                    HStack(spacing: 20) {
                        SlidePlayback(player: player, playMovies: false)
                            .frame(width: min(geo.size.width * 0.28, 260),
                                   height: min(geo.size.height * 0.23, 150))
                            .background(.black, in: RoundedRectangle(cornerRadius: 6))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .allowsHitTesting(false)
                        Text(slide?.name ?? "").font(.title2.weight(.semibold))
                            .lineLimit(3)
                    }
                    Divider()
                    if player.showsNotes {
                        Label("Speaker notes", systemImage: "note.text")
                            .font(.headline).foregroundStyle(.secondary)
                        let notes = slide?.speakerNotes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        ScrollView {
                            Text(notes.isEmpty ? "No speaker notes for this slide." : notes)
                                .font(.system(size: min(36, max(24, geo.size.width / 40))))
                                .lineSpacing(8).textSelection(.enabled)
                                .frame(maxWidth: 1000, alignment: .leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.id(player.frameID)
                    }
                }
                .padding(24)
            }
            Divider()
            SlideControls(player: player)
        }
        .background(Color(white: 0.10))
        .preferredColorScheme(.dark)
        .background { PrototypeKeys(player: player) }
    }
}

private struct SlideControls: View {
    @ObservedObject var player: PrototypePlayer
    var body: some View {
        HStack(spacing: 18) {
            Button { player.stepSlide(-1) } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("Previous").disabled(player.slideOffset(-1) == nil && player.buildGroup == 0)
            if let index = player.visibleSlides.firstIndex(where: { $0.id == player.frameID }) {
                FramePicker(title:"Slide \(index + 1) of \(player.visibleSlides.count)",
                    choices:player.pages.flatMap { page in page.slides.filter(\.visible).map { FrameChoice(page:page,layer:$0) } },
                    selection:Binding(get:{ player.frameID },set:{ id in
                        if let slide = player.visibleSlides.first(where:{ $0.id == id }) {
                            player.go(slide.id,using:slide.slideTransition?.motion ?? PrototypeMotion())
                        }
                    })).frame(width:220)
            }
            Button { player.stepSlide(1) } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel("Next").disabled(player.slideOffset(1) == nil && player.buildGroup == player.timeline?.last)
            Divider().frame(height: 15)
            Button { player.toggleNotes() } label: { Label("Notes", systemImage: "note.text") }
                .foregroundStyle(player.showsNotes ? Color.accentColor : .primary)
                .help("Show or hide speaker notes (N)")
            Button { player.close() } label: { Label("End show", systemImage: "escape") }
        }.buttonStyle(.borderless).padding(.vertical, 9)
    }
}

struct InspectorDevicePreview: View, Equatable {
    let board: Artboard
    let frame: Layer
    let device: PreviewDevice
    let bars: Bool
    var body: some View {
        let resolved = device.resolved(for: frame)
        if let art = board.previewPage(frame.id) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Preview")
                    Spacer()
                    Text(resolved.rawValue)
                }.font(.caption).foregroundStyle(.secondary)
                PrototypeDeviceView(art: art, frame: frame, device: resolved, rotated: false,
                                    bars: bars, compact: true, player: nil)
                    .frame(maxWidth: .infinity).frame(height: 148)
                    .clipShape(RoundedRectangle(cornerRadius: 7)).allowsHitTesting(false)
                    .accessibilityLabel("Preview of \(frame.name) on \(resolved.rawValue)")
            }
        }
    }
}

private struct PlaybackScreen: View {
    @ObservedObject var player: PrototypePlayer
    let art: Artboard
    let fitted, screen: CGSize
    let scale: CGFloat
    var playMovies = true
    var body: some View {
        ZStack {
            PrototypeSurface(art: art, playMovies: playMovies, activate: player.activate, playback: player, outgoing: player.outgoing,
                    motion: player.motion, transitionID: player.transitionID)
                .frame(width: fitted.width*scale, height: fitted.height*scale)
            ForEach(player.overlays, id: \.self) { id in
                if let overlay = player.page(containing: id)?.previewPage(id) {
                    let ratio = min(fitted.width/art.width, min(screen.width/overlay.width, screen.height/overlay.height))
                    Color.black.opacity(0.35).contentShape(Rectangle()).onTapGesture {
                        player.activate(PrototypeInteraction(action: .close))
                    }
                    PrototypeSurface(art: overlay, playMovies: playMovies, activate: player.activate, playback: player)
                        .frame(width: overlay.width*ratio*scale, height: overlay.height*ratio*scale)
                        .transition(player.motion.overlayTransition)
                }
            }
        }.frame(width: screen.width*scale, height: screen.height*scale)
            .animation(player.motion.overlayAnimation, value: player.overlays)
    }
}

private struct PrototypeDeviceView: View {
    let art: Artboard
    let frame: Layer
    let device: PreviewDevice
    let rotated: Bool
    let bars: Bool
    let compact: Bool
    let player: PrototypePlayer?
    var body: some View {
        GeometryReader { geo in
            let shell = DeviceGeometry(device: device, frame: frame, rotated: rotated)
            let scale = min(max(1,geo.size.width-(compact ? 20 : 60))/shell.outer.width, max(1,geo.size.height-(compact ? 20 : 58))/shell.outer.height)
            let screen = shell.screen, fitted = shell.fit(art.rect.size)
            VStack(spacing: 0) {
                ZStack {
                    Color.black
                    if let player {
                        PlaybackScreen(player: player, art: art, fitted: fitted, screen: screen, scale: scale)
                    } else {
                        PrototypeSurface(art: art, playMovies: false, activate: { _ in })
                            .frame(width: fitted.width*scale, height: fitted.height*scale)
                    }
                }
                .frame(width: screen.width*scale, height: screen.height*scale)
                .overlay(alignment: .top) {
                    if device != .bare && bars {
                        HStack {
                            if device == .mac { Image(systemName:"apple.logo"); Text("Finder"); Spacer() }
                            Text(Date.now, style: .time).monospacedDigit()
                            if device != .mac { Spacer() }
                            Image(systemName:"wifi"); Image(systemName:"battery.100percent")
                        }.font(.system(size: (device == .mac ? 16 : 15)*scale,weight:.semibold))
                        .foregroundStyle(.white).shadow(radius:1)
                        .padding(.horizontal, (device == .phone ? (shell.landscape ? 58 : 36) : 20)*scale)
                        .frame(height: (device == .phone && !shell.landscape ? 56 : 28)*scale)
                        .background(.black.opacity(0.17)).allowsHitTesting(false)
                    }
                }
                .overlay(alignment: shell.landscape ? .leading : .top) {
                    if device == .phone && shell.legacy == false {
                        Capsule().fill(.black)
                            .frame(width: (shell.landscape ? shell.cutoutHeight : shell.cutoutWidth)*scale,height:(shell.landscape ? shell.cutoutWidth : shell.cutoutHeight)*scale)
                            .padding(shell.landscape ? .leading : .top, shell.cutoutOffset*scale).allowsHitTesting(false)
                    } else if device == .mac {
                        UnevenRoundedRectangle(bottomLeadingRadius:6*scale,bottomTrailingRadius:6*scale)
                            .fill(.black).frame(width:155*scale,height:26*scale).allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottom) { if bars && !shell.legacy && [.phone,.tablet].contains(device) {
                    Capsule().fill(.white).shadow(radius:1).frame(width:134*scale,height:5*scale).padding(.bottom,8*scale).allowsHitTesting(false)
                } }
                .clipShape(RoundedRectangle(cornerRadius: shell.radius*scale))
                .padding(shell.landscape ? .horizontal : .vertical, shell.extraBezel*scale)
                .padding(shell.rim*scale)
                .overlay(alignment:shell.landscape ? .trailing : .bottom) {
                    if shell.legacy {
                        Circle().strokeBorder(.gray,lineWidth:2*scale).frame(width:39*scale,height:39*scale)
                            .padding(shell.landscape ? .trailing : .bottom,10*scale).allowsHitTesting(false)
                    }
                }
                .background(RoundedRectangle(cornerRadius:(shell.radius+shell.rim)*scale).fill(.black))
                .overlay { if device != .bare { RoundedRectangle(cornerRadius:(shell.radius+shell.rim)*scale)
                    .strokeBorder(.linearGradient(colors:[.gray,.white.opacity(0.75),.gray],startPoint:.topLeading,endPoint:.bottomTrailing),lineWidth: max(1,2*scale)).allowsHitTesting(false) } }
                if device == .mac { Capsule().fill(.linearGradient(colors:[.white,.gray,.black],startPoint:.top,endPoint:.bottom))
                    .frame(width:shell.outer.width*scale,height:22*scale) }
            }.shadow(color:.black.opacity(0.4),radius:compact ? 3 : 12,y:compact ? 2 : 7).frame(maxWidth:.infinity,maxHeight:.infinity)
        }.background(Color(nsColor: NSColor(hex: "242328")))
    }
}

/// Hardware uses display points; art and chrome are scaled independently.
struct DeviceGeometry {
    let screen: CGSize
    let rim: CGFloat
    let radius: CGFloat
    let device: PreviewDevice
    let landscape: Bool
    let legacy: Bool
    let classicNotch: Bool
    var cutoutWidth: CGFloat { classicNotch ? 160 : 124 }
    var cutoutHeight: CGFloat { classicNotch ? 31 : 35 }
    var cutoutOffset: CGFloat { classicNotch ? -3 : 11 }
    var extraBezel: CGFloat { legacy ? 56 : 0 }
    init(device: PreviewDevice, frame: Layer, rotated: Bool) {
        self.device = device
        let name = frame.name.lowercased()
        let group = device == .phone ? 0 : device == .tablet ? 1 : 2
        let presets = FramePreset.categories[group].presets.filter { $0.name.hasPrefix(device == .phone ? "iPhone" : device == .tablet ? "iPad" : "MacBook") }
        let model = presets.first(where:{ name == $0.name.lowercased() }) ?? presets.first(where: {
            [CGFloat($0.width),CGFloat($0.height)].sorted() == [frame.width,frame.height].sorted()
        })
        let native = model.map { CGSize(width:$0.width,height:$0.height) }
        legacy = device == .phone && model?.name == "iPhone SE"
        classicNotch = device == .phone && ["iPhone 13 mini","iPhone 14"].contains(model?.name ?? "")
        let size: CGSize
        switch device {
        case .phone: size = native ?? CGSize(width:402,height:874); rim = 10; radius = legacy ? 1 : 58
        case .tablet: size = native ?? CGSize(width:820,height:1180); rim = 25; radius = 20
        case .mac: size = native ?? CGSize(width:1512,height:982); rim = 17; radius = 18
        default: size = frame.rect.size; rim = 0; radius = 0
        }
        landscape = [.phone,.tablet].contains(device) && ((frame.width > frame.height) != rotated)
        screen = landscape ? CGSize(width:size.height,height:size.width) : size
    }
    var outer: CGSize { CGSize(width:screen.width+2*rim+(landscape ? 2*extraBezel : 0)+(device == .mac ? 180 : 0),height:screen.height+2*rim+(landscape ? 0 : 2*extraBezel)+(device == .mac ? 22 : 0)) }
    func fit(_ art: CGSize) -> CGSize {
        let scale = min(screen.width/max(1,art.width),screen.height/max(1,art.height))
        return CGSize(width:art.width*scale,height:art.height*scale)
    }
}

private extension PrototypeMotion {
    var overlayTransition: AnyTransition {
        if !animation.directional { return .opacity }
        let edge: Edge = switch direction { case .left: .trailing; case .right: .leading; case .up: .bottom; case .down: .top }
        return .move(edge: edge)
    }
    var overlayAnimation: Animation? {
        guard animation != .instant, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return nil }
        let seconds = Double(duration) / 1000
        switch easing {
        case .linear: return .linear(duration: seconds)
        case .easeIn: return .easeIn(duration: seconds)
        case .easeOut: return .easeOut(duration: seconds)
        case .easeBoth: return .easeInOut(duration: seconds)
        case .spring: return .interpolatingSpring(mass: spring.mass, stiffness: spring.stiffness, damping: spring.damping)
        case .inBack: return .timingCurve(0.6,-0.28,0.735,0.045, duration: seconds)
        case .outBack: return .timingCurve(0.175,0.885,0.32,1.275, duration: seconds)
        case .bothBack: return .timingCurve(0.68,-0.55,0.265,1.55, duration: seconds)
        case .custom: return .timingCurve(curve.x1, curve.y1, curve.x2, curve.y2, duration: seconds)
        default: return .spring(duration: seconds, bounce: easing == .bouncy ? 0.5 : 0.15)
        }
    }
}

private struct PrototypeKeys: NSViewRepresentable {
    let player: PrototypePlayer
    func makeNSView(context: Context) -> KeyView { KeyView() }
    func updateNSView(_ view: KeyView, context: Context) { view.player = player }
    final class KeyView: NSView {
        weak var player: PrototypePlayer?
        private var monitor: Any?
        static func matches(_ key: String, event: NSEvent, character: String) -> Bool {
            let special: [UInt16: String] = [36: "enter", 76: "enter", 49: "space", 53: "escape", 48: "tab",
                                              123: "left", 124: "right", 125: "down", 126: "up", 51: "delete"]
            var parts: [String] = []
            if event.modifierFlags.contains(.control) { parts.append("ctrl") }
            if event.modifierFlags.contains(.option) { parts.append("option") }
            if event.modifierFlags.contains(.shift) { parts.append("shift") }
            parts.append(special[event.keyCode] ?? character.lowercased())
            return Set(parts) == Set(key.lowercased().components(separatedBy: "+").map { $0.trimmingCharacters(in: .whitespaces) })
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === window, let player else { return event }
                if player.slideshow, event.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty {
                    switch event.keyCode {
                    case 45: player.toggleNotes(); return nil
                    case 53: player.close(); return nil
                    case 49, 36, 124, 125, 121: player.stepSlide(1); return nil
                    case 123, 126, 116: player.stepSlide(-1); return nil
                    default: break
                    }
                }
                guard let id = player.activeScreen,
                      !event.modifierFlags.contains(.command), let key = event.charactersIgnoringModifiers,
                      let art = player.page(containing: id)?.previewPage(id),
                      let rule = art.scene.ordered.reversed().filter(\.visible).flatMap({ $0.layer.interactions })
                        .first(where: { $0.trigger == .key && Self.matches($0.key, event: event, character: key) }) else { return event }
                player.activate(rule); return nil
            }
        }
    }
}

private struct SlideNotesPanel: View {
    let notes: String

    private var content: some View {
        Text(notes).font(.system(size: 17)).lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Speaker notes", systemImage: "note.text")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ViewThatFits(in: .vertical) {
                content
                ScrollView { content }
            }.frame(maxHeight: 92)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
        .frame(maxWidth: 800).padding(.horizontal, 24).padding(.top, 6)
    }
}
