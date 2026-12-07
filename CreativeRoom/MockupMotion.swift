import AVFoundation
import SceneKit
import SwiftUI
import UniformTypeIdentifiers

struct MockupCameraKey: Codable, Equatable {
    var distance = 1.0
    var turn = 0.0
    var tilt = 0.0
    var roll = 0.0
    var pan = 0.0
    var lift = 0.0
    var lens = 70.0

    func interpolated(through middle: Self?, to end: Self, at t: Double) -> Self {
        func mix(_ key: KeyPath<Self, Double>) -> Double {
            let a = self[keyPath:key], b = end[keyPath:key]
            guard let middle else { return a + (b-a)*t }
            // Monotone Hermite interpolation passes through the middle key without
            // overshooting slider limits or stopping when motion continues in one direction.
            let m = middle[keyPath:key], left = m-a, right = b-m
            let slope = left*right > 0 ? 2*left*right/(left+right) : 0
            let first = t < 0.5
            let u = first ? 2*t : 2*t-1
            let from = first ? a : m, to = first ? m : b
            let enter = first ? left : slope, leave = first ? slope : right
            return from + (to-from)*u*u*(3-2*u) + enter*u*(1-u)*(1-u) - leave*u*u*(1-u)
        }
        return Self(distance:mix(\.distance), turn:mix(\.turn), tilt:mix(\.tilt), roll:mix(\.roll),
                    pan:mix(\.pan), lift:mix(\.lift), lens:mix(\.lens))
    }
}

struct MockupMotion: Codable, Equatable {
    var start: MockupCameraKey
    var middle: MockupCameraKey?
    var end: MockupCameraKey
    var duration = 3.0

    enum Move: String, CaseIterable { case orbit = "Orbit", push = "Push in", reveal = "Reveal" }

    init(_ move: Move, lens: Double) {
        start = MockupCameraKey(lens:lens)
        end = start
        switch move {
        case .orbit:
            start.turn = -28; end.turn = 28
            start.distance = 1.08; end.tilt = -5
        case .push:
            start.distance = 1.35; end.distance = 0.9
            start.tilt = 8; start.pan = -0.22
        case .reveal:
            start.turn = -68; start.roll = -8; start.distance = 1.18
            start.lift = -0.35
        }
    }

    func camera(at fraction: Double) -> MockupCameraKey {
        let t = min(1,max(0,fraction))
        // Quintic easing starts and lands with zero velocity and acceleration.
        return start.interpolated(through:middle,to:end, at:t*t*t*(10 + t*(-15 + 6*t)))
    }

    func apply(to scene: MockupScene, recipe: MockupRecipe, at fraction: Double) {
        let key = camera(at:fraction)
        var frame = recipe
        frame.yaw += key.turn; frame.pitch += key.tilt; frame.roll += key.roll
        frame.rendering.horizontal += key.pan; frame.rendering.vertical += key.lift
        frame.rendering.perspective = true; frame.rendering.focalLength = key.lens
        scene.pose(frame,cameraDistance:key.distance,framingLens:recipe.rendering.focalLength)
    }
}

private struct MotionViewport: NSViewRepresentable {
    let recipe: MockupRecipe
    let motion: MockupMotion
    let fraction: Double

    func makeCoordinator() -> MockupScene { MockupScene(recipe) }
    func makeNSView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = context.coordinator.scene
        view.pointOfView = context.coordinator.camera
        view.autoenablesDefaultLighting = false
        view.backgroundColor = .black
        view.antialiasingMode = .multisampling4X
        view.preferredFramesPerSecond = 60
        return view
    }
    func updateNSView(_ view: SCNView, context: Context) {
        motion.apply(to:context.coordinator,recipe:recipe,at:fraction)
        view.needsDisplay = true
    }
}

enum MockupMovie {
    static let fps = 60

