import AppKit

/// The recipe travels with the rendered image, including embedded screen artwork.
/// No external asset paths or server are needed to reopen a mockup.
struct MockupRecipe: Codable, Equatable {
    var presetID: String? = "front"
    var device: MockupDevice = .iPhone17Pro
    var arrangement: MockupArrangement = .hero
    var finish: MockupFinish = .silver
    var devicePaint: LayerPaint?
    var backgroundPaint: LayerPaint?
    // Retain the earlier color fields for saved mockups.
    var customDeviceColor: String?
    var customBackgroundColor: String?
    var deviceColorHex: String { devicePaint?.stops.first?.hex ?? customDeviceColor ?? (finish == .original ? device.defaultFinish.hex : finish.hex) }
    var hasCustomDevicePaint: Bool { devicePaint != nil || customDeviceColor != nil }
    var hasCustomBackgroundPaint: Bool { backgroundPaint != nil || customBackgroundColor != nil || backgroundImage != nil }
    var deviceFill: LayerPaint { devicePaint ?? LayerPaint(deviceColorHex) }
    var backgroundFill: LayerPaint {
        if let backgroundPaint { return backgroundPaint }
        if let backgroundImage { return LayerPaint(image:backgroundImage) }
        if let customBackgroundColor { return LayerPaint(customBackgroundColor) }
        var paint = LayerPaint(backdrop.colors[0]); paint.kind = .linear; paint.angle = 90
        paint.stops[1].hex = backdrop.colors[1]
        return paint
    }
    var backdrop: MockupBackdrop = .pearl
    var pitch = 0.0
    var yaw = 0.0
    var roll = 0.0
    var zoom = 1.0
    var light = 1.0
    var glare = 0.0
    var transparent = false
    var fitScreen = false
    var screens: [Data] = []
    var sourceIDs: [UUID?] = []
    var screenLayoutVersion: Int? = 2
    var backgroundImage: Data?
    var outputLongEdge: Int? = 2048
    var exportLongEdge: Int { [2048,4096,6144].contains(outputLongEdge ?? 2048) ? (outputLongEdge ?? 2048) : 2048 }
    var aspect: MockupAspect = .landscape

    var motion: MockupMotion?
    var photoScene: MockupPhotoScene?

    var renderSettings: MockupRenderSettings?
    var rendering: MockupRenderSettings {
        get { renderSettings ?? MockupRenderSettings() }
        set { renderSettings = newValue }
    }

    var deviceCount: Int { [.duo,.showcase,.stacked].contains(arrangement) ? 2 : 1 }
    var screensPerDevice: Int { device == .iPhoneDuo ? 2 : 1 }
    var screenCount: Int { photoScene?.screenCount ?? (deviceCount * screensPerDevice) }
    func screen(_ index: Int) -> Data? {
        if device == .iPhoneDuo && photoScene == nil && screenLayoutVersion == nil {
            guard index % 2 == 0 else { return nil }
            return screens.indices.contains(index/2) ? screens[index/2] : nil
        }
        guard screens.indices.contains(index) else { return device == .iPhoneDuo ? nil : screens.first }
        guard !screens[index].isEmpty else { return nil }
        return screens[index]
    }
    func screenName(_ index: Int) -> String {
        guard device == .iPhoneDuo && photoScene == nil else { return "Screen \(index+1)" }
        let name = index % 2 == 0 ? "Inner screen" : "Outer screen"
        return deviceCount > 1 ? "\(name) · \(index/2+1)" : name
    }
    func screenSize(_ index: Int) -> CGSize {
        photoScene?.screenSize(index) ?? (device == .iPhoneDuo && index % 2 == 1 ? CGSize(width:3.3,height:4.8) : device.screenSize)
    }
    mutating func migrateScreenLayout() {
        guard screenLayoutVersion == nil else { return }
        if device == .iPhoneDuo && photoScene == nil && screens.count > 1 {
            screens.insert(Data(),at:1)
            if sourceIDs.count > 1 { sourceIDs.insert(nil,at:1) }
        }
        screenLayoutVersion = 2
    }
    mutating func setScreen(_ data: Data, source: UUID?, at index: Int) {
        migrateScreenLayout()
        while screens.count <= index { screens.append(Data()) }
        while sourceIDs.count <= index { sourceIDs.append(nil) }
        screens[index] = data; sourceIDs[index] = source
    }
    mutating func use(_ preset: MockupPreset) {
        photoScene = nil
        presetID = preset.id
        arrangement = preset.arrangement; backdrop = preset.backdrop
        let pose = preset.pose(for:device)
        pitch = pose.pitch; yaw = pose.yaw; roll = pose.roll; zoom = 1
        backgroundImage = nil; customBackgroundColor = nil; backgroundPaint = nil; transparent = false
    }
}

