import SwiftUI
import UniformTypeIdentifiers

@MainActor final class MockupStudioState: ObservableObject {
    @Published var recipe: MockupRecipe
    @Published var studio: MockupScene
    @Published var thumbnails: [String:NSImage] = [:]
    @Published var busy = false
    @Published var error: String?
    @Published var activeScreen = 0
    private var renderedRecipe: MockupRecipe
    private var thumbnailGeneration = 0
    private static let thumbnailQueue = DispatchQueue(label:"CreativeRoom.mockup-thumbnails",qos:.utility)
    private static var thumbnailCache: [String:[String:NSImage]] = [:]
    init(recipe:MockupRecipe) {
        self.recipe = recipe; renderedRecipe = recipe; studio = MockupScene(recipe)
    }
    func update() {
        // Orbiting never rebuilds geometry or decodes screen textures.
        var structural = recipe
        structural.pitch = renderedRecipe.pitch; structural.yaw = renderedRecipe.yaw
        structural.roll = renderedRecipe.roll; structural.zoom = renderedRecipe.zoom
        structural.motion = renderedRecipe.motion
        structural.outputLongEdge = renderedRecipe.outputLongEdge
        if recipe.photoScene == nil {
            structural.backdrop = renderedRecipe.backdrop
            structural.backgroundPaint = renderedRecipe.backgroundPaint
            structural.customBackgroundColor = renderedRecipe.customBackgroundColor
            structural.backgroundImage = renderedRecipe.backgroundImage
            structural.renderSettings = renderedRecipe.renderSettings
            structural.light = renderedRecipe.light; structural.glare = renderedRecipe.glare
        }
        if structural != renderedRecipe { studio = MockupScene(recipe) }
        else { studio.updateRendering(recipe) }
        renderedRecipe = recipe
        activeScreen = min(activeScreen,recipe.screenCount-1)
    }
    func thumbnailsForDevice() async {
        thumbnailGeneration += 1
        let generation = thumbnailGeneration, device = recipe.device, finish = recipe.finish
        let key = device.rawValue + finish.rawValue
        if let cached = Self.thumbnailCache[key] { thumbnails = cached; return }
        thumbnails = [:]
        // GPU snapshots run on a serial worker, never inside an AppKit input turn.
        let studioJobs = MockupPreset.catalog(for:device).map { preset in
            var sample = MockupRecipe(); sample.device = device; sample.finish = finish; sample.use(preset)
            sample.aspect = .square
            return (preset.id,sample)
        }
        for (id,sample) in studioJobs {
            guard generation == thumbnailGeneration, !Task.isCancelled else { return }
            let data: Data? = await withCheckedContinuation { continuation in
                Self.thumbnailQueue.async {
                    let data = autoreleasepool { try? MockupScene(sample,textureLimit:384).png(longEdge:256) }
                    continuation.resume(returning:data)
                }
            }
            guard generation == thumbnailGeneration, !Task.isCancelled else { return }
            if let data, let image = NSImage(data:data) { thumbnails[id] = image }
        }
        if Self.thumbnailCache.count >= 12 { Self.thumbnailCache.removeAll() }
        Self.thumbnailCache[key] = thumbnails
    }

    func capture(_ layer:Layer,in page:Artboard) {
        do { recipe.setScreen(try MockupRecipe.capture(layer,in:page),source:layer.id,at:activeScreen) }
        catch { self.error = error.localizedDescription }
    }
    func importImage(background:Bool = false) {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.png,.jpeg,.heic,.tiff]; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let layer = try MediaImport.imageLayer(url)
            guard let image = layer.paint?.imageData else { throw CocoaError(.fileReadCorruptFile) }
            if background { recipe.backgroundImage = image; recipe.transparent = false }
            else { recipe.setScreen(image,source:nil,at:activeScreen) }
        } catch { self.error = error.localizedDescription }
    }
    func render(longEdge:Int,completion:@escaping(Data)->Void) {
        guard !busy else { return }; busy = true
        Task { @MainActor in
            // Give the progress indicator a frame before the GPU export.
            try? await Task.sleep(for:.milliseconds(50))
            do {
                let bytes = try MockupScene(recipe,textureLimit:4096).png(longEdge:longEdge)
                busy = false; completion(bytes)
            } catch { busy = false; self.error = error.localizedDescription }
        }
    }
}

struct MockupStudio: View {
    let page: Artboard
    let selection: Set<UUID>
    let replacing: Bool
    let apply: (MockupRecipe,Data)->Void
    @StateObject private var state: MockupStudioState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(StudioTheme.preference) private var theme = StudioTheme.device
    @State private var query = ""
    