    static func write(recipe: MockupRecipe, motion: MockupMotion, longEdge: Int = 1920, to url: URL,
                      progress: @escaping @Sendable (Double) async -> Void) async throws {
        guard let device = MTLCreateSystemDefaultDevice(), motion.duration.isFinite,
              (1...12).contains(motion.duration) else { throw MockupError.render }
        let scene = MockupScene(recipe,textureLimit:2048)
        guard !scene.modelLoadFailed else { throw MockupError.asset }
        let renderer = SCNRenderer(device:device,options:nil)
        renderer.scene = scene.scene; renderer.pointOfView = scene.camera
        guard renderer.prepare(scene.scene,shouldAbortBlock:{ Task.isCancelled }) else { throw MockupError.render }

        let size = recipe.aspect.size(longEdge:longEdge)
        let width = Int(size.width)/2*2, height = Int(size.height)/2*2
        let frames = Int((motion.duration * Double(fps)).rounded())
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(UUID()).mp4")
        let manager = FileManager.default
        defer { try? manager.removeItem(at:temporary) }
        let writer = try AVAssetWriter(url:temporary,fileType:.mp4)
        let input = AVAssetWriterInput(mediaType:.video,outputSettings:[
            AVVideoCodecKey:AVVideoCodecType.h264, AVVideoWidthKey:width, AVVideoHeightKey:height,
            AVVideoCompressionPropertiesKey:[AVVideoAverageBitRateKey:max(1_000_000,width*height*9),
                                              AVVideoExpectedSourceFrameRateKey:fps]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:[
            kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String:width,kCVPixelBufferHeightKey as String:height,
            kCVPixelBufferCGImageCompatibilityKey as String:true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String:true
        ])
        guard writer.canAdd(input) else { throw MockupError.render }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? MockupError.render }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime:.zero)
        guard let pool = adaptor.pixelBufferPool else { throw MockupError.render }
        let space = CGColorSpace(name:CGColorSpace.sRGB)!
        for index in 0..<frames {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? MockupError.render }
                try await Task.sleep(for:.milliseconds(3))
            }
            try autoreleasepool {
                motion.apply(to:scene,recipe:recipe,at:Double(index)/Double(frames-1))
                SCNTransaction.flush()
                let size = CGSize(width:width,height:height)
                let snapshot = renderer.snapshot(atTime:Double(index)/Double(fps),with:size,antialiasingMode:.multisampling4X)
                var buffer: CVPixelBuffer?
                guard let image = snapshot.cgImage(forProposedRect:nil,context:nil,hints:nil),
                      CVPixelBufferPoolCreatePixelBuffer(nil,pool,&buffer) == kCVReturnSuccess,
                      let buffer else { throw MockupError.render }
                guard CVPixelBufferLockBaseAddress(buffer,[]) == kCVReturnSuccess else { throw MockupError.render }
                do {
                    defer { CVPixelBufferUnlockBaseAddress(buffer,[]) }
                    guard let ctx = CGContext(data:CVPixelBufferGetBaseAddress(buffer),width:width,height:height,
                        bitsPerComponent:8,bytesPerRow:CVPixelBufferGetBytesPerRow(buffer),space:space,
                        bitmapInfo:CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
                    else { throw MockupError.render }
                    let rect = CGRect(origin:.zero,size:size)
                    ctx.setFillColor(CGColor(gray:0,alpha:1)); ctx.fill(rect); ctx.draw(image,in:rect)
                }
                let time = CMTime(value:Int64(index),timescale:Int32(fps))
                guard adaptor.append(buffer,withPresentationTime:time) else { throw writer.error ?? MockupError.render }
            }
            if index % 6 == 0 { await progress(Double(index+1)/Double(frames)) }
        }
        writer.endSession(atSourceTime:CMTime(value:Int64(frames),timescale:Int32(fps)))
        input.markAsFinished()
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else { throw writer.error ?? MockupError.render }
        if manager.fileExists(atPath:url.path) { _ = try manager.replaceItemAt(url,withItemAt:temporary) }
        else { try manager.moveItem(at:temporary,to:url) }
    }
}

struct MockupMotionPanel: View {
    let recipe: MockupRecipe
    let save: (MockupMotion) -> Void
    @State private var motion: MockupMotion
    private enum Keyframe: String {
        case start = "Start", middle = "Middle", end = "End"
        var position: Double {
            switch self { case .start: 0; case .middle: 0.5; case .end: 1 }
        }
    }
    @State private var editing = Keyframe.start
    @State private var playhead = 0.0
    @State private var playbackStart: Date?
    @State private var export: Task<Void,Never>?
    @State private var progress = 0.0
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(recipe: MockupRecipe, save: @escaping (MockupMotion) -> Void) {
        self.recipe = recipe; self.save = save
        _motion = State(initialValue:recipe.motion ?? MockupMotion(.orbit,lens:recipe.rendering.focalLength))
    }