enum MockupDevice: String, Codable, CaseIterable, Identifiable {
    case iPhone16Pro = "iPhone 16 Pro", iPhone16ProMax = "iPhone 16 Pro Max"
    case iPhone15 = "iPhone 15", iPhone13 = "iPhone 13", iPhoneSE = "iPhone SE"
    case iPadPro = "iPad Pro", macBookPro = "MacBook Pro"
    case iPhone15Pro = "iPhone 15 Pro", iPhone17Pro = "iPhone 17 Pro", iPhone17ProMax = "iPhone 17 Pro Max"
    case macBookPro13 = "MacBook Pro 13-inch · 2020"
    case iPadMini6 = "iPad mini 6", macBookPro16 = "MacBook Pro 16-inch · M3"
    case macBookNeo = "MacBook Neo", galaxyS26Ultra = "Samsung Galaxy S26 Ultra"
    case iPhoneDuo = "iPhone Duo · Open", iMac2021 = "iMac 24-inch · 2021", proDisplayXDR = "Pro Display XDR"
    // Retain old identifiers for decoding documents, but never offer placeholder geometry.
    static let allCases: [Self] = [.iPhone15Pro,.iPhone17Pro,.iPhone17ProMax,.iPadMini6,.macBookPro16,.macBookPro13,.macBookNeo,.galaxyS26Ultra,.iPhoneDuo,.iMac2021,.proDisplayXDR]
    var isDetailed: Bool { Self.allCases.contains(self) }
    var detailedDevice: Self { isDetailed ? self : .iPhone17Pro }
    var id: String { rawValue }
    var assetName: String {
        switch detailedDevice {
        case .macBookNeo: "MacBookNeo"
        case .galaxyS26Ultra: "GalaxyS26Ultra"
        case .iPhoneDuo: "iPhoneDuo"
        case .iMac2021: "iMac2021"
        case .proDisplayXDR: "ProDisplayXDR"
        case .iPadMini6: "iPadMini6"
        case .macBookPro16: "MacBookPro16"
        case .macBookPro13: "MacBookPro13"
        case .iPhone15Pro: "iPhone15Pro"
        case .iPhone17ProMax: "iPhone17ProMax"
        default: "iPhone17Pro"
        }
    }
    var isLaptop: Bool { self == .macBookPro16 || self == .macBookPro13 || self == .macBookNeo }
    var isDesktop: Bool { self == .iMac2021 || self == .proDisplayXDR }
    var size: CGSize { CGSize(width:isLaptop || isDesktop || self == .iPhoneDuo ? 7.2 : self == .iPadMini6 ? 3.72 : 2.63,height:isLaptop ? 4.8 : 5.4) }
    var screenSize: CGSize {
        switch detailedDevice {
        case .macBookNeo: CGSize(width:2408,height:1506)
        case .galaxyS26Ultra: CGSize(width:1440,height:3120)
        case .iPhoneDuo: CGSize(width:6.869,height:4.812)
        case .iMac2021: CGSize(width:4480,height:2520)
        case .proDisplayXDR: CGSize(width:6016,height:3384)
        case .iPadMini6: CGSize(width:1488,height:2266)
        case .macBookPro13: CGSize(width:2560,height:1600)
        case .macBookPro16: CGSize(width:3456,height:2234)
        case .iPhone15Pro: CGSize(width:2.4125,height:5.2134)
        case .iPhone17ProMax: CGSize(width:2.4892,height:5.3338)
        default: CGSize(width:2.4048,height:5.2164)
        }
    }
    var symbol: String { isDesktop ? "display" : isLaptop ? "laptopcomputer" : self == .iPadMini6 ? "ipad" : "iphone" }
    var finishes: [MockupFinish] {
        switch detailedDevice {
        case .macBookNeo: [.silver,.blush,.indigo,.citrus]
        case .galaxyS26Ultra: [.silverShadow,.pinkGold,.jetBlack,.white,.skyBlue,.cobaltViolet]
        case .iPhoneDuo: [.silver,.spaceBlack]
        case .iMac2021: [.blue,.pink,.silver,.mint]
        case .proDisplayXDR: [.silver]
        case .iPhone15Pro: [.titanium,.blackTitanium,.whiteTitanium,.blueTitanium]
        case .iPadMini6: [.spaceGray,.pink,.purple,.starlight]
        case .macBookPro16: [.silver,.spaceBlack]
        case .macBookPro13: [.silver,.spaceGray]
        default: [.silver,.cosmicOrange,.deepBlue]
        }
    }
    var defaultFinish: MockupFinish {
        switch detailedDevice {
        case .iPhone15Pro: .titanium
        case .galaxyS26Ultra: .silverShadow
        case .iPadMini6: .spaceGray
        case .iMac2021: .blue
        default: .silver
        }
    }
    var author: String {
        switch detailedDevice { case .galaxyS26Ultra: "Sagar Modi"; case .iPhoneDuo: "PikkmeStudios"; case .iMac2021: "DatSketch"; case .proDisplayXDR: "CG Asura"; case .iPadMini6: "DatSketch"; case .macBookPro16: "jackbaeten"; case .macBookPro13: "timblewee"; case .iPhone15Pro: "Sketcher"; case .iPhone17ProMax: "MajdyModels"; default: "Ranguel" }
    }
    var source: URL {
        let id: String
        switch detailedDevice {
        case .macBookNeo: id = "macbook-neo-f3dd26684f114b1baffd1b0800876627"
        case .galaxyS26Ultra: id = "samsung-s26-ultra-7ff228963ea446f39f46a5541f71e352"
        case .iPhoneDuo: id = "iphone-duo-3d-model-by-pikkme-studio-d2ca6bff92c141d1b1c5759b19d533e0"
        case .iMac2021: id = "imac-2021-304cb06ffb554883a7a642b2b56754c1"
        case .proDisplayXDR: id = "apple-pro-display-xdr-d1df9f232006487c90be4adbf9e61bf4"
        case .iPadMini6: id = "ipad-mini-6-2021-f363c2b1c74a462588db184bd4fb024e"
        case .macBookPro13: id = "macbook-pro-13-inch-2020-efab224280fd4c3993c808107f7c0b38"
        case .macBookPro16: id = "macbook-pro-m3-16-inch-2024-8e34fc2b303144f78490007d91ff57c4"
        case .iPhone15Pro: id = "iphone-15-pro-9e045e469d514fea9dda2ccd161f5fa3"
        case .iPhone17ProMax: id = "iphone-17-pro-max-87fc1df741384124a8ce0226d2b2058d"
        default: id = "iphone-17-pro-4541aa8a28324b33a2baaf81d263aaec"
        }
        return URL(string:"https://sketchfab.com/3d-models/"+id)!
    }
    var credit: String { "\(detailedDevice.rawValue) by \(author) — CC BY 4.0. \(source.absoluteString). https://creativecommons.org/licenses/by/4.0/ . Adapted for CreativeRoom: format conversion, screen UVs and materials." }
}

