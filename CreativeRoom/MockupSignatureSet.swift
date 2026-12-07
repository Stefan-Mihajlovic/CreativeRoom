import SceneKit
import AppKit

/// Each set belongs to a specific physical model. Its raw value travels with the document.
enum MockupSignatureSet: String, CaseIterable {
    case soundDock, satinCurrent, tideCut, saddleFold, opticalBench, amberGate
    case graphiteNib, pleatedInk, hingeMirror, twinSails, bookbinder
    case readingFolio = "porcelainArc"
    case colorMill, banquette, listeningBar, greenhouse, mixingRoom, concreteLight
    case stillLife, printShop, gradingSuite, alloyVault

    case darkroom, hotelKey
    case airwaves, quartz
    case cloister, helix
    case draftingMat, contours
    case concertina, chessClub
    case tracingDesk, testKitchen, railWindow, watercolour
    case swatchBar, pianoRoom
    case stacks, espressoBar
    case scaleModel, editingBay
    case typeCase, lampStudio
    case screeningRoom, lightGrid

    static func collection(for device: MockupDevice) -> [Self] {
        switch device.detailedDevice {
        case .iPhone15Pro: [.tideCut, .saddleFold, .darkroom, .hotelKey]
        case .iPhone17ProMax: [.opticalBench, .amberGate, .cloister, .helix]
        case .galaxyS26Ultra: [.graphiteNib, .pleatedInk, .draftingMat, .contours]
        case .iPhoneDuo: [.hingeMirror, .twinSails, .concertina, .chessClub]
        case .iPadMini6: [.bookbinder, .readingFolio, .tracingDesk, .testKitchen, .railWindow, .watercolour]
        case .macBookNeo: [.colorMill, .banquette, .swatchBar, .pianoRoom]
        case .macBookPro13: [.listeningBar, .greenhouse, .stacks, .espressoBar]
        case .macBookPro16: [.mixingRoom, .concreteLight, .scaleModel, .editingBay]
        case .iMac2021: [.stillLife, .printShop, .typeCase, .lampStudio]
        case .proDisplayXDR: [.gradingSuite, .alloyVault, .screeningRoom, .lightGrid]
        default: [.soundDock, .satinCurrent, .airwaves, .quartz]
        }
    }

    /// Ratios between the physical softboxes give each set its lighting even as
    /// the user adjusts the individual lights or animates the master intensity.
    var softboxes: (key:Double, fill:Double, rim:Double, ambient:Double) {
        switch self {
        case .soundDock, .amberGate, .gradingSuite, .listeningBar, .mixingRoom, .graphiteNib:
            (1.08, 0.24, 1.4, 0.52)
        case .satinCurrent, .opticalBench, .alloyVault, .hingeMirror:
            (0.95, 0.44, 1.22, 0.68)
        default:
            (0.92, 0.72, 0.95, 0.83)
        }
    }

    var preset: MockupPreset {
        let shot: (String, MockupBackdrop, Double, Double, Double)
        switch self {
        case .darkroom: shot = ("Darkroom contact sheet", .ink, -74, 10, -12)
        case .hotelKey: shot = ("Hotel concierge", .peach, -82, -8, 6)
        case .airwaves: shot = ("On air", .dusk, -7, -27, -4)
        case .quartz: shot = ("Quartz prism", .pearl, -10, 21, 6)
        case .cloister: shot = ("Sunlit cloister", .peach, -6, -24, 3)
        case .helix: shot = ("Silver helicoid", .ink, 4, 26, -8)
        case .draftingMat: shot = ("Engineer’s cutting mat", .mint, -84, 12, 7)
        case .contours: shot = ("Topographic relief", .pearl, -16, -21, -5)
        case .concertina: shot = ("Concertina press", .peach, -24, 15, -6)
        case .chessClub: shot = ("Chess club", .ink, -7, -19, 0)
        case .tracingDesk: shot = ("Tracing desk", .pearl, -86, 2, -8)
        case .testKitchen: shot = ("Recipe counter", .mint, -20, -31, 0)
        case .railWindow: shot = ("Window seat", .dusk, -87, 8, -3)
        case .watercolour: shot = ("Watercolour box", .peach, -84, -9, 9)
        case .swatchBar: shot = ("Swatch library", .pearl, 0, 20, 0)
        case .pianoRoom: shot = ("Rehearsal room", .ink, 0, -25, 0)
        case .stacks: shot = ("Library stacks", .peach, 0, -18, 0)
        case .espressoBar: shot = ("Espresso bar", .pearl, 0, 27, 0)
        case .scaleModel: shot = ("Architect’s bench", .pearl, 0, 18, 0)
        case .editingBay: shot = ("Film cutting room", .ink, 0, -25, 0)
        case .typeCase: shot = ("Letterpress cabinet", .peach, 0, -16, 0)
        case .lampStudio: shot = ("Lamp maker’s studio", .mint, 0, 19, 0)
        case .screeningRoom: shot = ("Screening room", .dusk, 0, 17, 0)
        case .lightGrid: shot = ("Luminous ceiling", .ink, 0, -16, 0)
        case .soundDock: shot = ("Walnut sound dock", .ink, -12, -28, -4)
        case .satinCurrent: shot = ("Copper slipstream", .peach, -14, 23, -13)
        case .tideCut: shot = ("Tidal cut", .mint, 5, -24, 8)
        case .saddleFold: shot = ("Saddler’s fold", .peach, -16, 20, -5)
        case .opticalBench: shot = ("Optical glass", .mint, -12, -29, -9)
        case .amberGate: shot = ("Amber passage", .ink, 4, 24, 7)
        case .graphiteNib: shot = ("Graphite drafting room", .ink, -13, -23, 8)
        case .pleatedInk: shot = ("Indigo pleats", .lavender, -8, 21, -8)
        case .hingeMirror: shot = ("Split horizon", .ink, -5, -20, 0)
        case .twinSails: shot = ("Spinnaker", .mint, -12, 19, 9)
        case .bookbinder: shot = ("Bookbinder’s table", .pearl, -80, -10, 9)
        case .readingFolio: shot = ("Linen reading folio", .mint, -24, -31, 0)
        case .colorMill: shot = ("Paper mill", .lavender, 0, -25, 0)
        case .banquette: shot = ("Pistachio café", .mint, 0, 29, 0)
        case .listeningBar: shot = ("Vinyl listening bar", .ink, 0, -23, 0)
        case .greenhouse: shot = ("Winter garden", .pearl, 0, 19, 0)
        case .mixingRoom: shot = ("Mastering room", .dusk, 0, 27, 0)
        case .concreteLight: shot = ("Concrete lightwell", .pearl, 0, -30, 0)
        case .stillLife: shot = ("Potter’s workroom", .peach, 0, -15, 0)
        case .printShop: shot = ("Chromatic print shop", .pearl, 0, 18, 0)
        case .gradingSuite: shot = ("Reference theatre", .ink, 0, -17, 0)
        case .alloyVault: shot = ("Machined alloy", .pearl, 0, 23, 0)
        }
        return MockupPreset(id:rawValue, name:shot.0, arrangement:.signature, backdrop:shot.1,
                            pitch:shot.2, yaw:shot.3, roll:shot.4)
    }
}