    private func position(_ date: Date) -> Double {
        guard let playbackStart else { return playhead }
        return min(1,max(0,date.timeIntervalSince(playbackStart)/motion.duration))
    }
    private func slider(_ title: String, _ key: WritableKeyPath<MockupCameraKey,Double>,
                        range: ClosedRange<Double>, unit: String, decimals: Int = 0) -> some View {
        let value = Binding<Double>(get:{ motion.camera(at:editing.position)[keyPath:key] },set:{ v in
            playbackStart = nil; playhead = editing.position
            switch editing {
            case .start: motion.start[keyPath:key] = v
            case .middle: motion.middle?[keyPath:key] = v
            case .end: motion.end[keyPath:key] = v
            }
        })
        return VStack(spacing:3) {
            HStack { Text(title); Spacer(); Text(String(format:"%.*f",decimals,value.wrappedValue)+unit).monospacedDigit().foregroundStyle(.secondary) }
            Slider(value:value,in:range).accessibilityLabel(title)
        }
    }
    var body: some View {
        VStack(spacing:14) {
            HStack {
                Label("Animate mockup",systemImage:"film").font(.title3.bold())
                Spacer()
                Menu("Camera moves") {
                    ForEach(MockupMotion.Move.allCases,id:\.self) { move in
                        Button(move.rawValue) {
                            let duration = motion.duration
                            motion = MockupMotion(move,lens:recipe.rendering.focalLength); motion.duration = duration
                            playbackStart = nil; playhead = 0; editing = .start
                        }
                    }
                }.fixedSize().disabled(export != nil)
            }
            Divider()
            HStack(spacing:20) {
                TimelineView(.animation(minimumInterval:1/60,paused:playbackStart == nil)) { tick in
                    let fraction = position(tick.date)
                    VStack {
                        MotionViewport(recipe:recipe,motion:motion,fraction:fraction)
                            .aspectRatio(recipe.aspect.ratio,contentMode:.fit)
                            .clipShape(RoundedRectangle(cornerRadius:8))
                            .frame(maxWidth:.infinity,maxHeight:.infinity)
                        HStack {
                            Button {
                                if playbackStart != nil { playhead = position(.now); playbackStart = nil }
                                else { playbackStart = Date().addingTimeInterval(-(playhead >= 1 ? 0 : playhead)*motion.duration) }
                            } label: { Image(systemName:playbackStart == nil ? "play.fill" : "pause.fill") }
                            .accessibilityLabel(playbackStart == nil ? "Play" : "Pause")
                            Slider(value:Binding(get:{ fraction },set:{ playbackStart = nil; playhead = $0 }),in:0...1)
                                .accessibilityLabel("Playback position")
                            Text(String(format:"%.1f s",fraction*motion.duration)).monospacedDigit()
                        }
                    }.onChange(of:fraction) { _,v in if v >= 1 && playbackStart != nil { playhead = 1; playbackStart = nil } }
                }
                Divider()
                VStack(spacing:10) {
                    HStack(spacing:6) {
                        Picker("Keyframe",selection:$editing) {
                            Text("Start").tag(Keyframe.start)
                            if motion.middle != nil { Text("Middle").tag(Keyframe.middle) }
                            Text("End").tag(Keyframe.end)
                        }.pickerStyle(.segmented).labelsHidden()
                            .onChange(of:editing) { _,key in playbackStart = nil; playhead = key.position }
                        if motion.middle == nil {
                            Button { motion.middle = motion.camera(at:0.5); editing = .middle } label: {
                                Image(systemName:"plus")
                            }.help("Add middle keyframe").accessibilityLabel("Add middle keyframe")
                        } else if editing == .middle {
                            Button { editing = .start; motion.middle = nil } label: {
                                Image(systemName:"minus")
                            }.help("Remove middle keyframe").accessibilityLabel("Remove middle keyframe")
                        }
                    }
                    slider("Camera distance",\.distance,range:0.65...1.8,unit:"×",decimals:2)
                    slider("Focal length",\.lens,range:24...135,unit:" mm")
                    slider("Turn",\.turn,range:-180...180,unit:"°")
                    slider("Tilt",\.tilt,range:-90...90,unit:"°")
                    slider("Roll",\.roll,range:-90...90,unit:"°")
                    slider("Horizontal",\.pan,range:-2...2,unit:"",decimals:2)
                    slider("Vertical",\.lift,range:-2...2,unit:"",decimals:2)
                }.frame(width:195).font(.caption)
            }.disabled(export != nil)
            Divider()
            HStack {
                if export != nil {
                    ProgressView(value:progress).frame(width:120)
                    Text(progress,format:.percent.precision(.fractionLength(0)))
                    Button("Cancel export") { export?.cancel() }
                } else {
                    Picker("Duration",selection:$motion.duration) {
                        ForEach([1.0,2,3,4,5,6,8,10,12],id:\.self) { Text("\(Int($0)) s").tag($0) }
                    }.fixedSize().onChange(of:motion.duration) { _,_ in playbackStart = nil }
                    if recipe.transparent { Text("MP4 background: black").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Done") { dismiss() }
                    Button("Export MP4 · 60 fps…") { exportMovie() }.buttonStyle(.borderedProminent)
                }
            }
        }.padding(20).frame(width:780,height:510)
            .modifier(StudioAppearance())
            .interactiveDismissDisabled(export != nil)
            .onDisappear { export?.cancel(); save(motion) }
            .alert("Movie export failed",isPresented:Binding(get:{ error != nil },set:{ if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
    }
    private func exportMovie() {
        playbackStart = nil
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]; panel.nameFieldStringValue = "\(recipe.device.rawValue) motion.mp4"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        progress = 0
        let recipe = recipe, motion = motion
        let update: @MainActor @Sendable (Double) -> Void = { progress = $0 }
        let worker = Task.detached(priority:.userInitiated) {
            try await MockupMovie.write(recipe:recipe,motion:motion,to:url) { value in await update(value) }
        }
        export = Task { @MainActor in
            defer { export = nil }
            do { try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() } }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