enum MockupArrangement: String, Codable {
    case signature, hero, duo, podium, landscape, showcase, stacked, gallery, terrace, orbit, desk, window, nocturne
    var hasSet: Bool {
        switch self {
        case .signature,.podium,.gallery,.terrace,.orbit,.desk,.window,.nocturne: true
        default: false
        }
    }
}

enum StudioDeviceFamily {
    case phone, tablet, foldable, laptop, display
}

extension MockupDevice {
    var studioFamily: StudioDeviceFamily {
        switch detailedDevice {
        case .macBookNeo,.macBookPro13,.macBookPro16: .laptop
        case .iMac2021,.proDisplayXDR: .display
        case .iPhoneDuo: .foldable
        case .iPadMini6: .tablet
        default: .phone
        }
    }
}
enum MockupFinish: String, Codable, CaseIterable {
    case original = "Original materials", titanium = "Natural titanium", black = "Midnight", silver = "Silver", gold = "Champagne", blue = "Blue"
    case cosmicOrange = "Cosmic Orange", deepBlue = "Deep Blue"
    case blackTitanium = "Black Titanium", whiteTitanium = "White Titanium", blueTitanium = "Blue Titanium"
    case spaceGray = "Space Gray", spaceBlack = "Space Black", pink = "Pink", purple = "Purple", starlight = "Starlight"
    case blush = "Blush", silverShadow = "Silver Shadow", pinkGold = "Pink Gold", jetBlack = "Black", white = "White", cobaltViolet = "Cobalt Violet"
    case indigo = "Indigo", citrus = "Citrus", skyBlue = "Sky Blue", violet = "Violet", mint = "Green"
    var hex: String {
        switch self {
        case .blush: "DCC7C2"; case .silverShadow: "9A9BA0"; case .pinkGold: "CBB7AE"; case .jetBlack: "2D2E33"; case .white: "E0E1DF"; case .cobaltViolet: "77708F"
        case .indigo: "586477"; case .citrus: "D6E293"; case .skyBlue: "AFD1E5"; case .violet: "A49AB8"; case .mint: "86B5A2"
        case .original: "FFFFFF"; case .titanium: "A39C91"; case .black,.blackTitanium: "424345"
        case .silver,.whiteTitanium: "D4D5D4"; case .gold,.starlight: "D8D1C2"
        case .blue,.blueTitanium: "566274"; case .deepBlue: "344258"; case .cosmicOrange: "D87538"
        case .spaceGray: "77787B"; case .spaceBlack: "37383A"; case .pink: "D9C0BB"; case .purple: "B7AEC4"
        }
    }
}