    @State private var selectedPreset = "front"
    @State private var showCredits = false
    @State private var showMotion = false
    @State private var copied = false
    @State private var showFrames = false
    @State private var showDeviceColor = false
    @State private var showBackgroundColor = false
    @State private var screenAnchors: [MockupScreenAnchor] = []
    @State private var screenPicker: Int?
    private let retiredModel: String?
    private var accent: Color { theme.accent ?? Color(nsColor:NSColor(hex:colorScheme == .dark ? "A78BFA" : "7955E5")) }
    init(page:Artboard,selection:Set<UUID>,recipe:MockupRecipe?,apply:@escaping(MockupRecipe,Data)->Void) {
        self.page = page; self.selection = selection; replacing = recipe != nil; self.apply = apply
        var initial = recipe ?? MockupRecipe()
        initial.migrateScreenLayout()
        retiredModel = initial.device.isDetailed ? nil : initial.device.rawValue
        initial.device = initial.device.detailedDevice
        if !initial.device.finishes.contains(initial.finish) { initial.finish = initial.device.defaultFinish }
        if recipe == nil, let layer = page.layers.first(where:{ selection.contains($0.id) }),
           let bytes = try? MockupRecipe.capture(layer,in:page) { initial.setScreen(bytes,source:layer.id,at:0) }
        _state = StateObject(wrappedValue:MockupStudioState(recipe:initial))
        _selectedPreset = State(initialValue:initial.presetID ?? "front")
    }
    private func paletteButton(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action:action) {
            Circle().fill(.white)
                .overlay { Image(systemName:"paintpalette").font(.system(size:13)).foregroundStyle(.black) }
                .overlay(Circle().stroke(.black.opacity(0.12),lineWidth:0.5))
                .frame(width:25,height:25).padding(3)
                .overlay(Circle().stroke(selected ? accent : .clear,lineWidth:2))
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
    private var sourceID: UUID? {
        state.recipe.sourceIDs.indices.contains(state.activeScreen) ? state.recipe.sourceIDs[state.activeScreen] : nil
    }
    private var frameChoices: [FrameChoice] {
        let selected = page.layers.filter { selection.contains($0.id) && $0.mockup == nil && !frames.contains($0) }
        return (selected + frames).map { FrameChoice(page:page,layer:$0) }
    }
    private var frames: [Layer] { page.layers.filter { $0.kind == .frame && $0.isGroup != true } }
    private var presets: [MockupPreset] { MockupPreset.catalog(for:state.recipe.device).filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) } }
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                Image(systemName:"cube.transparent").font(.system(size:23)).foregroundStyle(accent)
                Text("Mockup Studio").font(.system(size:19,weight:.semibold))
                Spacer()
                Button { dismiss() } label: { Image(systemName:"xmark").frame(width:28,height:28) }.buttonStyle(.plain).help("Close mockup studio").disabled(state.busy)
            }.padding(20)
                .overlay(alignment:.trailing) {
                    GeometryReader { geometry in
                        MockupHeaderBanner()
                            .frame(width:min(360,geometry.size.width*0.36),height:92)
                            .position(x:geometry.size.width-180-min(360,geometry.size.width*0.36)/2,y:60)
                    }
                }.clipped()
            Divider()
            HStack(spacing:0) {
                gallery.frame(width:222).background(theme.sidebar).disabled(state.busy)
                Divider()
                preview.frame(maxWidth:.infinity,maxHeight:.infinity)
                Divider()
                controls.frame(width:232).background(theme.sidebar).disabled(state.busy)
            }
            Divider()
            HStack {
                HStack(spacing:12) {
                    if state.recipe.photoScene == nil {
                        Label("Drag to rotate",systemImage:"hand.draw")
                        Label("Pinch or scroll to zoom",systemImage:"arrow.up.left.and.arrow.down.right")
                    } else {
                        Label("Photo scene · Replace the screen",systemImage:"photo")
                    }
                }.font(.caption).foregroundStyle(.secondary)
                Spacer()
                Picker("Resolution",selection:Binding(get:{state.recipe.exportLongEdge},set:{state.recipe.outputLongEdge = $0})) {
                    Text("2K").tag(2048); Text("4K").tag(4096); Text("6K").tag(6144)
                }.labelsHidden().frame(width:76).help("Export resolution")
                Button(action:copyMockup) {
                    Label(copied ? "Copied!" : "Copy to clipboard",systemImage:copied ? "checkmark" : "doc.on.doc")
                        .labelStyle(.iconOnly)
                        .frame(width:20)
                }.disabled(state.busy).help(copied ? "Copied!" : "Copy to clipboard at the selected resolution")
                Button("Export PNG…",action:export).disabled(state.busy)
                Button(replacing ? "Update mockup" : "Insert into canvas") {
                    let recipe = state.recipe
                    state.render(longEdge:state.recipe.exportLongEdge) { data in apply(recipe,data); dismiss() }
                }.buttonStyle(.borderedProminent).tint(theme.accent ?? Color(nsColor:NSColor(hex:"7955E5"))).disabled(state.busy)
            }.padding(16)
        }
        .frame(width:1080,height:720)
        .modifier(StudioAppearance())
        .interactiveDismissDisabled(state.busy)
        .onChange(of:state.recipe) { copied = false; state.update() }
        .task(id:copied) {
            guard copied else { return }
            do { try await Task.sleep(for:.seconds(2)) } catch { return }
            copied = false
        }
        .task(id:state.recipe.device.rawValue+state.recipe.finish.rawValue) { await state.thumbnailsForDevice() }
        .alert("Mockup Studio",isPresented:Binding(get:{state.error != nil},set:{ if !$0 { state.error = nil } })) { Button("OK") {} } message: { Text(state.error ?? "") }
    }
    private func selectDevice(_ device: MockupDevice) {
        var recipe = state.recipe
        guard recipe.device != device else { return }
        let previous = recipe.device
        if recipe.photoScene != nil { recipe.use(MockupPreset.all[0]); selectedPreset = recipe.presetID ?? "front" }
        recipe.device = device
        recipe.finish = device.defaultFinish
        recipe.customDeviceColor = nil
        recipe.devicePaint = nil
        if let preset = MockupPreset.named(selectedPreset), !preset.arrangement.hasSet {
            let old = preset.pose(for:previous), next = preset.pose(for:device)
            recipe.pitch = Layer.normalizedAngle(recipe.pitch + next.pitch - old.pitch)
            recipe.yaw = Layer.normalizedAngle(recipe.yaw + next.yaw - old.yaw)
            recipe.roll = Layer.normalizedAngle(recipe.roll + next.roll - old.roll)
        } else {
            let oldSets = MockupSignatureSet.collection(for:previous)
            let slot = oldSets.firstIndex { $0.rawValue == selectedPreset } ?? 0
            let sets = MockupSignatureSet.collection(for:device)
            let preset = sets[min(slot,sets.count-1)].preset
            recipe.use(preset)
            selectedPreset = preset.id
        }
        state.recipe = recipe
    }
    private func presetCard(_ preset: MockupPreset) -> some View {
        Button {
            selectedPreset = preset.id; state.recipe.use(preset)
        } label: {
            VStack(alignment:.leading,spacing:6) {
                Group {
                    if let image = state.thumbnails[preset.id] {
                        Image(nsImage:image).renderingMode(.original).resizable().scaledToFill()
                    } else {
                        RoundedRectangle(cornerRadius:8).fill(.primary.opacity(0.05))
                            .overlay { ProgressView().controlSize(.small) }
                    }
                }.aspectRatio(1,contentMode:.fit)
                    .clipShape(RoundedRectangle(cornerRadius:8))
                    .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(state.recipe.photoScene == nil && selectedPreset == preset.id ? accent : .clear,lineWidth:2))
                Text(preset.name).font(.system(size:11,weight:.medium)).lineLimit(2).frame(height:30,alignment:.topLeading)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).help(preset.name)
    }

    private var gallery: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Scenes").font(.headline)
            TextField("Search scenes",text:$query).textFieldStyle(.roundedBorder)
            Picker("Device",selection:Binding(get:{state.recipe.device}, set:selectDevice)) {
                Section("Phones") { ForEach(MockupDevice.allCases.filter { $0.symbol == "iphone" }) { Text($0.rawValue).tag($0) } }
                Section("iPad") { ForEach(MockupDevice.allCases.filter { $0.symbol == "ipad" }) { Text($0.rawValue).tag($0) } }
                Section("MacBook") { ForEach(MockupDevice.allCases.filter(\.isLaptop)) { Text($0.rawValue).tag($0) } }
                Section("Desktop") { ForEach(MockupDevice.allCases.filter(\.isDesktop)) { Text($0.rawValue).tag($0) } }
            }.labelsHidden()
            ScrollView {
                LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:14) {
                    ForEach(presets) { preset in presetCard(preset) }
                }.padding(2)
                if presets.isEmpty { Text("No matching scenes").foregroundStyle(.secondary).padding(.top,30) }
            }
            Button("Models & materials") { showCredits = true }
                .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                .popover(isPresented:$showCredits) {
                    ScrollView { VStack(alignment:.leading,spacing:12) {
                        Text("Device models").font(.headline)
                        ForEach(MockupDevice.allCases) { device in
                            Link("\(device.rawValue) · \(device.author)",destination:device.source)
                        }
                        Divider()
                        Text("Materials").font(.headline)
                        if let photo = state.recipe.photoScene {
                            if let info = photo.info, let url = URL(string:info.source) {
                                Link("\(photo.title) · \(info.author) · \(info.license)",destination:url)
                            }
                        }
                        Link("Mineral plaster · Charlotte Baglioni / Poly Haven · CC0",destination:URL(string:"https://polyhaven.com/a/plaster_stone_wall_01")!)
                        Link("Linen · colormass & Rico Cilliers / Poly Haven · CC0",destination:URL(string:"https://polyhaven.com/a/rough_linen")!)
                        Link("Scanned stone · Rico Cilliers / Poly Haven · CC0",destination:URL(string:"https://polyhaven.com/a/boulder_01")!)
                        Link("Creative Commons Attribution 4.0",destination:URL(string:"https://creativecommons.org/licenses/by/4.0/")!)
                        Text("Artist-created models of real devices. Converted to USDZ; screen UVs and materials adapted for CreativeRoom.").font(.caption)
                        Button("Copy credit") {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(state.recipe.photoScene?.credit ?? state.recipe.device.credit,forType:.string)
                        }
                    } }.padding(20).frame(width:400,height:460)
                }
        }.padding(16)
    }
    private var preview: some View {
        VStack(spacing:16) {
            HStack {
                Label(state.recipe.photoScene?.title ?? state.recipe.device.rawValue,systemImage:state.recipe.photoScene == nil ? state.recipe.device.symbol : "photo").font(.system(size:13,weight:.medium))
                Spacer()
                if state.recipe.photoScene == nil {
                    Button { showMotion = true } label: { Label("Animate…", systemImage:"film") }
                        .disabled(state.busy || state.studio.modelLoadFailed)
                        .sheet(isPresented:$showMotion) {
                            MockupMotionPanel(recipe:state.recipe) { state.recipe.motion = $0 }
                        }
                }
                Picker("Canvas ratio",selection:$state.recipe.aspect) {
                    ForEach(MockupAspect.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width:76)
            }
            GeometryReader { geometry in
                let ratio = state.recipe.aspect.ratio
                let width = min(geometry.size.width,geometry.size.height*ratio)
                ZStack {
                    if state.recipe.transparent && state.recipe.photoScene == nil {
                        MockupTransparencyGrid()
                    } else {
                        Rectangle().fill(Color(nsColor:.controlBackgroundColor))
                    }
                    MockupViewport(studio:state.studio,turn:{ dy,dx in
                        state.recipe.pitch = min(180,max(-180,state.recipe.pitch+dy))
                        state.recipe.yaw = Layer.normalizedAngle(state.recipe.yaw+dx)
                    },zoom:{ delta in state.recipe.zoom = min(1.6,max(0.55,state.recipe.zoom+delta)) },anchors:{ screenAnchors = $0 }).allowsHitTesting(!state.busy && state.recipe.photoScene == nil)
                    ForEach(screenAnchors) { anchor in
                        if state.recipe.screen(anchor.id) == nil && !state.busy {
                            Button {
                                state.activeScreen = anchor.id; screenPicker = anchor.id
                            } label: {
                                Image(systemName:"plus").font(.system(size:19,weight:.regular))
                                    .foregroundStyle(.black).frame(width:38,height:38)
                                    .background(.white,in:Circle())
                                    .overlay(Circle().stroke(.black.opacity(0.08),lineWidth:1))
                                    .shadow(color:.black.opacity(0.18),radius:8,y:2)
                                    .contentShape(Circle())
                            }.buttonStyle(.plain)
                                .help("Add " + state.recipe.screenName(anchor.id).lowercased())
                                .accessibilityLabel("Add " + state.recipe.screenName(anchor.id).lowercased())
                                .popover(isPresented:Binding(get:{screenPicker == anchor.id},set:{if !$0 {screenPicker = nil}})) {
                                    FramePickerPanel(title:state.recipe.screenName(anchor.id),choices:frameChoices,
                                        selection:sourceID,upload:{ screenPicker = nil; state.importImage() }) { choice in
                                        state.capture(choice.layer,in:choice.page); screenPicker = nil
                                    }
                                }
                                .position(x:anchor.point.x*width,y:anchor.point.y*width/ratio)
                        }
                    }
                    if state.busy { Color.black.opacity(0.45); ProgressView("Rendering…").padding(24).background(.regularMaterial,in:RoundedRectangle(cornerRadius:12)) }
                }.frame(width:width,height:width/ratio).clipShape(RoundedRectangle(cornerRadius:12))
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            HStack(spacing:8) {
                ScrollView(.horizontal,showsIndicators:false) { HStack(spacing:6) {
                ForEach(0..<state.recipe.screenCount,id:\.self) { index in
                    Button { state.activeScreen = index } label: {
                        HStack(spacing:6) {
                            Image(systemName:"rectangle.portrait")
                            Text(state.recipe.screenName(index)).font(.system(size:12)).fixedSize()
                        }.padding(.horizontal,14).padding(.vertical,9)
                            .background(state.activeScreen == index ? accent.opacity(0.18) : .primary.opacity(0.04),in:Capsule())
                            .foregroundStyle(state.activeScreen == index ? accent : .secondary)
                    }.buttonStyle(.plain)
                }
                } }.fixedSize(horizontal:false,vertical:true)
                Button("Reset view") { if let preset = MockupPreset.named(selectedPreset) {
                    let pose = preset.pose(for:state.recipe.device)
                    state.recipe.pitch = pose.pitch; state.recipe.yaw = pose.yaw; state.recipe.roll = pose.roll
                    state.recipe.zoom = 1
                } }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }.padding(20)
    }
    private var controls: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                if let retiredModel {
                    Text("\(retiredModel) used a retired placeholder. Choose a detailed model below to update this mockup.").font(.caption).foregroundStyle(.secondary)
                }
                section(state.recipe.screenName(state.activeScreen)) {
                    Button { showFrames = true } label: { Label("Choose frame",systemImage:"square.dashed") }
                        .popover(isPresented:$showFrames,arrowEdge:.leading) {
                            FramePickerPanel(title:"Choose frame",choices:frameChoices,selection:sourceID) { choice in
                                state.capture(choice.layer,in:choice.page); showFrames = false
                            }
                        }
                    Button("Upload screen…") { state.importImage() }.frame(maxWidth:.infinity,alignment:.leading)
                    if state.recipe.sourceIDs.indices.contains(state.activeScreen), let id = state.recipe.sourceIDs[state.activeScreen], let layer = page.layers.first(where:{$0.id == id}) {
                        HStack { Text(layer.name).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                            Spacer(); Button { state.capture(layer,in:page) } label:{ Image(systemName:"arrow.clockwise") }.help("Refresh frame") }
                    }
                    HStack {
                        Button("Violet preset") { setWallpaper(0) }
                        Button("Mint preset") { setWallpaper(1) }
                    }.controlSize(.small)
                    Toggle("Fit entire screen",isOn:$state.recipe.fitScreen).font(.caption)
                }
                if state.recipe.photoScene == nil {
                section("Device") {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:31,maximum:36))],spacing:6) {
                        paletteButton("Custom device color",selected:state.recipe.hasCustomDevicePaint) { showDeviceColor = true }
                            .popover(isPresented:$showDeviceColor,arrowEdge:.leading) {
                                PaintPanel(label:"Device fill",paint:state.recipe.deviceFill,solidOnly:false) { paint in
                                    state.recipe.devicePaint = paint; state.recipe.customDeviceColor = nil
                                }
                            }
                        ForEach(state.recipe.device.finishes,id:\.self) { finish in
                            Button { state.recipe.finish = finish; state.recipe.customDeviceColor = nil; state.recipe.devicePaint = nil } label: {
                                Circle().fill(Color(nsColor:NSColor(hex:finish.hex)))
                                    .frame(width:25,height:25)
                                    .padding(3).overlay(Circle().stroke(!state.recipe.hasCustomDevicePaint && state.recipe.finish == finish ? accent : .clear,lineWidth:2))
                            }.buttonStyle(.plain).help(finish.rawValue).accessibilityLabel(finish.rawValue)
                        }
                    }
                    Text(state.recipe.hasCustomDevicePaint ? "Custom · \(state.recipe.deviceFill.kind.rawValue)" : state.recipe.finish.rawValue).font(.caption).foregroundStyle(.secondary)
                    angle("Tilt",value:$state.recipe.pitch,range:-180...180)
                    angle("Turn",value:$state.recipe.yaw,range:-180...180)
                    angle("Roll",value:$state.recipe.roll,range:-180...180)
                    slider("Zoom",value:$state.recipe.zoom,range:0.55...1.6)
                }
                section("Studio") {
                    HStack(spacing:8) {
                        paletteButton("Custom background color",selected:state.recipe.hasCustomBackgroundPaint) { showBackgroundColor = true }
                            .popover(isPresented:$showBackgroundColor,arrowEdge:.leading) {
                                PaintPanel(label:"Background fill",paint:state.recipe.backgroundFill,solidOnly:false) { paint in
                                    state.recipe.backgroundPaint = paint; state.recipe.customBackgroundColor = nil
                                    state.recipe.backgroundImage = nil; state.recipe.transparent = false
                                }
                            }
                        ForEach(MockupBackdrop.allCases.filter { $0 != .dusk },id:\.self) { backdrop in
                            Button { state.recipe.backdrop = backdrop; state.recipe.backgroundImage = nil; state.recipe.customBackgroundColor = nil; state.recipe.backgroundPaint = nil; state.recipe.transparent = false } label: {
                                Circle().fill(Color(nsColor:NSColor(hex:backdrop.colors[1]))).frame(width:24,height:24)
                                    .overlay(Circle().stroke(!state.recipe.hasCustomBackgroundPaint && state.recipe.backdrop == backdrop ? accent : .clear,lineWidth:2))
                            }.buttonStyle(.plain).help(backdrop.rawValue)
                        }
                    }
                    Toggle("Transparent background",isOn:$state.recipe.transparent).font(.caption)
                }
                section("Lighting · HDR studio") {
                    slider("Environment",value:$state.recipe.rendering.environment,range:0...2)
                    angle("Environment rotation",value:$state.recipe.rendering.environmentRotation,range:-180...180)
                    slider("Key softbox",value:$state.recipe.rendering.key,range:0...2)
                    slider("Fill softbox",value:$state.recipe.rendering.fill,range:0...2)
                    slider("Rim light",value:$state.recipe.rendering.rim,range:0...2)
                    slider("Master intensity",value:$state.recipe.light,range:0.3...2)
                    slider("Screen reflection",value:$state.recipe.glare,range:0...0.5)
                }
                section("Camera") {
                    Toggle("Perspective",isOn:$state.recipe.rendering.perspective).font(.caption)
                    if state.recipe.rendering.perspective { slider("Focal length",value:$state.recipe.rendering.focalLength,range:35...120) }
                    slider("Horizontal position",value:$state.recipe.rendering.horizontal,range:-3...3)
                    slider("Vertical position",value:$state.recipe.rendering.vertical,range:-3...3)
                }
                }
                section("Finish image") {
                    slider("Exposure",value:$state.recipe.rendering.exposure,range:-2...2)
                    slider("Contrast",value:$state.recipe.rendering.contrast,range:-0.5...1)
                    slider("Saturation",value:$state.recipe.rendering.saturation,range:0...2)
                    slider("Vignette",value:$state.recipe.rendering.vignette,range:0...1)
                    Button(state.recipe.photoScene == nil ? "Reset lighting & camera" : "Reset adjustments") { state.recipe.renderSettings = nil; state.recipe.light = 1; state.recipe.glare = 0 }
                }
            }.padding(16)
        }
    }
    private func section<C:View>(_ title:String,@ViewBuilder content:()->C) -> some View {
        VStack(alignment:.leading,spacing:10) { Text(title).font(.system(size:12,weight:.semibold)).foregroundStyle(.secondary); content() }
    }
    private func angle(_ title:String,value:Binding<Double>,range:ClosedRange<Double>) -> some View {
        VStack(spacing:4) { HStack { Text(title); Spacer(); Text("\(Int(value.wrappedValue))°").monospacedDigit().foregroundStyle(.secondary) }.font(.caption)
            Slider(value:value,in:range).controlSize(.small) }
    }
    private func slider(_ title:String,value:Binding<Double>,range:ClosedRange<Double>) -> some View {
        VStack(alignment:.leading,spacing:4) { Text(title).font(.caption); Slider(value:value,in:range).controlSize(.small) }
    }
    private func setWallpaper(_ index:Int) {
        guard let tiff = MockupScene.wallpaper(index,size:state.recipe.photoScene?.screenSize ?? state.recipe.device.screenSize).tiffRepresentation, let png = NSBitmapImageRep(data:tiff)?.representation(using:.png,properties:[:]) else { return }
        state.recipe.setScreen(png,source:nil,at:state.activeScreen)
    }
    private func copyMockup() {
        copied = false
        state.render(longEdge:state.recipe.exportLongEdge) { bytes in
            let item = NSPasteboardItem()
            item.setData(bytes,forType:.png)
            // Offer TIFF as well for native apps that do not read PNG pasteboard data.
            if let tiff = NSBitmapImageRep(data:bytes)?.tiffRepresentation {
                item.setData(tiff,forType:.tiff)
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            if pasteboard.writeObjects([item]) { copied = true }
            else { state.error = "Couldn’t copy the mockup to the clipboard." }
        }
    }
    private func export() {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "\(state.recipe.photoScene?.title ?? state.recipe.device.rawValue) Mockup.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        state.render(longEdge:state.recipe.exportLongEdge) { bytes in
            do { try bytes.write(to:url,options:.atomic) } catch { state.error = error.localizedDescription }
        }
    }
}