extension MockupRecipe {
    var signatureSet: MockupSignatureSet? {
        guard arrangement == .signature, let presetID else { return nil }
        return MockupSignatureSet(rawValue:presetID)
    }
}

extension MockupPreset {
    static func catalog(for device: MockupDevice) -> [Self] {
        all.filter { !$0.arrangement.hasSet } + MockupSignatureSet.collection(for:device).map(\.preset)
    }

    static func named(_ id: String) -> Self? {
        MockupSignatureSet(rawValue:id)?.preset ?? all.first { $0.id == id }
    }
}

/// Local Y=0 is the lowest point on the posed device. All props are true scene
/// geometry, including the curved shells, so close-ups and camera moves see depth.
final class MockupSetBuilder {
    let root = SCNNode()
    var paintBindings: [(NSColor) -> Void] = []
    var floating = false
    var floorOffset: CGFloat = 0
    var elevation: CGFloat = 0.17
    var keyPosition = SCNVector3(-5, 8, 4)
    let finishTexture: (SCNMaterial, String, CGFloat, CGFloat) -> Void

    init(texture: @escaping (SCNMaterial, String, CGFloat, CGFloat) -> Void) { finishTexture = texture }

    private func surface(_ hex: String, _ tint: CGFloat = 0.32, metal: CGFloat = 0, rough: CGFloat = 0.48) -> SCNMaterial {
        let material = SCNMaterial(), base = NSColor(hex:hex)
        material.lightingModel = .physicallyBased
        material.diffuse.contents = base
        material.metalness.contents = metal
        material.roughness.contents = rough
        material.isDoubleSided = true
        paintBindings.append { color in material.diffuse.contents = base.blended(withFraction:tint,of:color) ?? base }
        return material
    }