struct MockupRenderSettings: Codable, Equatable {
    var environment = 0.8
    var environmentRotation = 35.0
    var key = 0.8
    var fill = 0.25
    var rim = 0.7
    var exposure = 0.0
    var contrast = 0.0
    var saturation = 1.0
    var vignette = 0.0
    var perspective = false
    var focalLength = 70.0
    var horizontal = 0.0
    var vertical = 0.0
}

enum MockupBackdrop: String, Codable, CaseIterable {
    case lavender = "Paper studio", pearl = "Pearl", dusk = "Dusk", peach = "Apricot", mint = "Mint", ink = "Ink"
    var colors: [String] {
        switch self {
        case .lavender: ["EEE7FC","C5B6E1"]
        case .pearl: ["F5F5F3","B7BCC2"]
        case .dusk: ["373548","11121C"]
        case .peach: ["FFF1DC","D6A18E"]
        case .mint: ["E5F3EC","9DBCB3"]
        case .ink: ["25272C","08090D"]
        }
    }
}
enum MockupAspect: String, Codable, CaseIterable {
    case square = "1:1", landscape = "4:3", portrait = "3:4", wide = "16:9", photoLandscape = "3:2", photoPortrait = "2:3"
    var ratio: CGFloat {
        switch self { case .square: 1; case .landscape: 4/3; case .portrait: 3/4; case .wide: 16/9; case .photoLandscape: 3/2; case .photoPortrait: 2/3 }
    }
    func size(longEdge: Int) -> CGSize {
        ratio >= 1 ? CGSize(width:longEdge,height:Int(CGFloat(longEdge)/ratio)) : CGSize(width:Int(CGFloat(longEdge)*ratio),height:longEdge)
    }
}
struct MockupPreset: Identifiable {
    let id: String
    let name: String
    let arrangement: MockupArrangement
    let backdrop: MockupBackdrop
    let pitch: Double, yaw: Double, roll: Double
    func pose(for device:MockupDevice) -> (pitch:Double,yaw:Double,roll:Double) {
        if arrangement == .signature { return (pitch,yaw,roll) }
        guard arrangement.hasSet else { return (pitch + (device.isLaptop ? 20 : 0),yaw,roll) }
        switch device.studioFamily {
        case .laptop: return (0,yaw*0.85,0)
        case .display: return (0,yaw*0.55,0)
        case .tablet: return (-7,yaw*0.78,0)
        case .foldable: return (-3,yaw*0.65,0)
        case .phone: return (arrangement == .desk ? -5 : pitch,yaw,roll)
        }
    }
    static let all: [Self] = [
        .init(id:"front",name:"Front & center",arrangement:.hero,backdrop:.pearl,pitch:0,yaw:0,roll:0),
        .init(id:"showcase",name:"Front & back",arrangement:.showcase,backdrop:.pearl,pitch:-4,yaw:15,roll:0),
        .init(id:"stacked",name:"Studio stack",arrangement:.stacked,backdrop:.ink,pitch:12,yaw:-24,roll:0),
        .init(id:"pair",name:"Double take",arrangement:.duo,backdrop:.ink,pitch:-12,yaw:22,roll:-12),
        .init(id:"wide",name:"Landscape",arrangement:.landscape,backdrop:.lavender,pitch:-15,yaw:15,roll:0),
        .init(id:"hero",name:"Floating hero",arrangement:.hero,backdrop:.lavender,pitch:-8,yaw:-24,roll:-6),
        .init(id:"duo",name:"In good company",arrangement:.duo,backdrop:.pearl,pitch:-6,yaw:-15,roll:0),
        .init(id:"podium",name:"On a pedestal",arrangement:.podium,backdrop:.peach,pitch:-8,yaw:20,roll:0),
        .init(id:"night",name:"After hours",arrangement:.hero,backdrop:.dusk,pitch:8,yaw:32,roll:12),
        .init(id:"mint",name:"Fresh perspective",arrangement:.hero,backdrop:.mint,pitch:-20,yaw:-30,roll:-18),
        .init(id:"gallery",name:"Limestone atelier",arrangement:.gallery,backdrop:.pearl,pitch:0,yaw:-18,roll:0),
        .init(id:"terrace",name:"Basalt forms",arrangement:.terrace,backdrop:.ink,pitch:8,yaw:-22,roll:0),
        .init(id:"orbit",name:"Glass pavilion",arrangement:.orbit,backdrop:.ink,pitch:-8,yaw:20,roll:-12),
        .init(id:"desk",name:"Walnut workspace",arrangement:.desk,backdrop:.pearl,pitch:8,yaw:-14,roll:0),
        .init(id:"window",name:"Afternoon light",arrangement:.window,backdrop:.peach,pitch:0,yaw:12,roll:0),
        .init(id:"nocturne",name:"Nocturne",arrangement:.nocturne,backdrop:.ink,pitch:0,yaw:-25,roll:0)
    ]
}