/// Editor-only transparency guide; never included in the scene or exported PNG.
private struct MockupTransparencyGrid: View {
    @AppStorage(StudioTheme.preference) private var theme = StudioTheme.device
    var body: some View {
        Canvas { context, size in
            let cell: CGFloat = 12
            context.fill(Path(CGRect(origin:.zero,size:size)),with:.color(theme.background))
            var checks = Path()
            for row in 0...Int(size.height/cell) {
                for column in 0...Int(size.width/cell) where (row+column).isMultiple(of:2) {
                    checks.addRect(CGRect(x:CGFloat(column)*cell,y:CGFloat(row)*cell,width:cell,height:cell))
                }
            }
            context.fill(checks,with:.color(.primary.opacity(0.045)))
            var lines = Path()
            for x in stride(from:CGFloat(0),through:size.width,by:cell) {
                lines.move(to:CGPoint(x:x,y:0)); lines.addLine(to:CGPoint(x:x,y:size.height))
            }
            for y in stride(from:CGFloat(0),through:size.height,by:cell) {
                lines.move(to:CGPoint(x:0,y:y)); lines.addLine(to:CGPoint(x:size.width,y:y))
            }
            context.stroke(lines,with:.color(.primary.opacity(0.035)),lineWidth:0.5)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The same finite, stepped playback used by the Home banners.
private struct MockupHeaderBanner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("creativeRoomAnimateBanners") private var animateBanners = true
    @State private var exposure = 0
    @State private var replay: UUID?
    private struct Playback: Equatable { let replay: UUID?; let showStill: Bool }
    var body: some View {
        let showStill = (reduceMotion || !animateBanners) && replay == nil
        Button {
            exposure = 0; replay = UUID()
        } label: {
            MockupHeaderArtwork(exposure:showStill ? 16 : exposure)
                .contentShape(Rectangle())
        }
        .buttonStyle(ArtworkButtonStyle())
        .accessibilityLabel("Replay Mockup Studio banner animation")
        .help("Replay animation")
        .onChange(of:animateBanners) { replay = nil }
        .onChange(of:reduceMotion) { replay = nil }
        .task(id:Playback(replay:replay,showStill:showStill)) {
            guard !showStill else { exposure = 16; return }
            exposure = 0
            for step in 1...16 {
                do { try await Task.sleep(for:.milliseconds(step == 1 ? 150 : 92)) }
                catch { return }
                exposure = step
            }
        }
    }
    private struct ArtworkButtonStyle: ButtonStyle {
        func makeBody(configuration:Configuration) -> some View { configuration.label }
    }
}

/// A restrained pair of layered devices, cropped by the header edge.
private struct MockupHeaderArtwork: View {
    let exposure: Int
    private func ink(_ hex:String) -> Color { Color(nsColor:NSColor(hex:hex)) }
    var body: some View {
        Canvas { context, size in
            let scale = min(size.width/440,size.height/92)
            context.scaleBy(x:scale,y:scale)
            let outline = ink("292733"), lilac = ink("BBA5EC"), mint = ink("A7D7CA")
            func arrive(_ start:Double,_ duration:Double) -> CGFloat {
                let t = max(0,min(1,(Double(exposure)/16-start)/duration))
                return CGFloat(1-pow(1-t,3))
            }
            func plate(_ c:inout GraphicsContext,_ rect:CGRect,_ color:Color,_ radius:CGFloat = 3) {
                let path = Path(roundedRect:rect,cornerRadius:radius)
                c.fill(path.offsetBy(dx:2,dy:3),with:.color(.black.opacity(0.18)))
                c.fill(path,with:.color(color))
                c.stroke(path,with:.color(outline),lineWidth:1.25)
            }
            func line(_ c:inout GraphicsContext,_ a:CGPoint,_ b:CGPoint,_ color:Color,_ width:CGFloat = 1) {
                var path = Path(); path.move(to:a); path.addLine(to:b)
                c.stroke(path,with:.color(color),lineWidth:width)
            }
            // Back device: angled tablet, fine bezel, camera dot and editorial artwork.
            let screenIn = arrive(0.06,0.55)
            var tablet = context; tablet.opacity = Double(screenIn)
            tablet.translateBy(x:166-(1-screenIn)*28,y:47+(1-screenIn)*38)
            tablet.rotate(by:.degrees(Double(-7-(1-screenIn)*9)))
            plate(&tablet,CGRect(x:-65,y:-34,width:133,height:77),ink("736B82"),6)
            plate(&tablet,CGRect(x:-67,y:-36,width:131,height:76),ink("DDD8E7"),6)
            let screen = Path(roundedRect:CGRect(x:-62,y:-31,width:121,height:66),cornerRadius:3)
            tablet.fill(screen,with:.color(ink("6B529A")))
            var display = tablet; display.clip(to:screen)
            display.fill(Path(ellipseIn:CGRect(x:6,y:-19,width:58,height:58)),with:.color(ink("F2B795")))
            let fold = Path { p in
                p.move(to:CGPoint(x:-20,y:39)); p.addCurve(to:CGPoint(x:68,y:-10),control1:CGPoint(x:-4,y:-18),control2:CGPoint(x:35,y:61))
                p.addLine(to:CGPoint(x:68,y:42)); p.closeSubpath()
            }
            display.fill(fold,with:.color(mint))
            display.fill(Path(roundedRect:CGRect(x:-51,y:-19,width:21,height:4),cornerRadius:1),with:.color(ink("E9DEFC")))
            for row in 0..<2 {
                line(&display,CGPoint(x:-51,y:-5+row*6),CGPoint(x:-16-row*7,y:-5+row*6),ink("E9DEFC"),1.5)
            }
            tablet.fill(Path(ellipseIn:CGRect(x:-3,y:-34.5,width:2,height:2)),with:.color(outline))
            line(&tablet,CGPoint(x:65,y:-20),CGPoint(x:65,y:22),.white.opacity(0.35),0.7)
            // Hero phone: offset metal edge, inset glass and a small camera lens.
            let phoneIn = arrive(0.18,0.58)
            var phone = context; phone.opacity = Double(phoneIn)
            phone.translateBy(x:249+(1-phoneIn)*24,y:48+(1-phoneIn)*44)
            phone.rotate(by:.degrees(Double(13+(1-phoneIn)*18)))
            plate(&phone,CGRect(x:-22,y:-39,width:46,height:90),ink("B17C6E"),9)
            plate(&phone,CGRect(x:-25,y:-41,width:45,height:89),ink("F0C6AF"),9)
            let glassShape = Path(roundedRect:CGRect(x:-21,y:-37,width:37,height:81),cornerRadius:6)
            phone.fill(glassShape,with:.color(ink("D9EEE5")))
            var glass = phone; glass.clip(to:glassShape)
            glass.fill(Path(ellipseIn:CGRect(x:-35,y:-4,width:69,height:79)),with:.color(ink("76B4A4")))
            glass.fill(Path(ellipseIn:CGRect(x:-42,y:19,width:70,height:66)),with:.color(ink("365F5A")))
            glass.fill(Path(ellipseIn:CGRect(x:-7,y:32,width:41,height:48)),with:.color(ink("E6EDBB")))
            phone.fill(Path(roundedRect:CGRect(x:-9,y:-33,width:14,height:4),cornerRadius:2),with:.color(outline))
            phone.fill(Path(ellipseIn:CGRect(x:1,y:-32,width:2,height:2)),with:.color(ink("777D8F")))
            line(&phone,CGPoint(x:-12,y:38),CGPoint(x:7,y:38),.white.opacity(0.8),1.1)
            line(&phone,CGPoint(x:-26,y:-17),CGPoint(x:-26,y:-8),ink("E6B6A0"),1.5)
        }.accessibilityHidden(true)
    }
}