    @discardableResult private func put(_ mesh: SCNGeometry, _ mat: SCNMaterial, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> SCNNode {
        mesh.firstMaterial = mat
        let node = SCNNode(geometry:mesh)
        node.position = SCNVector3(x,y,z)
        root.addChildNode(node)
        return node
    }

    @discardableResult private func box(_ w: CGFloat, _ h: CGFloat, _ d: CGFloat, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat,
                                         _ mat: SCNMaterial, _ radius: CGFloat = 0.04) -> SCNNode {
        let mesh = SCNBox(width:w,height:h,length:d,chamferRadius:min(radius,min(w,min(h,d))/2))
        mesh.chamferSegmentCount = 5
        return put(mesh,mat,x,y,z)
    }

    @discardableResult private func round(_ r: CGFloat, _ h: CGFloat, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat, _ mat: SCNMaterial) -> SCNNode {
        let mesh = SCNCylinder(radius:r,height:h)
        mesh.radialSegmentCount = 96
        return put(mesh,mat,x,y,z)
    }

    @discardableResult private func oval(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ rz: CGFloat, _ mat: SCNMaterial) -> SCNNode {
        let mesh = SCNSphere(radius:1)
        mesh.segmentCount = 64
        let node = put(mesh,mat,x,y,z)
        node.scale = SCNVector3(rx,ry,rz)
        return node
    }

    /// Extrude a drawn silhouette along Z. SceneKit expects the face at z=depth/2.
    private func profile(_ path: NSBezierPath, _ depth: CGFloat, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat, _ mat: SCNMaterial) -> SCNNode {
        path.flatness = 0.012
        let mesh = SCNShape(path:path,extrusionDepth:depth)
        mesh.chamferRadius = min(0.018,depth/4)
        let node = put(mesh,mat,x,y,z)
        mesh.materials = Array(repeating:mat,count:5)
        return node
    }

    /// Cubic bent sheet with real thickness and rounded cut edges.
    private func sheet(_ points: [CGPoint], thickness: CGFloat, depth: CGFloat, z: CGFloat, material: SCNMaterial) -> SCNNode {
        let p = NSBezierPath(), offset = CGPoint(x:0,y:thickness)
        func raised(_ i: Int) -> CGPoint { CGPoint(x:points[i].x+offset.x,y:points[i].y+offset.y) }
        p.move(to:points[0])
        p.curve(to:points[3],controlPoint1:points[1],controlPoint2:points[2])
        p.line(to:raised(3))
        p.curve(to:raised(0),controlPoint1:raised(2),controlPoint2:raised(1))
        p.close()
        return profile(p,depth,0,0,z,material)
    }

    private func hoop(_ r: CGFloat, _ tube: CGFloat, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat, _ mat: SCNMaterial) -> SCNNode {
        let ring = SCNTorus(ringRadius:r,pipeRadius:tube)
        ring.ringSegmentCount = 120
        ring.pipeSegmentCount = 20
        return put(ring,mat,x,y,z)
    }

    private func wood() -> SCNMaterial {
        let m = surface("C49676",0.24,rough:0.48)
        for (property,suffix) in [(m.multiply,"diffuse"),(m.normal,"normal"),(m.roughness,"roughness")] {
            property.contents = Bundle.main.url(forResource:"Walnut-"+suffix,withExtension:"jpg",subdirectory:"MockupAssets")
            property.wrapS = .repeat; property.wrapT = .repeat
            property.contentsTransform = SCNMatrix4MakeScale(2.4,1.4,1)
        }
        m.normal.intensity = 0.32
        return m
    }

    private func stone(_ base: String) -> SCNMaterial {
        let m = surface(base,0.32,rough:0.82)
        finishTexture(m,"Mineral",5,0.33)
        return m
    }

    private func fabric(_ base: String) -> SCNMaterial {
        let m = surface(base,0.30,rough:0.93)
        finishTexture(m,"Linen",3,0.24)
        return m
    }

    private func desk(_ mat: SCNMaterial, angle: CGFloat = 0) {
        let top = box(28,0.68,14,0,-0.34,-1.5,mat,0.13)
        top.eulerAngles.y = angle
    }

    private func floatingSet(_ drop: CGFloat) { floating = true; floorOffset = -drop }

    private func points(_ a: (CGFloat,CGFloat), _ b: (CGFloat,CGFloat), _ c: (CGFloat,CGFloat), _ d: (CGFloat,CGFloat)) -> [CGPoint] {
        [a,b,c,d].map { CGPoint(x:$0.0,y:$0.1) }
    }

    private func stem(from start: SIMD3<Float>, to end: SIMD3<Float>, radius: CGFloat, material: SCNMaterial) {
        let delta = end-start
        let rod = round(radius,CGFloat(simd_length(delta)),0,0,0,material)
        rod.simdPosition = (start+end)/2
        rod.simdOrientation = simd_quatf(from:SIMD3(0,1,0),to:simd_normalize(delta))
    }

    /// A gridded surface supplies continuous normals to broad reflected highlights.
    private func membrane(columns: Int, rows: Int, material: SCNMaterial,
                          point: (CGFloat,CGFloat) -> SIMD3<Float>) -> SCNNode {
        var vertices = [SCNVector3](), normals = [SCNVector3](), uv = [CGPoint](), indices = [Int32]()
        for row in 0...rows {
            for col in 0...columns {
                let u = CGFloat(col)/CGFloat(columns), v = CGFloat(row)/CGFloat(rows)
                vertices.append(SCNVector3(point(u,v)))
                let across = point(min(1,u+0.001),v)-point(max(0,u-0.001),v)
                let along = point(u,min(1,v+0.001))-point(u,max(0,v-0.001))
                normals.append(SCNVector3(simd_normalize(simd_cross(across,along))))
                uv.append(CGPoint(x:u,y:v))
                if col < columns && row < rows {
                    let a = Int32(row*(columns+1)+col), b = a+Int32(columns+1)
                    indices += [a,a+1,b,b,a+1,b+1]
                }
            }
        }
        let geometry = SCNGeometry(sources:[SCNGeometrySource(vertices:vertices),SCNGeometrySource(normals:normals),
                                            SCNGeometrySource(textureCoordinates:uv)],
                                   elements:[SCNGeometryElement(indices:indices,primitiveType:.triangles)])
        return put(geometry,material,0,0,0)
    }

    private func oliveSprig(side: Float, material: SCNMaterial, wood: SCNMaterial) {
        let base = SIMD3<Float>(side*5.3,-1,-4.2)
        let top = base + SIMD3(-side*1.3,8.5,0.2)
        stem(from:base,to:top,radius:0.045,material:wood)
        for i in 0..<9 {
            let t = Float(i)/10, sign:Float = i.isMultiple(of:2) ? -1 : 1
            let joint = base+(top-base)*t
            let end = joint + SIMD3(sign*(1.28-t*0.45),0.81,0.39*sin(Float(i)))
            stem(from:joint,to:end,radius:0.022,material:wood)
            for j in 0..<5 {
                let origin = joint+(end-joint)*Float(j+1)/5
                let direction: Float = j.isMultiple(of:2) ? 1 : -1
                _ = membrane(columns:8,rows:12,material:material) { u,v in
                    let k = Float(v), width = Float(sin(.pi*v))*0.15+0.001
                    let midrib = 1-abs(2*Float(u)-1)
                    return origin + SIMD3(sign*0.60*k + (Float(u)-0.5)*width,
                                          direction*0.68*k+(2*Float(u)-1)*width,
                                          0.20*sin(.pi*k)+midrib*width*0.51)
                }
            }
        }
    }

    /// Fold the cover along the tablet's bottom edge and leave the entire display exposed.
    private func folio(width: CGFloat, angle: CGFloat, yaw: CGFloat, fabric cloth: SCNMaterial) {
        let cover = SCNNode()
        func panel(from a: CGPoint, to b: CGPoint) {
            // In this cross-section X is depth and Y is height.
            let dz = b.x-a.x, dy = b.y-a.y
            let board = box(width,hypot(dz,dy),0.085,0,0,0,cloth,0.04)
            board.removeFromParentNode(); cover.addChildNode(board)
            board.position = SCNVector3(0,(a.y+b.y)/2,(a.x+b.x)/2)
            board.eulerAngles.x = atan2(dz,dy)
        }
        let toe = CGPoint(x:-0.14,y:0.055), heel = CGPoint(x:-2.65,y:0.055)
        let ridge = CGPoint(x:toe.x-2.55*tan(angle),y:2.60)
        panel(from:toe,to:ridge); panel(from:ridge,to:heel); panel(from:heel,to:toe)
        let frontEdge = CGFloat(2.66)*sin(angle)
        cover.position = SCNVector3(sin(yaw)*frontEdge,0,cos(yaw)*frontEdge)
        cover.eulerAngles.y = yaw
        root.addChildNode(cover)
    }

    private func cup(x: CGFloat, z: CGFloat, size: CGFloat, glaze: SCNMaterial) {
        let tube = SCNTube(innerRadius:size*0.72,outerRadius:size*0.84,height:size)
        tube.radialSegmentCount = 80
        put(tube,glaze,x,size/2,z)
        round(size*0.72,0.03,x,size*0.81,z,surface("33221D",0.06,rough:0.17))
        let ear = hoop(size*0.31,size*0.084,x+size*0.86,size*0.52,z,glaze)
        ear.eulerAngles.x = .pi/2
        round(size*1.18,0.09,x,0.047,z,glaze)
    }

    private func tiles(_ glaze: SCNMaterial, at z: CGFloat, width: CGFloat, height: CGFloat) {
        box(26,13,0.10,0,4,z-0.16,surface("ADA89B",0.30,rough:0.87))
        for row in 0..<7 {
            for col in -6...6 {
                let offset = row.isMultiple(of:2) ? 0 : width/2
                box(width-0.035,height-0.036,0.14,CGFloat(col)*width+offset,CGFloat(row)*height+height/2-1,z,glaze,0.048)
            }
        }
    }

    private func reel(x: CGFloat, z: CGFloat, radius: CGFloat, material: SCNMaterial) {
        let rim = hoop(radius,0.075,x,radius+0.03,z,material)
        rim.eulerAngles.x = .pi/2
        round(radius*0.17,0.22,x,radius+0.03,z,material).eulerAngles.x = .pi/2
        for i in 0..<6 {
            let a = CGFloat(i)*CGFloat.pi/3
            box(0.16,radius*0.90,0.085,x-sin(a)*radius*0.54,radius+0.03+cos(a)*radius*0.54,z,material).eulerAngles.z = a
        }
    }

    func build(_ set: MockupSignatureSet) {
        let carbon = surface("20242A",0.14,metal:0.48,rough:0.34)
        let aluminium = surface("C3C8CD",0.17,metal:0.84,rough:0.24)
        let brass = surface("B18A5A",0.16,metal:0.76,rough:0.26)
        let ivory = surface("E8DDCB",0.29,rough:0.62)
        switch set {
        case .soundDock:
            elevation = 0.23; floorOffset = -3.6
            // A floating magnetic puck grows out of a domed speaker enclosure.
            // The large off-centre walnut cabinet is cropped by the camera.
            let speaker = surface("27282B",0.12,metal:0.50,rough:0.36)
            speaker.shaderModifiers = [.surface:"""
                float2 uv = _surface.diffuseTexcoord * float2(190.0,30.0);
                uv.x += 0.5 * fmod(floor(uv.y),2.0);
                float d = length(fract(uv)-0.5);
                float hole = 1.0-smoothstep(0.23,0.34,d);
                _surface.diffuse.rgb *= 1.0-0.86*hole;
                _surface.roughness *= 1.0-0.30*hole;
                """]
            let walnut = wood()
            round(5.4,1.46,2.55,-1.99,-1.45,walnut)
            round(5.36,0.105,2.55,-1.21,-1.45,carbon)
            round(5.43,0.25,2.55,-1.045,-1.45,walnut)
            
            round(1.00,0.68,0,-0.59,-0.48,speaker)
            oval(0,-0.25,-0.48,1.0,0.63,1.0,carbon)
            round(0.93,0.045,0,-0.90,-0.48,aluminium)
            let puck = round(0.80,0.15,0,0.91,-0.48,carbon)
            puck.eulerAngles.x = 1.48
        case .satinCurrent:
            floatingSet(1.35)
            let silk = surface("BC6A53",0.44,metal:0.53,rough:0.31)
            _ = membrane(columns:128,rows:30,material:silk) { u,v in
                let x = (u-0.5)*16, theta = u*5.4-2.7, w = v-0.5
                let y = 1.6-1.45*sin(u*5.8)+w*(2.8*cos(theta)+0.5)+0.11*sin(v*23+u*6)
                return SIMD3(Float(x),Float(y),Float(-3.8+2.8*w*sin(theta)))
            }
        case .tideCut:
            floatingSet(0.86)
            let mineral = stone("667A75")
            // Eroded strata emerge obliquely from a dark tidal pool.
            for i in 0..<9 {
                let n = CGFloat(i)
                let lip = sheet(points((-9,2.7-n*0.23),(-3.6,1.5-n*0.24),(-3.3,-1.1-n*0.09),(2,-1.3-n*0.1)),
                                thickness:0.21,depth:1.8,z:-0.8-n*0.13,material:mineral)
                lip.eulerAngles.y = -0.26
            }
            let water = surface("355A59",0.40,metal:0.58,rough:0.16)
            box(34,0.08,22,0,-0.91,0,water)
            for i in 0..<5 {
                let ring = hoop(1.0+CGFloat(i)*0.57,0.014,2.7,-0.86,-0.5,water)
                ring.scale.z = 0.72
            }
        case .saddleFold:
            elevation = 0.24
            let hide = surface("9A5634",0.3,rough:0.67)
            hide.shaderModifiers = [.surface:"""
                float2 p = _surface.diffuseTexcoord * 480.0;
                float cell = fract(sin(dot(floor(p),float2(31.1,83.3)))*4375.3);
                float grain = smoothstep(0.24,0.48,length(fract(p)-0.5));
                _surface.diffuse.rgb *= 0.88 + 0.12*grain*cell;
                _surface.roughness *= 0.88 + 0.12*cell;
                """]
            let fold = sheet(points((-8,3.1),(-3.5,2.8),(-2.3,-1.1),(3.5,0.36)),thickness:0.13,depth:6.2,z:-1.85,material:hide)
            fold.eulerAngles.y = -0.32
            desk(fabric("72503D"))
            for i in 0..<25 {
                let t = CGFloat(i)/24, a = 1-t
                let x = -8*a*a*a-10.5*a*a*t-6.9*a*t*t+3.5*t*t*t
                let y = 3.1*a*a*a+8.4*a*a*t-3.3*a*t*t+0.36*t*t*t
                let stitch = box(0.10,0.024,0.018,x,y+0.070,3.08,ivory)
                stitch.removeFromParentNode(); fold.addChildNode(stitch)
            }
        case .opticalBench:
            floatingSet(0.62)
            let glass = surface("78A6AF",0.48,metal:0.17,rough:0.15)
            glass.transparency = 0.57
            glass.transparencyMode = .dualLayer
            let glassEdge = surface("477B87",0.36,metal:0.51,rough:0.18)
            for i in 0..<9 {
                let t = CGFloat(i), x = -5.9+t*0.69
                let fin = box(0.32,9.5,2.8,x,2.5,-3.9+t*0.12,glass,0.11)
                fin.eulerAngles = SCNVector3(0,-0.42,-0.34)
                fin.geometry?.materials = [glassEdge,glass,glassEdge,glass,glassEdge,glassEdge,glassEdge]
            }
            let mirror = surface("446471",0.44,metal:0.80,rough:0.17)
            box(32,0.14,18,0,-0.70,0,mirror)
        case .amberGate:
            floatingSet(0.65); keyPosition = SCNVector3(4,8,3)
            let amber = surface("B25A1E",0.16,metal:0.69,rough:0.30)
            for i in 0..<5 {
                let a = CGFloat(i), r = 3.55+a*0.24
                let gate = hoop(r,0.22+a*0.03,1.6,1.6,-2.0-a*0.74,amber)
                gate.eulerAngles = SCNVector3(1.48,-0.68,0.22)
                gate.scale.z = 1.38
            }
        case .graphiteNib:
            floatingSet(0.48); elevation = 0.30
            let graphite = surface("384047",0.38,metal:0.72,rough:0.30)
            for i in 0..<13 {
                let t = CGFloat(i)
                let flute = round(0.17,14,-4.8+t*0.42,-0.55,-0.7,graphite)
                flute.eulerAngles = SCNVector3(1.52,0,0.64)
            }
            let shaft = round(0.066,4.2,1.94,1.55,-0.45,aluminium)
            shaft.eulerAngles.z = -0.30
            let tip = SCNCone(topRadius:0.064,bottomRadius:0,height:0.31)
            put(tip,carbon,1.28,-0.57,-0.45).eulerAngles.z = -0.30
        case .pleatedInk:
            floatingSet(0.74)
            let coated = surface("6C6696",0.42,metal:0.32,rough:0.48)
            for i in 0..<26 {
                let t = CGFloat(i)
                let fold = box(0.55,13,0.065,-7+t*0.405,3,-3.9,coated)
                fold.eulerAngles = SCNVector3(0,i.isMultiple(of:2) ? 0.72 : -0.72,-0.30)
            }
        case .hingeMirror:
            elevation = 0.18
            let smoke = surface("34404A",0.35,metal:0.77,rough:0.16)
            let frost = surface("A2BAC4",0.42,metal:0.66,rough:0.26)
            for side: CGFloat in [-1,1] {
                let wing = box(9,0.19,18,4.52*side,-0.10,-3,side < 0 ? frost : smoke)
                wing.eulerAngles.y = side*0.24
                let wingWall = box(10,10,0.23,4.77*side,3.2,-6.8,side < 0 ? smoke : frost)
                wingWall.eulerAngles.y = -side*0.39
            }
        case .twinSails:
            floatingSet(0.95)
            for side: CGFloat in [-1,1] {
                let linen = fabric(side < 0 ? "71938F" : "DFDAC6")
                _ = membrane(columns:26,rows:68,material:linen) { u,v in
                    let billow = sin(.pi*v), edge = 1.0-u
                    let x = side*(2.55+u*4.8+1.1*v-2.35*billow*edge)
                    let y = -1.9+v*10.0+0.9*u
                    let z = -3.6+1.35*billow*sin(.pi*u)+0.08*sin(u*18.0)*billow
                    return SIMD3(Float(x),Float(y),Float(z))
                }
            }
        case .bookbinder:
            elevation = 1.05
            desk(fabric("8B9B84"),angle:-0.09)
            let paper = surface("EEE1C8",0.20,rough:0.86)
            for i in 0..<4 {
                let book = box(2.1,0.16,3.4,-3.65,0.09+CGFloat(i)*0.19,-0.50,i.isMultiple(of:2) ? paper : fabric("655A48"))
                book.eulerAngles.y = 0.16+CGFloat(i)*0.04
                if i == 3 {
                    let band = box(0.12,0.02,3.41,0,0,0,brass)
                    band.removeFromParentNode(); book.addChildNode(band)
                    band.position = SCNVector3(0.73,0.083,0)
                }
            }
            for i in 0..<3 {
                let pencil = round(0.055,2.8,2.7+CGFloat(i)*0.17,0.07,0.1,brass)
                pencil.eulerAngles = SCNVector3(1.57,0.2,0.22)
                let tip = SCNNode(geometry:SCNCone(topRadius:0,bottomRadius:0.055,height:0.21))
                tip.geometry?.firstMaterial = carbon
                tip.position.y = 1.50; pencil.addChildNode(tip)
            }
        case .readingFolio:
            elevation = 0.30
            desk(wood(),angle:0.14)
            folio(width:3.82,angle:24 * .pi/180,yaw:-31 * .pi/180,fabric:fabric("405A54"))
            cup(x:3.08,z:-1.22,size:0.65,glaze:surface("E2D5BC",0.25,rough:0.28))
            let notebook = box(1.94,0.12,2.7,-3.25,0.066,-1.7,fabric("8E785C"),0.06)
            notebook.eulerAngles.y = -0.24
        case .tracingDesk:
            elevation = 1.16
            desk(surface("CAD4D1",0.42,rough:0.37))
            let grid = surface("859991",0.25)
            for i in -10...10 {
                let n = CGFloat(i)*0.67
                box(0.014,0.007,16,n,0.003,0,grid)
                box(22,0.007,0.014,0,0.003,n,grid)
            }
            let ruler = box(0.62,0.065,6.1,-2.88,0.038,0.1,aluminium)
            for i in 0..<37 {
                let tick = box(i.isMultiple(of:4) ? 0.28 : 0.13,0.009,0.018,0,0,0,carbon)
                tick.removeFromParentNode(); ruler.addChildNode(tick)
                tick.position = SCNVector3(-0.15,0.036,-2.70+CGFloat(i)*0.15)
            }
            ruler.eulerAngles.y = 0.13
        case .testKitchen:
            elevation = 0.28
            desk(stone("D3C9B5"))
            tiles(surface("8BA79B",0.4,rough:0.24),at:-4.4,width:2.05,height:1)
            folio(width:3.65,angle:20 * .pi/180,yaw:-31 * .pi/180,fabric:wood())
            let lemon = surface("DEAE35",0.05,rough:0.62)
            for (x,z,rotation) in [(3.22,-0.8,0.2),(3.74,-1.5,-0.4)] {
                oval(x,0.38,z,0.56,0.39,0.40,lemon).eulerAngles.y = rotation
            }
            let board = box(2.7,0.13,3.15,-3.6,0.07,-1.4,wood(),0.065)
            board.eulerAngles.y = -0.24
        case .railWindow:
            elevation = 0.51
            box(8.2,0.19,6.3,0,-0.10,0.25,wood(),0.09)
            let lining = fabric("73777A")
            let wall = NSBezierPath(rect:CGRect(x:-14,y:-6,width:28,height:18))
            wall.appendRoundedRect(CGRect(x:-4.05,y:-0.22,width:8.1,height:4.75),xRadius:0.67,yRadius:0.67)
            wall.windingRule = .evenOdd
            _ = profile(wall,0.38,0,0,-3.37,lining)
            box(24,10,0.14,0,2,-5.6,surface("AAC5CE",0.26))
            for (i,hex) in ["98A9A3","80998B","587668"].enumerated() {
                let t = CGFloat(i)
                _ = sheet(points((-10,0.62-t*0.52),(-4,3.2-t*0.74),(3,-1.5+t*0.15),(10,1.2-t*0.65)),
                          thickness:-4,depth:0.08,z:-5.1+t*0.31,material:surface(hex,0.16))
            }
            cup(x:3.0,z:-1.1,size:0.64,glaze:ivory)
        case .watercolour:
            elevation = 1.12
            desk(fabric("B3A798"))
            let tray = box(1.46,0.15,3.34,-3.18,0.08,0,ivory,0.07)
            let pigments = ["A14A31","CA8650","D5B85E","826C55","456B65","567A86","7D6481","454451"]
            for (i,hex) in pigments.enumerated() {
                let pan = box(0.54,0.08,0.60,0,0,0,surface(hex,0.06,rough:0.88),0.04)
                pan.removeFromParentNode(); tray.addChildNode(pan)
                pan.position = SCNVector3(i.isMultiple(of:2) ? -0.33 : 0.33,0.105,CGFloat(i/2)*0.76-1.14)
            }
            tray.eulerAngles.y = -0.12
            for i in 0..<2 {
                let x = Float(2.46)+Float(i)*0.21
                stem(from:SIMD3(x,0.07,1.65),to:SIMD3(x+0.35,0.07,-1.45),radius:0.052,material:wood())
                stem(from:SIMD3(x+0.35,0.07,-1.45),to:SIMD3(x+0.39,0.07,-1.82),radius:0.051,material:aluminium)
                oval(CGFloat(x)+0.41,0.068,-2,0.058,0.055,0.23,carbon)
            }
        case .darkroom:
            elevation = 1.03; desk(surface("3D3538",0.32))
            let film = surface("653827",0.18,rough:0.25)
            for side: CGFloat in [-1,1] {
                let x = side*2.76
                box(0.86,0.02,12,x,0.018,-0.2,film)
                for i in -7...7 {
                    let z = CGFloat(i)*0.74
                    box(0.64,0.012,0.62,x,0.035,z,carbon)
                    for dx:CGFloat in [-0.36,0.36] {
                        box(0.056,0.012,0.10,x+dx,0.036,z,ivory)
                        box(0.056,0.012,0.10,x+dx,0.036,z+0.32,ivory)
                    }
                }
            }
        case .hotelKey:
            elevation = 1.00; desk(wood(),angle:-0.17)
            let tag = oval(2.36,0.11,0.35,0.54,0.09,1.0,brass)
            tag.eulerAngles.y = 0.18
            _ = hoop(0.26,0.044,2.22,0.11,-0.82,brass)
            box(0.15,0.07,1.0,2.29,0.068,-1.55,aluminium)
            for i in 0..<3 { box(0.32,0.076,0.105,2.38,0.066,-1.59-CGFloat(i)*0.16,aluminium) }
            box(2.0,0.05,3.2,-3.3,0.03,-0.9,fabric("5A302F")).eulerAngles.y = 0.22
        case .airwaves:
            elevation = 0.22; floatingSet(0.50)
            let red = surface("C05644",0.15,metal:0.23)
            for i in 0..<25 {
                let x = CGFloat(i-12)*0.42, h = 0.42+2.95*abs(sin(x*1.04)*cos(x*0.39))
                box(0.17,h,0.14,x,2.5,-3.55,red,0.075)
            }
            box(15,0.13,1.2,0,-0.50,-1.5,carbon)
        case .quartz:
            floatingSet(0.73)
            let crystal = surface("8DAAB0",0.47,metal:0.45,rough:0.16)
            for (x,h,z,tilt) in [(-3.3,4.3,-1.0,0.30),(-2.52,2.7,-1.3,0.13),(3.27,3.45,-1.9,-0.31),(4.24,5.0,-2.9,-0.18)] {
                let body = SCNCylinder(radius:0.62,height:h); body.radialSegmentCount = 6
                let node = put(body,crystal,x,h/2-0.7,z); node.eulerAngles.z = tilt
                let cap = SCNCone(topRadius:0,bottomRadius:0.62,height:1.05); cap.radialSegmentCount = 6
                let tip = SCNNode(geometry:cap); cap.firstMaterial = crystal; tip.position.y = h/2+0.525
                node.addChildNode(tip)
            }
        case .cloister:
            floatingSet(0.24); keyPosition = SCNVector3(6,8,2)
            let limestone = stone("DABBA2")
            for i in -2...2 {
                let x = CGFloat(i)*4.4, r:CGFloat = 1.80, wall = NSBezierPath()
                wall.move(to:CGPoint(x:-2.23,y:-1)); wall.line(to:CGPoint(x:-r,y:-1)); wall.line(to:CGPoint(x:-r,y:2.5))
                wall.appendArc(withCenter:CGPoint(x:0,y:2.5),radius:r,startAngle:180,endAngle:0,clockwise:true)
                wall.line(to:CGPoint(x:r,y:-1)); wall.line(to:CGPoint(x:2.23,y:-1))
                wall.line(to:CGPoint(x:2.23,y:8)); wall.line(to:CGPoint(x:-2.23,y:8)); wall.close()
                _ = profile(wall,1.15,x,0,-4.3,limestone)
            }
        case .helix:
            floatingSet(0.8)
            _ = membrane(columns:112,rows:16,material:aluminium) { u,v in
                let theta = u*6.1-0.75, radius = 2.7+v*0.62
                return SIMD3(Float(radius*cos(theta)),Float(-0.85+7*u+v*0.42),Float(-3.5+radius*sin(theta)))
            }
        case .draftingMat:
            elevation = 1.09; desk(fabric("36574E"))
            let ink = surface("9CAB97",0.22)
            for i in -14...14 {
                let t = CGFloat(i)*0.5
                box(0.016,0.008,15,t,0.006,0,ink); box(20,0.008,0.016,0,0.006,t,ink)
            }
            for i in 0..<3 { _ = hoop(0.65+CGFloat(i)*0.28,0.016,3.05,0.03,-1.1,ivory) }
            box(0.28,0.11,4.8,-2.64,0.065,-0.2,aluminium).eulerAngles.y = 0.28
        case .contours:
            floatingSet(0.48)
            for i in 0..<11 {
                let n = CGFloat(i), rock = surface(i.isMultiple(of:2) ? "9A9E89" : "BAB7A0",0.39)
                let ridge = sheet(points((-9,-0.48+n*0.32),(-4,0.7+n*0.36),(-3,0.0+n*0.12),(8,2.2+n*0.26)),
                              thickness:0.24,depth:0.48,z:-1.95-n*0.24,material:rock)
                ridge.eulerAngles.y = -0.22
            }
        case .concertina:
            floatingSet(0.42)
            for i in 0..<15 {
                let n = CGFloat(i), page = box(1.21,4.9,0.065,-7+n*0.89,2.15,-3.45,ivory)
                page.eulerAngles.y = i.isMultiple(of:2) ? 0.73 : -0.73
            }
            box(0.14,5.16,1.4,-7.45,2.18,-3.45,fabric("A56150"))
        case .chessClub:
            elevation = 0.27; desk(wood())
            let dark = wood(), light = stone("D0C5AD")
            for row in 0..<8 {
                for col in 0..<8 {
                    box(1.37,0.053,1.37,CGFloat(col)*1.37-4.80,-0.0265,CGFloat(row)*1.37-4.80,(row+col).isMultiple(of:2) ? light : dark)
                }
            }
            for x:CGFloat in [-4.80,4.80] {
                round(0.32,0.12,x,0.09,-2.1,carbon)
                put(SCNCone(topRadius:0.11,bottomRadius:0.26,height:0.55),carbon,x,0.40,-2.1)
                oval(x,0.76,-2.1,0.21,0.21,0.21,carbon)
            }
        case .swatchBar:
            elevation = 0.44; desk(fabric("C5BBAD"))
            for (i,hex) in ["C25D4B","DA9E56","DEC970","719C89","609399","867099"].enumerated() {
                let fan = box(1.05,0.052,3.35,-5.03+CGFloat(i)*0.13,0.03+CGFloat(i)*0.055,-0.1,surface(hex,0.11),0.026)
                fan.eulerAngles.y = -0.68+CGFloat(i)*0.21
                box(2.13,3.35,0.05,-6.3+CGFloat(i)*2.24,2.2,-5.85,surface(hex,0.11))
            }
        case .pianoRoom:
            elevation = 0.38; desk(wood())
            let felt = fabric("352A31")
            box(22,0.26,2.35,0,0.12,-4.95,felt)
            for i in -16...16 {
                let x = CGFloat(i)*0.46
                box(0.448,0.135,1.64,x,0.30,-4.68,ivory)
                if ![2,6].contains((i+21)%7) { box(0.22,0.22,0.95,x+0.23,0.44,-4.99,carbon) }
            }
            for i in 0..<12 { box(0.27,6,0.43,-6+CGFloat(i)*1.08,3,-6.65,wood()) }
        case .stacks:
            elevation = 0.29; desk(wood())
            for shelf in 0..<2 {
                let y = CGFloat(shelf)*3
                box(21,0.18,2,0,y-0.09,-5.7,wood())
                for i in 0..<26 {
                    let t = CGFloat(i), h = 1.8+0.62*abs(sin(t*2.2+y))
                    let spine = fabric(["675647","867E69","566F67","8A6054"][(i+shelf)%4])
                    box(0.40,h,1.08,-6.75+t*0.53,y+h/2,-5.57,spine)
                    box(0.28,0.042,0.024,-6.75+t*0.53,y+h*0.75,-5.02,brass)
                }
            }
        case .espressoBar:
            elevation = 0.38; desk(stone("BDAC97"))
            tiles(surface("8E6661",0.27,rough:0.24),at:-5.8,width:1.45,height:1.45)
            cup(x:4.92,z:-0.34,size:0.76,glaze:ivory)
            round(0.54,1.34,-4.45,0.67,-2.4,aluminium)
            _ = hoop(0.44,0.056,-4.45,1.36,-2.4,carbon)
        case .scaleModel:
            elevation = 0.38; desk(wood())
            for i in 0..<8 {
                let n = CGFloat(i), h = 1+abs(cos(n*1.7))*2.1
                box(0.86,h,1.24,-5.1+n*1.48,h/2,-4.65-0.45*sin(n),ivory,0.025)
            }
            for i in 0..<3 {
                let x: CGFloat = -4.4+CGFloat(i)*0.45
                round(0.035,0.55,x,0.28,-1.75,brass)
                oval(x,0.77,-1.75,0.23,0.35,0.22,stone("929B79"))
            }
        case .editingBay:
            elevation = 0.31; desk(fabric("373D44"))
            reel(x:-4.48,z:-4.50,radius:1.60,material:aluminium)
            reel(x:4.38,z:-4.30,radius:1.31,material:aluminium)
            let marker = box(3.1,0.12,1.88,3.95,0.075,2,carbon)
            marker.eulerAngles.y = -0.33
            for i in 0..<5 {
                let slash = box(0.30,0.012,0.24,0,0,0,ivory)
                slash.removeFromParentNode(); marker.addChildNode(slash)
                slash.position = SCNVector3(-1.12+CGFloat(i)*0.50,0.066,-0.70); slash.eulerAngles.y = -0.40
            }
        case .typeCase:
            elevation = 0.19; desk(wood())
            let oak = wood()
            box(21,10,0.2,0,4,-5.95,fabric("72604F"))
            for i in -5...5 { box(0.11,8,0.74,CGFloat(i)*1.55,3.0,-5.52,oak) }
            for i in 0..<6 { box(20,0.12,0.74,0,CGFloat(i)*1.24-0.8,-5.52,oak) }
            for (i,glyph) in ["R","A","S","G"].enumerated() {
                let type = SCNText(string:glyph,extrusionDepth:0.09)
                type.font = NSFont(name:"Georgia-Bold",size:1.1); type.flatness = 0.016
                put(type,brass,-5.92+CGFloat(i)*3.1,0.52,-5.28)
            }
        case .lampStudio:
            elevation = 0.20; desk(stone("B8B7A7"))
            round(0.74,0.13,4.48,0.075,-1.85,brass)
            stem(from:SIMD3(4.48,0.14,-1.85),to:SIMD3(5.08,2.6,-1.85),radius:0.067,material:brass)
            stem(from:SIMD3(5.08,2.6,-1.85),to:SIMD3(4.25,3.65,-1.85),radius:0.067,material:brass)
            let shade = SCNCone(topRadius:0.22,bottomRadius:0.70,height:0.72)
            put(shade,surface("627D73",0.32,metal:0.24),3.99,3.45,-1.85).eulerAngles.z = -0.60
            tiles(surface("B3BAAA",0.34),at:-6.3,width:3.3,height:2.3)
        case .screeningRoom:
            elevation = 0.16; desk(fabric("313036"))
            let velvet = fabric("713C43")
            for side:CGFloat in [-1,1] {
                _ = membrane(columns:64,rows:16,material:velvet) { u,v in
                    let spread = side*(3.1+3.8*u+0.46*sin(v*4))
                    return SIMD3(Float(spread),Float(-0.5+v*9),Float(-4.4+0.32*cos(u*39)))
                }
            }
            let bias = surface("A3ADB9",0.26)
            box(12,5.65,0.10,0,3.10,-6.8,bias)
        case .lightGrid:
            elevation = 0.12; desk(surface("40515A",0.38,metal:0.50))
            let luminaire = surface("CBDCDF",0.28,rough:0.28)
            luminaire.emission.contents = NSColor(hex:"66868B")
            for i in -4...4 {
                let x = CGFloat(i)*1.56
                let light = box(0.075,0.07,9.2,x,6.18,-4.6,luminaire)
                light.eulerAngles.x = 0.22
                box(0.11,6.45,0.11,x,3.23,-8.99,aluminium)
            }
            for i in 0..<4 { box(18,0.09,0.09,0,5.52+CGFloat(i)*0.23,-8.1+CGFloat(i)*1.16,aluminium) }
        case .colorMill:
            elevation = 0.36
            desk(surface("C4AEB7",0.46))
            for (i,hex) in ["C48570","D5BA76","7CA9AA","968BAF"].enumerated() {
                let t = CGFloat(i), mat = surface(hex,0.13,rough:0.66)
                let rollMesh = SCNTube(innerRadius:0.20,outerRadius:0.68,height:10.9)
                rollMesh.radialSegmentCount = 100
                let roll = put(rollMesh,mat,0.75,0.70+t*1.40,-5.88+t*0.04)
                roll.eulerAngles = SCNVector3(0,0.49,1.57)
                let coreMesh = SCNTube(innerRadius:0.16,outerRadius:0.20,height:11.04)
                coreMesh.radialSegmentCount = 72
                let core = put(coreMesh,brass,0.75,roll.position.y,roll.position.z)
                core.eulerAngles = roll.eulerAngles
            }
        case .banquette:
            elevation = 0.36
            let velvet = fabric("77916B")
            for i in 0..<11 {
                box(1.40,3.85,0.95,-7+CGFloat(i)*1.37,1.15,-5.35,velvet,0.45)
            }
            round(6.55,0.36,0,-0.18,-0.1,stone("C4B7A1"))
            round(6.51,0.055,0,-0.38,-0.1,brass)
            floorOffset = -2.0
        case .listeningBar:
            elevation = 0.34; desk(wood(),angle:-0.10)
            let vinyl = surface("17191B",0.08,metal:0.45,rough:0.28)
            for i in 0..<2 {
                let x: CGFloat = i == 0 ? -4.25 : 4.15, y: CGFloat = i == 0 ? 2.15 : 1.1
                let disc = round(2.17,0.09,x,y,-4.65,vinyl)
                disc.eulerAngles.x = 1.44
                for j in 1..<15 {
                    let groove = hoop(0.76+CGFloat(j)*0.09,0.009,x,y,-4.65,carbon)
                    groove.removeFromParentNode(); disc.addChildNode(groove); groove.position = SCNVector3(0,0.045,0)
                }
                let label = round(0.69,0.012,0,0,0,i == 0 ? brass : ivory)
                label.removeFromParentNode(); disc.addChildNode(label); label.position.y = 0.055
            }
        case .greenhouse:
            elevation = 0.38; desk(stone("AFB6A4"))
            let frame = surface("638373",0.28,metal:0.55)
            for i in -2...2 {
                let mullion = box(0.11,11,0.17,CGFloat(i)*3.15,3.8,-5.9,frame)
                mullion.eulerAngles.z = -0.14
            }
            box(24,0.14,0.18,0,4.4,-5.8,frame)
            let leaf = surface("4F6D43",0.20,rough:0.44)
            oliveSprig(side:-1,material:leaf,wood:frame)
            oliveSprig(side:1,material:leaf,wood:frame)
        case .mixingRoom:
            elevation = 0.38; desk(fabric("34353F"))
            for side: CGFloat in [-1,1] {
                let x = side*4.72
                box(2.12,3.6,1.4,x,1.82,-4.3,carbon,0.16)
                for (r,y) in [(0.73,1.36),(0.27,2.85)] {
                    let driver = round(r,0.12,x,y,-3.53,carbon)
                    driver.eulerAngles.x = .pi/2
                    let surround = hoop(r,0.046,x,y,-3.46,aluminium)
                    surround.eulerAngles.x = .pi/2
                    oval(x,y,-3.43,r*0.38,r*0.38,0.13,carbon)
                }
            }
        case .concreteLight:
            elevation = 0.29; desk(stone("B3A895"))
            let cast = stone("ADAB9D")
            for i in 0..<4 {
                let beam = box(1.55,14,1.65,-6.1+CGFloat(i)*3.8,4,-6.25,cast,0.055)
                beam.eulerAngles.z = -0.46
            }
            keyPosition = SCNVector3(6,7,1)
        case .stillLife:
            elevation = 0.14; desk(wood())
            for (x,r,h,hex) in [(-4.65,0.92,1.65,"A8664B"),(4.7,1.10,1.05,"B4AA90"),(5.5,0.64,2.1,"81715F")] {
                let glaze = surface(hex,0.22,rough:0.27)
                oval(x,h*0.47,-2.55,r,h*0.54,r,glaze)
                round(r*0.41,h*0.29,x,h*0.99,-2.55,glaze)
                round(r*0.32,0.015,x,h*1.14,-2.55,carbon)
            }
        case .printShop:
            elevation = 0.18; desk(surface("D5CDBE",0.30))
            for (i,hex) in ["3F6B79","CE774C","DAB858"].enumerated() {
                let x = -5.0+CGFloat(i)*4.5, y = 3.7+CGFloat(i%2)*1.2
                let stock = box(4.3,5.75,0.04,x,y,-4.6,ivory)
                let ink = surface(hex,0.10,rough:0.83)
                let disc = round(1.79,0.018,x,y+0.3,-4.55,ink)
                disc.eulerAngles.x = .pi/2
                box(3.55,0.22,0.02,x,y-1.89,stock.position.z+0.05,ink)
            }
        case .gradingSuite:
            elevation = 0.13; desk(surface("34343D",0.32,rough:0.45))
            for i in 0..<21 {
                let t = CGFloat(i)
                let baffle = box(0.26,10,0.86,-8+t*0.8,3,-4.6,fabric("393842"),0.065)
                baffle.eulerAngles.y = -0.50
            }
            let rail = surface("ECC79D",0.12,metal:0.12)
            rail.emission.contents = NSColor(hex:"C68A52")
            box(24,0.065,0.12,0,1.42,-4.03,rail)
        case .alloyVault:
            elevation = 0.20; desk(surface("84939C",0.46,metal:0.68,rough:0.26))
            let steel = surface("929B9D",0.43,metal:0.75,rough:0.30)
            for i in 0..<9 {
                let t = CGFloat(i)
                let cowl = sheet(points((-10,7-t*0.45),(-1.6,9-t*0.38),(4.1,4.6-t*0.53),(10,4.8-t*0.62)),
                                 thickness:0.16,depth:1.4,z:-5.1+t*0.14,material:steel)
                cowl.eulerAngles.y = -0.24
            }
        }
    }
}