extension MockupRecipe {
    static func capture(_ layer: Layer, in page: Artboard) throws -> Data {
        let area = try page.exportArea(selection:[layer.id])
        let scale = min(4, 4096 / max(area.width,area.height))
        return try BoardRenderer.png(area,scale:scale)
    }
    /// Replacing a render preserves its canvas identity, position and transform.
    func placing(png: Data, in page: Artboard, replacing id: UUID?, beside bounds: CGRect?) -> (Artboard, UUID) {
        var page = page
        if let id, let index = page.layers.firstIndex(where:{ $0.id == id }) {
            let size = NSBitmapImageRep(data:png).map { CGSize(width:$0.pixelsWide,height:$0.pixelsHigh) } ?? aspect.size(longEdge:exportLongEdge)
            page.layers[index].width = size.width; page.layers[index].height = size.height
            page.layers[index].imageData = nil
            page.layers[index].originalImageData = nil
            page.layers[index].setFills([LayerPaint(image:png,stretch:true)])
            page.layers[index].mockup = self
            return (page,id)
        }
        let size = NSBitmapImageRep(data:png).map { CGSize(width:$0.pixelsWide,height:$0.pixelsHigh) } ?? aspect.size(longEdge:exportLongEdge)
        let anchor = bounds ?? page.scene.bounds()
        var layer = Layer(kind:.image,name:"Mockup · \(photoScene?.title ?? device.rawValue)",
                          x:anchor.isNull ? 0 : anchor.maxX+80, y:anchor.isNull ? 0 : anchor.minY,
                          width:size.width,height:size.height)
        layer.setFills([LayerPaint(image:png,stretch:true)]); layer.mockup = self
        page.layers.append(layer)
        return (page,layer.id)
    }
}

/// Fixed photographic compositions keep their calibrated screen plane and occlusion.
/// Screen calibration and source attribution are bundled with each licensed plate.
enum MockupPhotoScene: String, Codable, CaseIterable, Identifiable {
    // Retired generated plates remain decodable for existing documents only.
    case handheld, travertine
    case correspondence, conversation, rose, saffron, walnut, workday, cafe, espresso, midnight
    case iphone17Hand, iphone17Studio, iphone15Studio, iphone15Pair, iphone17Desk, galaxy26Hand
    static let allCases: [Self] = [.iphone17Hand,.iphone17Studio,.iphone15Pair,.iphone15Studio,.iphone17Desk,.galaxy26Hand,.workday,.cafe,.espresso,.midnight]
    var id: String { rawValue }
    var info: MockupPhotoSpec? { MockupPhotoSpec.catalog[rawValue] }
    var title: String { info?.title ?? (self == .handheld ? "In your hands" : "Architect's desk") }
    var asset: String { "Photo-"+rawValue }
    var fileExtension: String { info == nil ? "png" : "jpg" }
    var imageSize: CGSize { CGSize(width:info?.width ?? 1254,height:info?.height ?? 1254) }
    var defaultAspect: MockupAspect { info?.aspect.flatMap(MockupAspect.init(rawValue:)) ?? (imageSize.height > imageSize.width ? .photoPortrait : info == nil ? .square : .photoLandscape) }
    var screenCount: Int { info?.screens.count ?? 1 }
    var screenSize: CGSize { screenSize(0) }
    func screenSize(_ index:Int) -> CGSize {
        if let screen = info?.screens[index] { return CGSize(width:screen.size[0],height:screen.size[1]) }
        return self == .handheld ? CGSize(width:420,height:960) : CGSize(width:810,height:501)
    }
    var corners: [CGPoint] { corners(0) }
    func corners(_ index:Int) -> [CGPoint] {
        if let screen = info?.screens[index] { return screen.corners.map { CGPoint(x:$0[0],y:$0[1]) } }
        return self == .handheld ? [CGPoint(x:420,y:91),CGPoint(x:837,y:116),CGPoint(x:861,y:1062),CGPoint(x:439,y:1072)] :
            [CGPoint(x:219,y:229),CGPoint(x:1030,y:229),CGPoint(x:1030,y:730),CGPoint(x:220,y:730)]
    }
    var credit: String {
        guard let info else { return "CreativeRoom generated photo plate" }
        return "\(info.title) — \(info.author). \(info.license). \(info.source). Adaptation: perspective-mapped screen artwork."
    }
}
struct MockupPhotoSpec: Decodable {
    struct Screen: Decodable {
        let corners: [[CGFloat]], size: [CGFloat], radius: CGFloat, softness: CGFloat
        let notch: Bool?, cameraDot: Bool?, whiteScreen: Bool?
        let cutouts: [[CGFloat]]?
    }
    let title: String, width: CGFloat, height: CGFloat, screens: [Screen]
    let author: String, license: String, source: String
    let aspect: String?
    static let catalog: [String:Self] = {
        guard let url = Bundle.main.url(forResource:"photo-scenes",withExtension:"json",subdirectory:"MockupAssets"),
              let data = try? Data(contentsOf:url), let catalog = try? JSONDecoder().decode([String:Self].self,from:data) else { return [:] }
        return catalog
    }()
}
