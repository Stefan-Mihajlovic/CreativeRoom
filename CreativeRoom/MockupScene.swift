import AppKit
import SceneKit
import Metal
import ImageIO
import CoreImage
import SwiftUI

/// Artist-authored device meshes, converted to native USDZ with original materials.
final class MockupScene {
    let scene = SCNScene()
    let camera = SCNNode()
    let rig = SCNNode()
    private(set) var devices: [SCNNode] = []
    private(set) var recipe: MockupRecipe
    private(set) var modelLoadFailed = false
    private static let cacheLock = NSRecursiveLock()
    private let textureLimit: Int
    private var fittedExtent: Double?
    private var fittedCenter = SCNVector3Zero
    private static var assetCache: [String:SCNScene] = [:]

    init(_ recipe: MockupRecipe, textureLimit: Int = 2048) {
        self.recipe = recipe
        self.textureLimit = textureLimit
        SCNTransaction.begin(); SCNTransaction.disableActions = true
        defer { SCNTransaction.commit() }
        scene.rootNode.addChildNode(rig)
        camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = 4.2 / recipe.zoom
        camera.camera?.zNear = 0.1; camera.camera?.zFar = 100
        camera.position = SCNVector3(0,0,18)
        scene.rootNode.addChildNode(camera)
        if recipe.photoScene != nil {
            scene.background.contents = try? Self.photograph(recipe,longEdge:min(1254,textureLimit))
            camera.camera?.wantsHDR = false
            return
        }
        let lighting = recipe.signatureSet?.softboxes ?? (key:1.0, fill:1.0, rim:1.0, ambient:1.0)
        scene.lightingEnvironment.contents = Self.environmentMap(rotation:recipe.rendering.environmentRotation)
        scene.lightingEnvironment.intensity = lighting.ambient * recipe.rendering.environment * recipe.light
        light(.area,at:SCNVector3(-5,7,8),intensity:700*recipe.rendering.key*lighting.key*recipe.light,color:"FFFFFF")
        light(.area,at:SCNVector3(5,1,6),intensity:500*recipe.rendering.fill*lighting.fill*recipe.light,color:"F0F3FF")
        light(.area,at:SCNVector3(2,5,-5),intensity:900*recipe.rendering.rim*lighting.rim*recipe.light,color:"FFFFFF")
        camera.camera?.wantsHDR = true
        camera.camera?.wantsExposureAdaptation = false
        camera.camera?.exposureOffset = recipe.rendering.exposure
        camera.camera?.averageGray = 0.18
        camera.camera?.whitePoint = 1
        camera.camera?.contrast = recipe.rendering.contrast
        camera.camera?.saturation = recipe.rendering.saturation
        camera.camera?.vignettingIntensity = recipe.rendering.vignette
        camera.camera?.vignettingPower = 1.5
        camera.camera?.screenSpaceAmbientOcclusionIntensity = 0.45
        camera.camera?.screenSpaceAmbientOcclusionRadius = 0.15
        for index in 0..<recipe.deviceCount {
            let image = recipe.screen(index * recipe.screensPerDevice).flatMap { NSImage(data:$0) } ?? Self.sampleScreen(recipe,index:index,size:recipe.device.screenSize)
            let phone = device(recipe.device, screen:image, screenIndex:index * recipe.screensPerDevice, textureLimit:textureLimit)
            phone.name = "device-\(index)"
            if recipe.deviceCount == 2 {
                let width = recipe.device.size.width * (recipe.device.isLaptop ? 1.35 : 1)
                phone.position = SCNVector3(index == 0 ? -width*0.42 : width*0.42, index == 0 ? 0.38 : -0.3, index == 0 ? -0.6 : 0.6)
                phone.eulerAngles.y = index == 0 ? -0.14 : 0.16
                phone.scale = SCNVector3(0.83,0.83,0.83)
            }
            if recipe.arrangement == .showcase && index == 0 { phone.eulerAngles.y += .pi }
            if recipe.arrangement == .stacked {
                phone.position = SCNVector3(index == 0 ? -0.6 : 0.6,index == 0 ? 0.6 : -0.9,index == 0 ? 0.6 : -0.8)
                phone.eulerAngles.y = index == 0 ? -0.08 : .pi-0.2
                if recipe.device.isLaptop {
                    // Laptop bases occupy real depth. Separate the meshes in Z while
                    // overlapping their projections, rather than intersecting the lids.
                    phone.position = SCNVector3(index == 0 ? -0.4 : 0.5,index == 0 ? 1.2 : -1.2,index == 0 ? 4 : -4)
                    phone.eulerAngles.y = index == 0 ? -0.08 : 0.3
                }
            }
            if recipe.arrangement == .landscape && !recipe.device.isLaptop { phone.eulerAngles.z = -.pi/2 }
            rig.addChildNode(phone); devices.append(phone)
        }
        environment()
        applyBackdrop(recipe)
        // Soft studio shadow is independent of the exported alpha background.
        if !recipe.transparent && !recipe.arrangement.hasSet {
            let shadow = SCNPlane(width:6.5,height:1.5)
            let node = SCNNode(geometry:shadow)
            node.position = SCNVector3(0,-3.4,-2)
            shadow.firstMaterial = material(Self.shadow(),metal:0,rough:1,constant:true)
            shadow.firstMaterial?.writesToDepthBuffer = false
            scene.rootNode.addChildNode(node)
        }
        pose(recipe)
    }
    // Bind only set materials to the Studio paint. Imported device materials have
    // independent finishes and may be shared by several instances of a model.
    private var sweepSurface: SCNMaterial?
    private var setColors: [(NSColor) -> Void] = []

    private func applyBackdrop(_ recipe: MockupRecipe) {
        let paint = recipe.backgroundFill
        let backdrop: Any
        if paint.kind == .solid, let stop = paint.stops.first, stop.alpha == 1, paint.opacity ?? 1 == 1,
           paint.hidden != true, paint.blend ?? .normal == .normal {
            backdrop = NSColor(hex:stop.hex)
        } else {
            backdrop = Self.background(recipe,limit:textureLimit)
        }
        scene.background.contents = recipe.transparent ? NSColor.clear : backdrop
        sweepSurface?.diffuse.contents = backdrop
        guard !setColors.isEmpty else { return }
        let tint: NSColor
        if !recipe.hasCustomBackgroundPaint {
            tint = NSColor(hex:recipe.backdrop.colors[1])
        } else if paint.kind == .solid, let stop = paint.stops.first {
            tint = stop.color
        } else {
            // Sample the rendered fill so gradients, patterns, and imported images
            // supply the same palette as the visible background.
            let sample = (backdrop as? NSImage)?.representations.compactMap { $0 as? NSBitmapImageRep }.first?.cgImage
            if let sample {
                let input = CIImage(cgImage:sample)
                let average = input.applyingFilter("CIAreaAverage",parameters:[kCIInputExtentKey:CIVector(cgRect:input.extent)])
                var rgba = [UInt8](repeating:0,count:4)
                Self.photoContext.render(average,toBitmap:&rgba,rowBytes:4,bounds:CGRect(x:0,y:0,width:1,height:1),
                                         format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB))
                let alpha = CGFloat(max(1,rgba[3]))
                tint = NSColor(srgbRed:min(1,CGFloat(rgba[0])/alpha),green:min(1,CGFloat(rgba[1])/alpha),
                               blue:min(1,CGFloat(rgba[2])/alpha),alpha:1)
            } else { tint = NSColor(hex:recipe.backdrop.colors[1]) }
        }
        for apply in setColors { apply(tint) }
    }

    // Hull points come from the actual USD vertices, including laptop feet,
    // camera bumps and display stands. Visible meshes retain their full detail.
    private static let deviceHulls: [String:[SIMD3<Float>]] = {
        guard let url = Bundle.main.url(forResource:"device-hulls",withExtension:"json",subdirectory:"MockupAssets"),
              let data = try? Data(contentsOf:url),
              let values = try? JSONDecoder().decode([String:[[Float]]].self,from:data) else { return [:] }
        return values.mapValues { $0.compactMap { $0.count == 3 ? SIMD3($0[0],$0[1],$0[2]) : nil } }.filter { !$0.value.isEmpty }
    }()
    private var hull: [SIMD3<Float>] = []
    private var deckHeight: Float = 0
    private var elevation: CGFloat = 0
    private var lastGroundedAngles: SIMD3<Float>?
    private var contactShadow: SCNNode?
    private var deskDock: SCNNode?

    private func applyFabricOrStone(_ material:SCNMaterial, resource:String, repeatSize:CGFloat, relief:CGFloat) {
        for (property,suffix) in [(material.multiply,"Diffuse"),(material.normal,"nor_gl"),(material.roughness,"Rough")] {
            guard let url = Bundle.main.url(forResource:resource+"-"+suffix,withExtension:"jpg",subdirectory:"MockupAssets") else { continue }
            property.contents = url
            property.wrapS = .repeat; property.wrapT = .repeat
            property.mipFilter = .linear; property.maxAnisotropy = 8
        }
        material.normal.intensity = relief
        // Use stage units. Native box UVs stretch the entire scan over each face,
        // making the edge of a thin slab look like a squashed photograph.
        material.shaderModifiers = [.geometry:"""
            float3 p = _geometry.position.xyz / \(Double(repeatSize));
            float3 n = abs(_geometry.normal);
            _geometry.texcoords[0] = n.y > max(n.x,n.z) ? p.xz : (n.x > n.z ? p.zy : p.xy);
            """]
    }

    private func environment() {
        let layout = recipe.arrangement
        guard layout.hasSet else { return }
        let set = SCNNode()
        set.name = "studio-set"
        scene.rootNode.addChildNode(set)
        let (lo,hi) = rig.boundingBox
        hull = Self.deviceHulls[recipe.device.assetName] ?? [lo.x,hi.x].flatMap { x in
            [lo.y,hi.y].flatMap { y in [lo.z,hi.z].map { SIMD3(Float(x),Float(y),Float($0)) } }
        }
        let bodyWidth = CGFloat(hull.map(\.x).max()! - hull.map(\.x).min()!)
        let bodyDepth = CGFloat(hull.map(\.z).max()! - hull.map(\.z).min()!)
        deckHeight = hull.map(\.y).min()!
        let deck = CGFloat(deckHeight)
        let family = recipe.device.studioFamily
        let width:CGFloat, depth:CGFloat
        switch family {
        case .phone: width = bodyWidth+1.75; depth = 2.85; elevation = 0.14
        case .tablet: width = bodyWidth+1.85; depth = 3.65; elevation = 0.22
        case .foldable: width = bodyWidth+1.55; depth = 4.4; elevation = 0.17
        case .laptop:
            let diagonal = hypot(bodyWidth,bodyDepth)
            width = diagonal+0.9; depth = diagonal+0.55; elevation = 0.28
        case .display: width = bodyWidth+1.5; depth = bodyDepth+2.05; elevation = 0.10
        }
        if layout == .desk { elevation += 0.075 }
        if let shot = recipe.signatureSet {
            let builder = MockupSetBuilder(texture:applyFabricOrStone)
            builder.build(shot)
            elevation = builder.elevation
            builder.root.name = shot.rawValue
            builder.root.position.y = deck
            set.addChildNode(builder.root)
            setColors.append(contentsOf:builder.paintBindings)
            if !recipe.transparent {
                let sweep = material(NSColor.white,rough:0.86)
                sweep.multiply.contents = NSColor(white:0.68,alpha:1)
                let cove = SCNNode(geometry:Self.cyclorama())
                cove.geometry?.firstMaterial = sweep
                cove.position.y = deck + builder.floorOffset - 0.02
                set.addChildNode(cove)
                sweepSurface = sweep
            }
            lightSet(set, deck:deck, keyPosition:builder.keyPosition, grounded:!builder.floating)
            return
        }
        let side = width/2
        let ground = deck - (layout == .terrace ? 1.55 : 0.76)

        func finish(_ base:String, tint amount:CGFloat, metal:CGFloat = 0, rough:CGFloat = 0.68) -> SCNMaterial {
            let original = NSColor(hex:base)
            let surface = material(original,metal:metal,rough:rough)
            setColors.append { tint in surface.diffuse.contents = original.blended(withFraction:amount,of:tint) ?? tint }
            return surface
        }
        @discardableResult func place(_ mesh:SCNGeometry, _ surface:SCNMaterial, _ x:CGFloat, _ y:CGFloat, _ z:CGFloat) -> SCNNode {
            mesh.firstMaterial = surface
            let node = SCNNode(geometry:mesh)
            node.position = SCNVector3(x,y,z); set.addChildNode(node)
            return node
        }
        @discardableResult func slab(_ w:CGFloat,_ h:CGFloat,_ d:CGFloat,_ x:CGFloat,_ y:CGFloat,_ z:CGFloat,
                                     _ surface:SCNMaterial, bevel:CGFloat = 0.05) -> SCNNode {
            let box = SCNBox(width:w,height:h,length:d,chamferRadius:min(bevel,h*0.48))
            box.chamferSegmentCount = 4
            return place(box,surface,x,y,z)
        }
        @discardableResult func drum(_ radius:CGFloat,_ height:CGFloat,_ x:CGFloat,_ y:CGFloat,_ z:CGFloat,_ surface:SCNMaterial) -> SCNNode {
            let cylinder = SCNCylinder(radius:radius,height:height)
            cylinder.radialSegmentCount = 96
            return place(cylinder,surface,x,y,z)
        }
        // An actual open arch has a lit reveal and parallax when the camera moves.
        func arch(_ radius:CGFloat, spring:CGFloat, depth:CGFloat, at x:CGFloat, z:CGFloat, surface:SCNMaterial) {
            let path = NSBezierPath()
            path.move(to:NSPoint(x:-18,y:ground-2)); path.line(to:NSPoint(x:-radius,y:ground-2))
            path.line(to:NSPoint(x:-radius,y:spring))
            path.appendArc(withCenter:NSPoint(x:0,y:spring),radius:radius,startAngle:180,endAngle:0,clockwise:true)
            path.line(to:NSPoint(x:radius,y:ground-2)); path.line(to:NSPoint(x:18,y:ground-2))
            path.line(to:NSPoint(x:18,y:17)); path.line(to:NSPoint(x:-18,y:17)); path.close()
            path.flatness = 0.015
            let shape = SCNShape(path:path,extrusionDepth:depth); shape.chamferRadius = 0.055
            let node = place(shape,surface,x,0,z)
            node.geometry?.materials = [surface,surface,surface,surface,surface]
        }

        let plaster = finish("B0A195",tint:0.67,rough:0.94)
        let limestone = finish("A98E72",tint:0.48,rough:0.8)
        applyFabricOrStone(plaster,resource:"Mineral",repeatSize:8.5,relief:0.20)
        applyFabricOrStone(limestone,resource:"Mineral",repeatSize:4.5,relief:0.48)
        let bronze = finish("8B6B4C",tint:0.18,metal:0.78,rough:0.29)
        let darkMetal = finish("26292F",tint:0.4,metal:0.62,rough:0.31)
        func platform(_ w:CGFloat,_ h:CGFloat,_ d:CGFloat,_ y:CGFloat,_ surface:SCNMaterial) {
            if family == .phone {
                drum(w/2,h,0,y,0,surface)
            } else {
                slab(w,h,d,0,y,0,surface,bevel:min(0.12,h/2))
            }
        }
        if layout != .podium && !recipe.transparent {
            let sweep = material(NSColor.white,rough:0.94)
            // Expose the sweep more conservatively than the device. A white studio
            // retains its shadows, while dark paper still picks up a grazing light.
            sweep.multiply.contents = NSColor(white:0.76,alpha:1)
            if layout == .orbit || layout == .nocturne || layout == .terrace {
                // A grazing stripbox on the curved paper. Keeping this on the set
                // avoids blooming the artwork on the device or baking it into its texture.
                let cool = layout == .orbit, basalt = layout == .terrace
                let wash = cool ? "0.08,0.18,0.22" : basalt ? "0.11,0.085,0.065" : "0.16,0.064,0.084"
                sweep.shaderModifiers = [.surface:"""
                    float3 p = (scn_node.inverseModelViewTransform * float4(_surface.position,1.0)).xyz;
                    float2 d = float2((p.x - \(cool ? "-2.2" : "3.3") + 0.35*p.y)*0.20,(p.y-5.8)*0.19);
                    _surface.emission.rgb += float3(\(wash)) * exp(-dot(d,d))*smoothstep(3.0,8.0,-p.z);
                    """]
            }
            sweepSurface = sweep
            place(Self.cyclorama(),sweep,0,ground,0)
        }
        switch layout {
        case .podium:
            platform(width,0.14,depth,deck-0.6,darkMetal)
            platform(width+0.18,0.46,depth+0.18,deck-0.30,limestone)
            platform(width+0.18,0.075,depth+0.18,deck-0.0375,limestone)
        case .gallery:
            arch(max(4.25,side+1.4),spring:0.55,depth:0.72,at:width*0.27,z:-depth/2-3.5,surface:plaster)
            // A recessed bank of flutes is visible through the far side of the opening.
            let flutes = finish("9A8878",tint:0.58)
            for i in 0..<11 {
                drum(0.14,12,side+2.44+CGFloat(i)*0.28,2,-depth/2-4.8,flutes)
            }
            slab(width+1.1,0.24,depth+0.5,-0.2,ground+0.12,0,limestone,bevel:0.05)
            slab(width-0.12,0.09,depth-0.1,0,ground+0.28,0,bronze)
            slab(width,0.45,depth,0,deck-0.225,0,limestone,bevel:0.09)
        case .terrace:
            if let source = try? Self.modelSource("ScannedStone") {
                func outcrop(_ size:SCNVector3, x:CGFloat, top:CGFloat, z:CGFloat, turn:CGFloat) {
                    let group = SCNNode()
                    for child in source.rootNode.childNodes { group.addChildNode(child.clone()) }
                    group.enumerateChildNodes { node,_ in
                        guard let geometry = node.geometry?.copy() as? SCNGeometry else { return }
                        node.geometry = geometry
                        geometry.materials = geometry.materials.map { original in
                            let m = original.copy() as! SCNMaterial
                            m.lightingModel = .physicallyBased
                            m.metalness.contents = 0; m.roughness.contents = 0.8
                            // Keep the scan's cracks and irregular highlights under the mineral tint.
                            m.shaderModifiers = [.surface:"float v = dot(_surface.diffuse.rgb,float3(0.2126,0.7152,0.0722)); _surface.diffuse.rgb = float3(0.19 + 0.84*v);"]
                            setColors.append { tint in m.multiply.contents = NSColor(hex:"C9BAAC").blended(withFraction:0.50,of:tint) }
                            return m
                        }
                    }
                    let (lo,hi) = group.boundingBox
                    group.pivot = SCNMatrix4MakeTranslation((lo.x+hi.x)/2,hi.y,(lo.z+hi.z)/2)
                    group.scale = SCNVector3(size.x/max(0.001,hi.x-lo.x),size.y/max(0.001,hi.y-lo.y),size.z/max(0.001,hi.z-lo.z))
                    group.eulerAngles.y = turn; group.position = SCNVector3(x,top,z); set.addChildNode(group)
                }
                outcrop(SCNVector3(width*1.53,2.65,depth+0.7),x:-0.45,top:deck-0.09,z:-0.18,turn:0.25)
                outcrop(SCNVector3(6.7,6.6,4.0),x:width/2+2.95,top:2.55,z:-depth/2-4.6,turn:-0.85)
            }
            // A dressed top on the rough quarried base provides a level contact plane.
            slab(width,0.29,depth,0,deck-0.145,0,limestone,bevel:0.075)
        case .orbit:
            let glass = finish("789CA7",tint:0.46,metal:0.14,rough:0.12)
            glass.transparency = 0.40; glass.transparencyMode = .dualLayer
            let edge = finish("779CA1",tint:0.44,metal:0.68,rough:0.19)
            let bevel = finish("BBDBDB",tint:0.33,metal:0.42,rough:0.16)
            for (x,z,angle) in [(-side-2.35,-depth/2-3.3,-0.54),(side+2.2,-depth/2-4.1,0.62)] {
                let outline = NSBezierPath(roundedRect:NSRect(x:-2.05,y:-5.8,width:4.1,height:11.6),
                                           xRadius:1.95,yRadius:1.95)
                let pane = SCNShape(path:outline,extrusionDepth:0.25)
                pane.chamferRadius = 0.055
                let node = place(pane,glass,x,1.1,z)
                pane.materials = [glass,glass,edge,bevel,bevel]
                node.eulerAngles = SCNVector3(-0.08,angle,0.28)
            }
            platform(width+0.2,0.39,depth+0.2,deck-0.42,darkMetal)
            platform(width+0.36,0.23,depth+0.36,deck-0.115,edge)
        case .desk:
            let handheld = family == .tablet || family == .phone || family == .foldable
            let deskTop = deck - (handheld ? 0.16 : family == .laptop ? 0.046 : 0)
            let wood = material(NSColor(hex:"705441"),rough:0.65)
            for (property,asset) in [(wood.diffuse,"diffuse"),(wood.roughness,"roughness"),(wood.normal,"normal")] {
                property.contents = Bundle.main.url(forResource:"Walnut-"+asset,withExtension:"jpg",subdirectory:"MockupAssets")
                property.wrapS = .repeat; property.wrapT = .repeat
                property.contentsTransform = SCNMatrix4MakeScale(3,2,1)
            }
            wood.normal.intensity = 0.32
            wood.multiply.contents = NSColor(hex:"AA8160")
            slab(32,0.35,depth+7,0,deskTop-0.175,0.8,wood,bevel:0.09)
            let wainscot = finish("71685C",tint:0.65)
            for i in 0..<9 {
                let slat = slab(0.32,12,0.38,-side-3.1+CGFloat(i)*0.35,1.7,-depth/2-4.8,wainscot,bevel:0.035)
                slat.eulerAngles.y = 0.30
            }
            let textile = finish("817569",tint:0.48,rough:0.96)
            applyFabricOrStone(textile,resource:"Linen",repeatSize:1.35,relief:0.28)
            if handheld {
                // Anodized desktop cradle. The bottom edge sits on the top of
                // the base while the inclined rear piece supports the shell.
                let dock = SCNNode()
                set.addChildNode(dock)
                let dockWidth = bodyWidth * 0.68
                let base = SCNBox(width:dockWidth,height:0.16,length:1.03,chamferRadius:0.07)
                base.firstMaterial = darkMetal
                let foot = SCNNode(geometry:base)
                foot.position = SCNVector3(0,-0.08,-0.23)
                dock.addChildNode(foot)
                let support = SCNBox(width:dockWidth*0.76,height:0.85,length:0.10,chamferRadius:0.045)
                support.firstMaterial = darkMetal
                let back = SCNNode(geometry:support)
                back.eulerAngles.x = -0.24
                back.position = SCNVector3(0,0.40,-max(0.21,bodyDepth*0.55)-0.10)
                dock.addChildNode(back)
                deskDock = dock
            }
            if family == .display {
                // A low-profile keyboard sits in front of the stand in desk coordinates.
                let front = bodyDepth/2+1.03
                slab(3.4,0.09,1.09,0,deck+0.045,front,darkMetal)
                let keycap = SCNBox(width:0.18,height:0.045,length:0.18,chamferRadius:0.018)
                keycap.firstMaterial = material(NSColor(hex:"D8D5D0"),rough:0.53)
                for row in 0..<4 {
                    for column in 0..<15 where row < 3 || !(4...9).contains(column) {
                        let key = SCNNode(geometry:keycap)
                        key.position = SCNVector3(CGFloat(column-7)*0.216,deck+0.105,front+CGFloat(row)*0.228-0.34)
                        set.addChildNode(key)
                    }
                }
                slab(1.24,0.045,0.18,-0.105,deck+0.105,front+0.344,keycap.firstMaterial!)
                slab(1.24,0.07,0.96,2.54,deck+0.035,front,finish("B8B4AE",tint:0.17,metal:0.42,rough:0.34))
            } else if family == .laptop {
                slab(width+0.4,0.046,depth+0.1,0,deck-0.023,0,textile,bevel:0.018)
            } else {
                let bookWidth:CGFloat = family == .phone ? 2.48 : 2.25
                let journal = slab(bookWidth,0.16,bookWidth*1.32,-side-0.72,deskTop+0.106,-0.05,
                                   material(NSColor(hex:"D0BFA7"),rough:0.95))
                journal.eulerAngles.y = -0.22
                for y in [-0.09,0.09] {
                    let cover = SCNNode(geometry:SCNBox(width:bookWidth+0.07,height:0.034,length:bookWidth*1.32+0.07,chamferRadius:0.015))
                    cover.geometry?.firstMaterial = textile; cover.position.y = y; journal.addChildNode(cover)
                }
            }
            if family == .tablet || family == .foldable {
                let pen = SCNNode()
                let penLength:CGFloat = family == .tablet ? 3.85 : 2.9
                pen.position = SCNVector3(side-0.38,deskTop+0.068,depth/2-0.22)
                pen.eulerAngles = SCNVector3(0,-0.3,.pi/2)
                let barrel = SCNCylinder(radius:0.065,height:penLength)
                barrel.radialSegmentCount = 24
                pen.geometry = barrel; barrel.firstMaterial = material(NSColor(hex:"D8D4C9"),rough:0.46)
                let nib = SCNNode(geometry:SCNCone(topRadius:0.012,bottomRadius:0.065,height:0.19))
                nib.position.y = penLength/2+0.092; nib.geometry?.firstMaterial = bronze
                pen.addChildNode(nib); set.addChildNode(pen)
            } else {
                let cupScale:CGFloat = family == .phone ? 1.75 : family == .laptop ? 1.27 : 0.92
                let cupX = side + (family == .phone ? 0.97 : 0.55)
                let cupZ:CGFloat = family == .laptop ? -1.3 : -0.27
                let glaze = finish("BC987B",tint:0.63,rough:0.22)
                let cup = SCNTube(innerRadius:0.42,outerRadius:0.48,height:0.77)
                cup.radialSegmentCount = 72
                let vessel = place(cup,glaze,0,0.46,0)
                let handle = place(SCNTorus(ringRadius:0.245,pipeRadius:0.054),glaze,0.48,0.52,0)
                handle.eulerAngles.x = .pi/2
                let saucer = drum(0.69,0.08,0,0.04,0,glaze)
                let espresso = drum(0.417,0.02,0,0.73,0,material(NSColor(hex:"21120D"),rough:0.16))
                let service = SCNNode()
                for part in [vessel,handle,saucer,espresso] { service.addChildNode(part) }
                service.position = SCNVector3(cupX,deskTop,cupZ)
                service.scale = SCNVector3(cupScale,cupScale,cupScale)
                service.eulerAngles.y = 0.26
                set.addChildNode(service)
            }
        case .window:
            let sunlit = finish("C6AB92",tint:0.69,rough:0.93)
            // A soft-edged pattern across the plaster suggests light falling through timber shutters.
            applyFabricOrStone(sunlit,resource:"Mineral",repeatSize:9.5,relief:0.18)
            sunlit.shaderModifiers?[.surface] = """
                float3 p = (scn_node.inverseModelViewTransform * float4(_surface.position,1.0)).xyz;
                float beam = p.x + 0.68*p.y;
                float stripes = smoothstep(0.12,0.29,fract(beam/2.7)) * (1.0-smoothstep(0.73,0.91,fract(beam/2.7)));
                _surface.diffuse.rgb *= mix(float3(0.49,0.57,0.69),float3(1.12,1.02,0.91),stripes);
                """
            arch(max(3.9,side+0.9),spring:1.35,depth:0.55,at:side+2.3,z:-depth/2-4,surface:sunlit)
            let lower = slab(width+4,0.36,depth+1,-1.25,ground+0.18,0.4,plaster)
            lower.eulerAngles.y = -0.14
            let upper = slab(width+0.6,0.40,depth+0.45,0,deck-0.20,0,limestone)
            upper.eulerAngles.y = -0.14
        case .nocturne:
            let halo = finish("D89E66",tint:0.29,metal:0.42,rough:0.24)
            setColors.append { tint in halo.emission.contents = NSColor(hex:"E8AA76").blended(withFraction:0.35,of:tint) }
            let ring = SCNTorus(ringRadius:max(4.65,side+2),pipeRadius:0.035)
            ring.ringSegmentCount = 160
            let node = place(ring,halo,-width*0.34,0.15,-depth/2-2.95)
            node.eulerAngles = SCNVector3(1.28,-0.22,0.08)
            let wall = slab(16,16,0.18,-width*0.93,3.9,-depth/2-4.45,finish("4B4052",tint:0.50,metal:0.48,rough:0.43))
            wall.eulerAngles.z = 0.14
            platform(width+0.36,0.55,depth+0.36,deck-0.36,darkMetal)
            platform(width+0.36,0.06,depth+0.36,deck-0.055,bronze)
            platform(width+0.36,0.035,depth+0.36,deck-0.0175,darkMetal)
        default: break
        }

        lightSet(set, deck:deck, keyPosition:SCNVector3(-6,7,5), grounded:true)
    }

    private func lightSet(_ set:SCNNode, deck:CGFloat, keyPosition:SCNVector3, grounded:Bool) {
        if grounded {
            let contact = SCNNode(geometry:SCNPlane(width:1,height:1))
            let shadow = material(Self.shadow(),rough:1,constant:true)
            shadow.writesToDepthBuffer = false
            contact.geometry?.firstMaterial = shadow
            contact.castsShadow = false; contact.renderingOrder = 2
            contact.eulerAngles.x = -.pi/2
            set.addChildNode(contact)
            contactShadow = contact
        }
        let key = SCNNode()
        key.name = "environment-key"; key.light = SCNLight(); key.light?.type = .spot
        key.light?.intensity = 1375 * recipe.rendering.key * recipe.light
        key.light?.spotInnerAngle = 42; key.light?.spotOuterAngle = 82
        key.light?.castsShadow = true; key.light?.shadowRadius = recipe.arrangement == .window ? 5 : 9
        key.light?.shadowSampleCount = 16; key.light?.shadowMapSize = CGSize(width:2048,height:2048)
        key.light?.shadowColor = NSColor.black.withAlphaComponent(0.44)
        if let shot = recipe.signatureSet {
            switch shot {
            case .greenhouse, .bookbinder, .concreteLight, .stillLife, .banquette:
                // Project soft window divisions from the key, so their light
                // falls across both the set and the device as the pose changes.
                key.light?.gobo?.contents = Self.windowLight
                key.light?.color = NSColor(hex:"FFE4C6")
                key.light?.spotInnerAngle = 26
                key.light?.spotOuterAngle = 69
            case .soundDock, .listeningBar, .saddleFold:
                key.light?.color = NSColor(hex:"FFE3C8")
                key.light?.spotInnerAngle = 18
                key.light?.spotOuterAngle = 53
            default: break
            }
        }
        key.position = keyPosition; key.look(at:SCNVector3(0,deck,-1))
        scene.rootNode.addChildNode(key)
    }

    // A continuous photographic sweep: flat foreground, quarter-circle cove,
    // then a vertical wall. The normal and the paint coordinates span the join.
    private static func cyclorama() -> SCNGeometry {
        var positions: [SCNVector3] = [], normals: [SCNVector3] = []
        var uv: [CGPoint] = [], indices: [Int32] = []
        func row(y:CGFloat,z:CGFloat,ny:CGFloat,nz:CGFloat) {
            let i = Int32(positions.count)
            for x:CGFloat in [-40,40] {
                positions.append(SCNVector3(x,y,z)); normals.append(SCNVector3(0,ny,nz))
                uv.append(CGPoint(x:0.5+x/16,y:1-(y-0.18*z)/13))
            }
            if i >= 2 { indices += [i-2,i-1,i, i,i-1,i+1] }
        }
        row(y:0,z:26,ny:1,nz:0)
        for i in 0...32 {
            let a = .pi*CGFloat(i)/64
            row(y:3.8*(1-cos(a)),z:-6-3.8*sin(a),ny:cos(a),nz:sin(a))
        }
        row(y:30,z:-9.8,ny:0,nz:1)
        return SCNGeometry(sources:[SCNGeometrySource(vertices:positions),SCNGeometrySource(normals:normals),
                                    SCNGeometrySource(textureCoordinates:uv)],
                           elements:[SCNGeometryElement(indices:indices,primitiveType:.triangles)])
    }

    func pose(_ recipe: MockupRecipe, cameraDistance: Double = 1, framingLens: Double? = nil) {
        SCNTransaction.begin(); SCNTransaction.disableActions = true
        defer { SCNTransaction.commit() }
        rig.eulerAngles = SCNVector3(recipe.pitch * .pi/180,recipe.yaw * .pi/180,recipe.roll * .pi/180)
        let staged = !hull.isEmpty
        if staged, lastGroundedAngles != rig.simdEulerAngles {
            let orientation = rig.simdOrientation
            let up = orientation.inverse.act(SIMD3<Float>(0,1,0))
            let bottom = hull.reduce(Float.greatestFiniteMagnitude) { min($0,simd_dot(up,$1)) }
            rig.simdPosition.y = deckHeight-bottom
            // Restrict the soft shadow to the actual support points, so the
            // screen of a monitor cannot cast a foot-shaped smudge on the desk.
            var low = SIMD3<Float>(repeating:.greatestFiniteMagnitude), high = -low
            for point in hull where simd_dot(up,point) <= bottom+0.16 {
                let p = orientation.act(point)
                low = simd_min(low,p); high = simd_max(high,p)
            }
            let supportCenter = SIMD3((low.x+high.x)/2,deckHeight,(low.z+high.z)/2)
            deskDock?.simdPosition = supportCenter
            deskDock?.eulerAngles.y = rig.eulerAngles.y
            contactShadow?.simdPosition = supportCenter + SIMD3(0,0.009,0)
            contactShadow?.simdScale = SIMD3(max(0.55,high.x-low.x)*1.46,max(0.28,high.z-low.z)*1.58,1)
            lastGroundedAngles = rig.simdEulerAngles
        }
        if fittedExtent == nil {
            let (lo,hi) = rig.boundingBox
            let corners: [SCNVector3]
            if staged {
                corners = hull.map { SCNVector3(rig.simdOrientation.act($0)+rig.simdPosition) }
            } else {
                corners = [lo.x,hi.x].flatMap { x in [lo.y,hi.y].flatMap { y in [lo.z,hi.z].map { z in
                    rig.convertPosition(SCNVector3(x,y,z),to:nil)
                } } }
            }
            let xs = corners.map(\.x), ys = corners.map { $0.y*cos(elevation)-$0.z*sin(elevation) }
            let left = xs.min() ?? -3, right = xs.max() ?? 3, bottom = ys.min() ?? -3, top = ys.max() ?? 3
            fittedCenter = SCNVector3((left+right)/2,(bottom+top)/(2*cos(elevation)),18)
            let fitted = max(top-bottom,(right-left)/recipe.aspect.ratio)*0.68
            fittedExtent = Double(staged ? max(2.5,fitted) : max(3.7,fitted))
        }
        camera.position = SCNVector3(fittedCenter.x-CGFloat(recipe.rendering.horizontal),fittedCenter.y-CGFloat(recipe.rendering.vertical),18)
        let extent = (fittedExtent ?? 4.2) * (staged && recipe.arrangement != .signature ? 1.12 : 1) / recipe.zoom
        camera.camera?.orthographicScale = extent
        camera.camera?.usesOrthographicProjection = !recipe.rendering.perspective
        camera.camera?.focalLength = framingLens ?? recipe.rendering.focalLength
        if recipe.rendering.perspective {
            let distance = extent / tan((camera.camera?.fieldOfView ?? 28) * .pi/360) + 2
            camera.position.z = distance * cameraDistance
            camera.camera?.focalLength = recipe.rendering.focalLength
        }
        if staged {
            // Reveal the tabletop and contact shadows with an elevated camera.
            let target = SCNVector3(camera.position.x,camera.position.y-0.25,0)
            camera.position.y = target.y + camera.position.z * tan(elevation)
            camera.look(at:target)
        }
    }
    func updateRendering(_ next: MockupRecipe) {
        SCNTransaction.begin(); SCNTransaction.disableActions = true
        defer { SCNTransaction.commit() }
        if next.photoScene == nil && (next.backdrop != recipe.backdrop || next.backgroundPaint != recipe.backgroundPaint ||
            next.customBackgroundColor != recipe.customBackgroundColor || next.backgroundImage != recipe.backgroundImage) {
            applyBackdrop(next)
        }
        if recipe.rendering.environmentRotation != next.rendering.environmentRotation {
            scene.lightingEnvironment.contents = Self.environmentMap(rotation:next.rendering.environmentRotation)
        }
        let lighting = next.signatureSet?.softboxes ?? (key:1.0, fill:1.0, rim:1.0, ambient:1.0)
        scene.lightingEnvironment.intensity = lighting.ambient * next.rendering.environment * next.light
        let lights = scene.rootNode.childNodes.compactMap(\.light).filter { $0.type == .area }
        for (light,value) in zip(lights,[700*next.rendering.key*lighting.key,500*next.rendering.fill*lighting.fill,900*next.rendering.rim*lighting.rim]) {
            light.intensity = value * next.light
        }
        scene.rootNode.childNode(withName:"environment-key",recursively:false)?.light?.intensity = 1375 * next.rendering.key * next.light
        camera.camera?.exposureOffset = next.rendering.exposure
        camera.camera?.contrast = next.rendering.contrast
        camera.camera?.saturation = next.rendering.saturation
        camera.camera?.vignettingIntensity = next.rendering.vignette
        if recipe.glare != next.glare {
            rig.enumerateChildNodes { node,_ in
                for m in node.geometry?.materials ?? [] where m.name?.hasPrefix("CRScreenSlot-") == true {
                    let artwork = m.lightingModel == .constant ? m.diffuse.contents : m.emission.contents
                    m.lightingModel = next.glare == 0 ? .constant : .physicallyBased
                    m.diffuse.contents = next.glare == 0 ? artwork : NSColor(white:next.glare,alpha:1)
                    m.emission.contents = next.glare == 0 ? NSColor.black : artwork
                    m.metalness.contents = 1.0; m.roughness.contents = 0.06
                }
            }
        }
        recipe = next
        pose(next)
    }

    private func light(_ type: SCNLight.LightType, at point: SCNVector3, intensity: Double, color: String) {
        let node = SCNNode(); node.light = SCNLight(); node.light?.type = type
        node.light?.intensity = intensity; node.light?.color = NSColor(hex:color)
        node.light?.drawsArea = false
        node.light?.areaType = .rectangle; node.light?.areaExtents = SIMD3<Float>(5,8,0)
        node.position = point; node.look(at:SCNVector3Zero)
        scene.rootNode.addChildNode(node)
    }
    private func material(_ color: Any, metal: CGFloat = 0, rough: CGFloat = 0.35, constant: Bool = false) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = constant ? .constant : .physicallyBased
        m.diffuse.contents = color; m.metalness.contents = metal; m.roughness.contents = rough
        m.isDoubleSided = false
        return m
    }
    private static func modelSource(_ key:String) throws -> SCNScene {
        cacheLock.lock(); defer { cacheLock.unlock() }
        if let cached = assetCache[key] { return cached }
        let url = try MockupModelStore.url(for: key)
        let source = try SCNScene(url:url,options:nil)
        assetCache[key] = source
        return source
    }
    private func device(_ model: MockupDevice, screen: NSImage, screenIndex: Int, textureLimit: Int) -> SCNNode {
        let root = SCNNode()
        let key = model.assetName
        do {
            let source = try Self.modelSource(key)
            // Rebuild the imported node tree so each recipe owns its scene nodes.
            func copyNode(_ source:SCNNode) -> SCNNode {
                let node = SCNNode(); node.name = source.name; node.transform = source.transform
                node.geometry = source.geometry
                for child in source.childNodes { node.addChildNode(copyNode(child)) }
                return node
            }
            for child in source.rootNode.childNodes { root.addChildNode(copyNode(child)) }
            let materialURL = Bundle.main.url(forResource:key+"-materials",withExtension:"json",subdirectory:"MockupAssets")
            let specifications = materialURL.flatMap { try? Data(contentsOf:$0) }.flatMap { try? JSONDecoder().decode([String:MockupMaterialSpec].self,from:$0) } ?? [:]
            let opacityURL = Bundle.main.url(forResource:key+"-opacity",withExtension:"json",subdirectory:"MockupAssets")
            let opacities = opacityURL.flatMap { try? Data(contentsOf:$0) }.flatMap { try? JSONDecoder().decode([String:Double].self,from:$0) } ?? [:]
            let artwork = Self.screenTexture(screen,size:model.screenSize,fit:recipe.fitScreen,limit:textureLimit)
            let texture: NSImage
            if model.detailedDevice == .iPhone17ProMax {
                // This source's display mesh extends to the rim. Preserve the measured bezel inside it.
                texture = Self.bitmap(artwork.size) { rect in
                    NSColor.black.setFill(); rect.fill()
                    let inset = rect.width * 0.022
                    let display = rect.insetBy(dx:inset,dy:inset)
                    NSGraphicsContext.saveGraphicsState()
                    NSBezierPath(roundedRect:display,xRadius:rect.width*0.12,yRadius:rect.width*0.12).addClip()
                    artwork.draw(in:display)
                    NSGraphicsContext.restoreGraphicsState()
                }
            } else { texture = artwork }
            let paint = recipe.deviceFill
            let stockColor = NSColor(hex:(recipe.finish == .original ? model.defaultFinish : recipe.finish).hex)
            // A solid custom finish follows exactly the same material path as a stock
            // finish. Paint opacity blends the coating, not the physical housing.
            let coverage = paint.hidden == true ? 0 : (paint.opacity ?? 1) * (paint.stops.first?.alpha ?? 1)
            let finishColor = recipe.hasCustomDevicePaint
                ? stockColor.blended(withFraction:coverage,of:NSColor(hex:recipe.deviceColorHex)) ?? stockColor
                : NSColor(hex:recipe.deviceColorHex)
            let needsTexture = paint.kind != .solid || (paint.blend ?? .normal) != .normal
            let customTexture = recipe.hasCustomDevicePaint && needsTexture && paint.hidden != true
                ? Self.fillTexture(paint,size:model.screenSize,limit:textureLimit,undercoat:stockColor) : nil
            var screens = 0
            var meshNodes: [SCNNode] = []
            root.enumerateChildNodes { node,_ in if node.geometry != nil { meshNodes.append(node) } }
            for node in meshNodes {
                guard let original = node.geometry else { continue }
                // Cloned nodes share geometry; copy it and materials before applying artwork.
                let geometry = original.copy() as! SCNGeometry
                node.geometry = geometry
                geometry.materials = original.materials.map { original in
                    if let name = original.name, let spec = specifications[name] { return spec.material(name:name,replaceColor:(recipe.hasCustomDevicePaint || recipe.finish != .original) && Self.finishRole(name,device:model) != nil) }
                    return original.copy() as! SCNMaterial
                }
                for m in geometry.materials {
                    let name = m.name ?? ""
                    m.lightingModel = .physicallyBased
                    m.isDoubleSided = true
                    // This source uses a textured translucent shell over the back plate.
                    // USD/SceneKit cannot reproduce its transmission and the packed map
                    // becomes a mottled second surface. The opaque plate already carries
                    // the shape, finish and reflections; the logo is a separate mesh.
                    if model == .galaxyS26Ultra && name == "Material_181" {
                        m.transparency = 0; m.writesToDepthBuffer = false
                    }
                    // The camera plateau and Apple logo share this glTF material.
                    // Tint only the plateau; recoloring the shared material hides the logo.
                    if model == .iPhone15Pro && name == "ZQfGMLaFcpPaLMU",
                       node.name?.hasPrefix("cibcwsZWGgGfpme") == true, (recipe.hasCustomDevicePaint || recipe.finish != .original) {
                        m.diffuse.contents = finishColor
                        m.transparent.contents = nil; m.transparency = 1
                        m.writesToDepthBuffer = true
                        m.metalness.contents = 0.15; m.roughness.contents = 0.42
                    }
                    if model == .macBookNeo && name == "Keycap" {
                        m.isDoubleSided = false
                        // The keys already have modeled bevels. The source normal atlas
                        // produces unstable tangent-space highlights after USD import.
                        m.normal.contents = nil; m.roughness.contents = 0.65; m.metalness.contents = 0
                        if (recipe.hasCustomDevicePaint || recipe.finish != .original) {
                            let tint = finishColor.usingColorSpace(.deviceRGB)!
                            m.shaderModifiers = [.surface:"_surface.diffuse.rgb = _surface.diffuse.rrr * float3(\(tint.redComponent), \(tint.greenComponent), \(tint.blueComponent));"]
                        }
                    }
                    if model == .macBookNeo && name == "Touchpad_tint" { m.roughness.contents = 0.55; m.metalness.contents = 0.15 }
                    if model == .iMac2021 && name == "LightBlue" { m.roughness.contents = 0.55; m.metalness.contents = 0.25 }
                    if Self.finishRole(name,device:model) != nil {
                        // Fine anodized grain should remain sub-pixel at product-shot scale.
                        m.normal.intensity = min(m.normal.intensity,0.08)
                    }
                    if specifications[name] == nil, let alpha = opacities[name], alpha < 1 {
                        // USD's imported opacity shader ignores the scalar transparency factor.
                        // An explicit alpha texture/color restores glTF's blended glass layers.
                        m.transparent.contents = NSColor.white.withAlphaComponent(alpha)
                        m.transparency = 1; m.transparencyMode = .aOne
                        m.writesToDepthBuffer = false
                    }
                    if name == "CRScreen" || name == "CRScreenOuter" {
                        let slot = screenIndex + (name == "CRScreenOuter" ? 1 : 0)
                        let texture = name == "CRScreenOuter" ? Self.screenTexture(
                            recipe.screen(slot).flatMap(NSImage.init(data:)) ?? Self.sampleScreen(recipe,index:1,size:recipe.screenSize(slot)),
                            size:recipe.screenSize(slot),fit:recipe.fitScreen,limit:textureLimit) : texture
                        m.name = "CRScreenSlot-\(slot)"
                        screens += 1
                        m.lightingModel = .constant
                        m.diffuse.contents = texture; m.emission.contents = NSColor.black
                        m.transparent.contents = nil; m.transparency = 1
                        m.multiply.contents = NSColor.white
                        m.diffuse.contentsTransform = SCNMatrix4Identity
                        m.diffuse.wrapS = .clamp; m.diffuse.wrapT = .clamp
                        m.diffuse.magnificationFilter = .linear; m.diffuse.minificationFilter = .linear
                        m.diffuse.maxAnisotropy = 16
                        // The display emits artwork while the polished surface reflects the
                        // HDR studio. Reflection changes with the view and environment rotation.
                        if self.recipe.glare > 0 {
                            m.lightingModel = .physicallyBased
                            m.emission.contents = texture
                            m.emission.contentsTransform = SCNMatrix4Identity
                            m.emission.wrapS = .clamp; m.emission.wrapT = .clamp
                            m.emission.maxAnisotropy = 16
                            m.diffuse.contents = NSColor(white:self.recipe.glare,alpha:1)
                            m.metalness.contents = 1.0
                            m.roughness.contents = 0.06
                        }
                    } else if name == "Glass" || name == "glass_002" || name == "Display_glass" {
                        // SceneKit does not implement glTF transmission: hide only the transparent front cover.
                        // The screen, bezel, island and camera lenses remain separate imported meshes.
                        m.transparency = 0; m.writesToDepthBuffer = false
                    } else if ["OLED_off","Display_Frame","black_002","ujsvqBWRMnqdwPx","zFdeDaGNRwzccye"].contains(name) {
                        m.lightingModel = .constant; m.diffuse.contents = NSColor(hex:"070809"); m.emission.contents = NSColor.black
                    } else if model == .macBookPro16 && name == "fNHiBfcxHUJCahl" {
                        // The source grille is a perforation decal over an atlas-backed
                        // chassis. Flatten it onto the selected metal to avoid black voids
                        // in the imported base while retaining the actual hole pattern.
                        let color = finishColor
                        let url = Bundle.main.url(forResource:"MacBookPro16-texture-10",withExtension:"png",subdirectory:"MockupAssets")
                        let holes = url.flatMap(NSImage.init(contentsOf:))
                        m.diffuse.contents = Self.bitmap(CGSize(width:256,height:256)) { rect in
                            color.setFill(); rect.fill(); holes?.draw(in:rect)
                        }
                        m.transparent.contents = nil; m.transparency = 1; m.writesToDepthBuffer = true
                        m.metalness.contents = 0.75; m.roughness.contents = 0.38; m.normal.intensity = 0.15
                    } else if model == .iPhone17Pro && name == "Glass_tint" && recipe.finish == .original && !recipe.hasCustomDevicePaint {
                        m.diffuse.contents = NSColor(hex:"726D68")
                        m.metalness.contents = 0.85; m.roughness.contents = 0.18
                    } else if (self.recipe.hasCustomDevicePaint || self.recipe.finish != .original), let role = Self.finishRole(name,device:model) {
                        let color = finishColor
                        m.diffuse.contents = role == "logo" ? (color.blended(withFraction:0.35,of:.black) ?? color) : color
                        m.shaderModifiers = nil
                        m.metalness.contents = role == "glass" ? 0.15 : role == "plastic" ? 0 : 0.85
                        m.roughness.contents = role == "logo" ? 0.18 : role == "glass" ? 0.45 : 0.4
                        if model == .macBookNeo && name == "Touchpad_tint" { m.metalness.contents = 0.15; m.roughness.contents = 0.55 }
                        if model == .iMac2021 && name == "LightBlue" { m.metalness.contents = 0.25; m.roughness.contents = 0.55 }
                    }
                    if let customTexture {
                        let role = Self.finishRole(name,device:model)
                        let cameraPlate = model == .iPhone15Pro && name == "ZQfGMLaFcpPaLMU" && node.name?.hasPrefix("cibcwsZWGgGfpme") == true
                        if role != nil || cameraPlate {
                            m.diffuse.contents = role == "logo" ? Self.bitmap(customTexture.size) { rect in
                                customTexture.draw(in:rect)
                                NSColor.black.withAlphaComponent(0.35).setFill(); rect.fill(using:.sourceOver)
                            } : customTexture
                            m.diffuse.contentsTransform = SCNMatrix4Identity
                            m.diffuse.wrapS = .clamp; m.diffuse.wrapT = .clamp
                            m.diffuse.maxAnisotropy = 16
                            // Preserve the stock material's transparency, depth writes,
                            // normal maps and UVs. Project only the color coating.
                            m.shaderModifiers = [.surface:Self.deviceFillProjection(node:node,root:root,model:model)]
                        }
                    }
                }
            }
            guard screens > 0 else { throw MockupError.asset }
        } catch { modelLoadFailed = true }
        return root
    }
    static func finishRole(_ name:String,device:MockupDevice) -> String? {
        switch device.detailedDevice {
        case .proDisplayXDR:
            if name == "Stand" { return "metal" }
        case .macBookNeo:
            if ["Anodized_aluminum","Touchpad_tint","USBC_port","Rubber_feet","Metal_screw"].contains(name) { return "metal" }
            if name == "Touchpad_glass" { return "glass" }
        case .galaxyS26Ultra:
            if ["Material_169","Material_167","Material_175","Material_195","Material_185","Material_182","Material_186","Material_189"].contains(name) { return "metal" }
        case .iPhoneDuo:
            if name == "apple_material_sides_darker" { return "logo" }
            if name.hasPrefix("apple_material") { return "metal" }
        case .iMac2021:
            if name == "DarkBlue" || name == "LightBlue" { return "metal" }
        case .iPhone17ProMax:
            if ["basecolor_001","metalframe_002","backpanel_001"].contains(name) { return "metal" }
            if name == "Material_005" { return "glass" }
            if name == "logo_face" { return "logo" }
        case .iPhone17Pro:
            if name == "Anodized_aluminum" { return "metal" }
            if name == "Frosted_glass" { return "glass" }
            if name == "Plastic_antena" { return "plastic" }
            if name == "Glass_tint" { return "logo" }
        case .iPhone15Pro:
            if ["eShKpuMNVJTRrgg","yhcAXNGcJWCqtIS","dxCVrUCvYhjVxqy","mvjnAONQuIshyfX","oZRkkORNzkufnGD"].contains(name) { return "metal" }
        case .iPadMini6:
            if name == "BaseColor" { return "metal" }
            if name == "BaseColorMatte" { return "plastic" }
            if name == "BaseColorLogo" { return "logo" }
        case .macBookPro13:
            if name == "Space_Grey" { return "metal" }; if name == "Space_Grey_001" { return "logo" }
        case .macBookPro16:
            if ["zhGRTuGrQoJflBD","lmWQsEjxpsebDlK","iyDJFXmHelnMTbD","CRQixVLpahJzhJc","YYwBgwvcyZVOOAA"].contains(name) { return "metal" }
        default: break
        }
        return nil
    }
    func png(longEdge: Int) throws -> Data {
        guard !modelLoadFailed else { throw MockupError.asset }
        guard [256,512,1024,2048,4096,6144].contains(longEdge), let gpu = MTLCreateSystemDefaultDevice() else { throw MockupError.render }
        let renderer = SCNRenderer(device:gpu,options:nil)
        renderer.scene = scene; renderer.pointOfView = camera
        renderer.autoenablesDefaultLighting = false
        SCNTransaction.flush()
        guard renderer.prepare(scene,shouldAbortBlock:nil) else { throw MockupError.render }
        let image = recipe.photoScene != nil ? try Self.photograph(recipe,longEdge:longEdge) : renderer.snapshot(atTime:0,with:recipe.aspect.size(longEdge:longEdge),antialiasingMode:.multisampling4X)
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data:tiff), let cgImage = bitmap.cgImage else { throw MockupError.render }
        let result = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(result,"public.png" as CFString,1,nil) else { throw MockupError.render }
        let properties: [CFString:Any] = [kCGImagePropertyPNGDictionary:[kCGImagePropertyPNGDescription:recipe.photoScene?.credit ?? recipe.device.credit]]
        CGImageDestinationAddImage(destination,cgImage,properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MockupError.render }
        return result as Data
    }

    private static var environmentCache: [Int:CGImage] = [:]
    private static func environmentMap(rotation:Double) -> CGImage? {
        // SceneKit ignores contentsTransform for image-based lighting. Rotate the
        // equirectangular HDR pixels instead, preserving their floating-point range.
        cacheLock.lock(); defer { cacheLock.unlock() }
        let degrees = Int(rotation.rounded())
        if let cached = environmentCache[degrees] { return cached }
        guard let url = Bundle.main.url(forResource:"studio-small-09",withExtension:"hdr",subdirectory:"MockupAssets"),
              let source = CIImage(contentsOf:url) else { return nil }
        let image = source.applyingFilter("CIAffineTile").transformed(by:CGAffineTransform(translationX:CGFloat(degrees)/360*source.extent.width,y:0))
            .cropped(to:source.extent)
        guard let result = photoContext.createCGImage(image,from:source.extent,format:.RGBAh,colorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB)) else { return nil }
        if environmentCache.count > 12 { environmentCache.removeAll() }
        environmentCache[degrees] = result
        return result
    }
    private static let photoContext = CIContext(options:[.cacheIntermediates:false])
    private static let whiteScreenKey = CIColorKernel(source:"""
        kernel vec4 whiteScreenKey(__sample p) {
            float coverage = smoothstep(0.10, 0.40, min(p.r, min(p.g, p.b)));
            return vec4(coverage, coverage, coverage, coverage);
        }
        """)
    private static let screenKey = CIColorKernel(source:"""
        kernel vec4 screenKey(__sample p) {
            float coverage = clamp((p.g - max(p.r, p.b) - 0.08) / 0.5, 0.0, 1.0);
            return vec4(coverage, coverage, coverage, 1.0);
        }
        """)
    private static let despill = CIColorKernel(source:"""
        kernel vec4 despill(__sample p, vec4 bounds) {
            vec2 xy = destCoord();
            if (xy.x >= bounds.x && xy.x <= bounds.z && xy.y >= bounds.y && xy.y <= bounds.w && p.g > max(p.r,p.b)+0.03) {
                p.g = max(p.r,p.b);
            }
            return p;
        }
        """)
    static func photograph(_ recipe:MockupRecipe,longEdge:Int) throws -> NSImage {
        guard let photo = recipe.photoScene,
              let url = Bundle.main.url(forResource:photo.asset,withExtension:photo.fileExtension,subdirectory:"MockupAssets"),
              let original = CIImage(contentsOf:url) else { throw MockupError.asset }
        // Work at the output resolution. Thumbnails never process a full-resolution
        // plate, while exports retain the photograph's detail up to its native size.
        let target = recipe.aspect.size(longEdge:longEdge)
        let scale = max(target.width/original.extent.width,target.height/original.extent.height)
        let background = original.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
        let calibrationScale = background.extent.width/photo.imageSize.width
        var result = background
        for index in 0..<photo.screenCount {
            let artwork = recipe.screen(index).flatMap(NSImage.init(data:)) ?? wallpaper(index,size:photo.screenSize(index))
            let mapped = screenTexture(artwork,size:photo.screenSize(index),fit:recipe.fitScreen,limit:longEdge)
            guard let tiff = mapped.tiffRepresentation, let source = CIImage(data:tiff) else { throw MockupError.render }
            let corners = photo.corners(index).map { CIVector(x:$0.x*calibrationScale,y:(photo.imageSize.height-$0.y)*calibrationScale) }
            let transform: [String:Any] = ["inputTopLeft":corners[0],"inputTopRight":corners[1],"inputBottomRight":corners[2],"inputBottomLeft":corners[3]]
            var warped = source.applyingFilter("CIPerspectiveTransform",parameters:transform)
            if let spec = photo.info?.screens[index] {
                let maskImage = bitmap(mapped.size) { rect in
                    NSColor.clear.setFill();rect.fill()
                    NSColor.white.setFill()
                    let radius = rect.width*spec.radius
                    NSBezierPath(roundedRect:rect,xRadius:radius,yRadius:radius).fill()
                    NSGraphicsContext.current?.compositingOperation = .copy
                    for cutout in spec.cutouts ?? [] where cutout.count == 5 {
                        NSColor.clear.setFill()
                        NSBezierPath(roundedRect:CGRect(x:rect.width*cutout[0],y:rect.height*(1-cutout[1]-cutout[3]),width:rect.width*cutout[2],height:rect.height*cutout[3]),xRadius:rect.height*cutout[4],yRadius:rect.height*cutout[4]).fill()
                    }
                    if spec.notch == true {
                        NSColor.clear.setFill()
                        NSBezierPath(roundedRect:CGRect(x:rect.width*0.28,y:rect.height-rect.width*0.08,width:rect.width*0.44,height:rect.width*0.1),xRadius:rect.width*0.04,yRadius:rect.width*0.04).fill()
                    }
                    if spec.cameraDot == true {
                        NSColor.clear.setFill()
                        NSBezierPath(ovalIn:CGRect(x:rect.width*0.46,y:rect.height-rect.width*0.07,width:rect.width*0.08,height:rect.width*0.08)).fill()
                    }
                }
                guard let maskTIFF = maskImage.tiffRepresentation, let mask = CIImage(data:maskTIFF) else { throw MockupError.render }
                var projectedMask = mask.applyingFilter("CIPerspectiveTransform",parameters:transform)
                if spec.whiteScreen == true, let white = whiteScreenKey?.apply(extent:background.extent,arguments:[background]) {
                    // The plate's actual white screen supplies its exact outline and
                    // camera occlusion, avoiding bright fringes around the island.
                    projectedMask = projectedMask.applyingFilter("CISourceInCompositing",parameters:[kCIInputBackgroundImageKey:white])
                }
                if spec.softness > 0 { warped = warped.applyingFilter("CIGaussianBlur",parameters:[kCIInputRadiusKey:spec.softness*calibrationScale]) }
                result = warped.applyingFilter("CIBlendWithAlphaMask",parameters:[kCIInputBackgroundImageKey:result,kCIInputMaskImageKey:projectedMask])
            } else {
                // Legacy green-screen recipes keep their original chroma mask.
                guard let mask = screenKey?.apply(extent:background.extent,arguments:[background]) else { throw MockupError.render }
                let xs = corners.map(\.x),ys = corners.map(\.y)
                let bounds = CIVector(x:xs.min()!-8,y:ys.min()!-8,z:xs.max()!+8,w:ys.max()!+8)
                let clean = despill?.apply(extent:background.extent,arguments:[background,bounds]) ?? background
                result = warped.applyingFilter("CIBlendWithMask",parameters:[kCIInputBackgroundImageKey:clean,kCIInputMaskImageKey:mask])
            }
        }
        result = result.cropped(to:background.extent)
            .applyingFilter("CIExposureAdjust",parameters:[kCIInputEVKey:recipe.rendering.exposure])
            .applyingFilter("CIColorControls",parameters:[kCIInputSaturationKey:recipe.rendering.saturation,kCIInputContrastKey:1+recipe.rendering.contrast])
            .applyingFilter("CIVignette",parameters:[kCIInputIntensityKey:recipe.rendering.vignette,kCIInputRadiusKey:CGFloat(longEdge)*0.48])
        let crop = CGRect(x:(result.extent.width-target.width)/2,y:(result.extent.height-target.height)/2,width:target.width,height:target.height)
        guard let cg = photoContext.createCGImage(result,from:crop) else { throw MockupError.render }
        return NSImage(cgImage:cg,size:target)
    }

    private static func bitmap(_ size: CGSize,draw: (NSRect)->Void) -> NSImage {
        let image = NSImage(size:size)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(size.width),pixelsHigh:Int(size.height),bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),
              let context = NSGraphicsContext(bitmapImageRep:rep) else { return image }
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
        draw(NSRect(origin:.zero,size:size))
        NSGraphicsContext.restoreGraphicsState()
        image.addRepresentation(rep)
        return image
    }
    private static let windowLight = bitmap(CGSize(width:512,height:512)) { rect in
        NSColor.white.setFill(); rect.fill()
        var bars = [NSBezierPath]()
        for i in -1...3 {
            let x = CGFloat(i)*170
            let bar = NSBezierPath()
            bar.move(to:CGPoint(x:x-12,y:-20)); bar.line(to:CGPoint(x:x+123,y:532))
            bars.append(bar)
        }
        let rail = NSBezierPath()
        rail.move(to:CGPoint(x:0,y:324)); rail.line(to:CGPoint(x:512,y:324))
        bars.append(rail)
        NSColor.black.withAlphaComponent(0.054).setStroke()
        for bar in bars {
            for n in 0..<15 {
                bar.lineWidth = CGFloat(47-2*n)
                bar.stroke()
            }
        }
    }

    /// Specular folds on the empty display pick up the art direction of its set.
    /// An assigned frame or uploaded screen always supplies the actual artwork.
    private static func sampleScreen(_ recipe: MockupRecipe, index: Int, size: CGSize) -> NSImage {
        guard let shot = recipe.signatureSet else { return wallpaper(index,size:size) }
        let palette: [String]
        switch shot {
        case .soundDock, .hingeMirror, .mixingRoom, .alloyVault, .darkroom, .airwaves, .helix, .pianoRoom, .editingBay, .lightGrid: palette = ["10141C","586574","DAE3E7","69727E","252A35"]
        case .satinCurrent, .amberGate, .saddleFold, .listeningBar, .stillLife, .hotelKey, .cloister, .concertina, .stacks, .typeCase: palette = ["321C22","874C3C","FFCF99","B77B66","583742"]
        case .tideCut, .twinSails, .greenhouse, .banquette, .bookbinder, .draftingMat, .testKitchen, .lampStudio, .railWindow: palette = ["0F3439","497F79","D5E3CB","82AF9E","28535C"]
        case .pleatedInk, .colorMill, .gradingSuite, .watercolour, .swatchBar, .screeningRoom: palette = ["25253F","7769A0","EFD9E4","A496C4","494C77"]
        case .opticalBench, .graphiteNib, .readingFolio, .concreteLight, .printShop, .tracingDesk, .quartz, .contours, .chessClub, .espressoBar, .scaleModel: palette = ["172938","657F91","EEE7DC","A9B0AC","45576A"]
        }
        let width: CGFloat = 960, height = width*size.height/size.width
        let colors = palette.map(NSColor.init(hex:))
        return bitmap(CGSize(width:width,height:height)) { rect in
            NSGradient(colors:[colors[0],colors[1],colors[0]])?.draw(in:rect,angle:36)
            switch shot {
            case .soundDock, .amberGate, .listeningBar, .stillLife, .readingFolio, .gradingSuite, .alloyVault:
                // Three nested, off-axis shells with a bright grazing edge.
                for i in 0..<3 {
                    let k = CGFloat(i), radius = width*(1.20-k*0.22)
                    let cy = height*(0.57-k*0.07)
                    let rect = NSRect(x:width*0.55-radius,y:cy-radius*0.73,width:2*radius,height:1.46*radius)
                    let path = NSBezierPath(ovalIn:rect)
                    path.appendOval(in:rect.insetBy(dx:radius*0.235,dy:radius*0.20).offsetBy(dx:-radius*0.09,dy:radius*0.075))
                    path.windingRule = .evenOdd
                    var transform = AffineTransform.identity
                    transform.translate(x:width*0.5,y:cy); transform.rotate(byDegrees:48)
                    transform.translate(x:-width*0.5,y:-cy); path.transform(using:transform)
                    NSGradient(colors:[colors[0],colors[4],colors[2],colors[1],colors[0]])?.draw(in:path,angle:126-k*18)
                    colors[2].withAlphaComponent(0.40).setStroke(); path.lineWidth = 1.1; path.stroke()
                }
                return
            case .hingeMirror, .twinSails, .colorMill, .printShop, .concreteLight:
                // The facets meet on the hinge line of the unfolded display.
                for i in 0..<5 {
                    let k = CGFloat(i), x = (k-1)*width*0.31, y = height*(0.10+k*0.065)
                    let wing = NSBezierPath()
                    wing.move(to:CGPoint(x:x-width*0.4,y:height*1.25))
                    wing.line(to:CGPoint(x:x+width*0.53,y:y))
                    wing.line(to:CGPoint(x:x+width*0.66,y:-0.2*height))
                    wing.line(to:CGPoint(x:x+width*0.15,y:height*1.25)); wing.close()
                    NSGradient(colors:[colors[4],colors[2],colors[1],colors[0]])?.draw(in:wing,angle:62+k*5)
                }
                return
            default: break
            }
            for i in 0..<3 {
                let n = CGFloat(i), shift = (n-1)*width*0.50
                let path = NSBezierPath()
                path.move(to:CGPoint(x:-0.35*width+shift,y:-0.15*height))
                path.curve(to:CGPoint(x:1.15*width+shift,y:1.16*height),
                           controlPoint1:CGPoint(x:1.05*width+shift,y:0.19*height),
                           controlPoint2:CGPoint(x:-0.24*width+shift,y:0.70*height))
                path.curve(to:CGPoint(x:-0.35*width+shift,y:-0.15*height),
                           controlPoint1:CGPoint(x:1.37*width+shift,y:0.50*height),
                           controlPoint2:CGPoint(x:0.76*width+shift,y:0.02*height))
                path.close()
                NSGradient(colors:[colors[0],colors[1],colors[2],colors[3],colors[0]])?.draw(in:path,angle:CGFloat(56+i*9))
            }
        }
    }

    static func wallpaper(_ index: Int, size:CGSize = CGSize(width:1,height:2)) -> NSImage {
        bitmap(CGSize(width:900,height:900*size.height/size.width)) { rect in
            let colors = index % 2 == 0 ? ["21124C","7854ED","F2B7B0"] : ["0D404D","65D5C1","E5F4CE"]
            NSGradient(colors:colors.map(NSColor.init(hex:)))!.draw(in:rect,angle:-70)
            for i in 0..<4 {
                NSColor.white.withAlphaComponent(0.10).setFill()
                NSBezierPath(ovalIn:NSRect(x:-500+CGFloat(i)*120,y:CGFloat(i)*330-300,width:1500,height:1050)).fill()
            }
            let title = "Make room."
            title.draw(at:NSPoint(x:80,y:rect.height*0.7),withAttributes:[.font:NSFont.systemFont(ofSize:68,weight:.semibold),.foregroundColor:NSColor.white])
            "For your next idea.".draw(at:NSPoint(x:84,y:rect.height*0.7-60),withAttributes:[.font:NSFont.systemFont(ofSize:32,weight:.medium),.foregroundColor:NSColor.white.withAlphaComponent(0.8)])
        }
    }
    static func screenTexture(_ image: NSImage,size: CGSize,fit:Bool,limit:Int) -> NSImage {
        let scaleToLimit = CGFloat(limit)/max(size.width,size.height)
        let target = CGSize(width:ceil(size.width*scaleToLimit),height:ceil(size.height*scaleToLimit))
        return bitmap(target) { rect in
            NSColor.black.setFill(); rect.fill()
            let source = image.size
            guard source.width > 0, source.height > 0 else { return }
            let scale = fit ? min(target.width/source.width,target.height/source.height) : max(target.width/source.width,target.height/source.height)
            let drawn = CGSize(width:source.width*scale,height:source.height*scale)
            NSGraphicsContext.current?.imageInterpolation = .high
            image.draw(in:NSRect(x:(target.width-drawn.width)/2,y:(target.height-drawn.height)/2,width:drawn.width,height:drawn.height))
        }
    }
    private static func fillTexture(_ paint:LayerPaint,size:CGSize,limit:Int,undercoat:NSColor? = nil) -> NSImage {
        let scale = CGFloat(limit)/max(size.width,size.height)
        return bitmap(CGSize(width:max(1,(size.width*scale).rounded()),height:max(1,(size.height*scale).rounded()))) { rect in
            guard let cg = NSGraphicsContext.current?.cgContext else { return }
            if let undercoat { undercoat.setFill(); rect.fill() }
            // LayerPaint uses the canvas's top-left coordinate system.
            cg.translateBy(x:0,y:rect.height); cg.scaleBy(x:1,y:-1)
            cg.setAlpha(paint.opacity ?? 1)
            cg.setBlendMode(paint.blend?.mode ?? .normal)
            if paint.hidden != true { paint.draw(in:rect,context:cg) }
        }
    }
    private static func background(_ recipe:MockupRecipe,limit:Int) -> NSImage {
        fillTexture(recipe.backgroundFill,size:CGSize(width:recipe.aspect.ratio,height:1),limit:limit)
    }

    /// Project the coating in device space without rebuilding imported geometry.
    /// USD meshes can carry indexed/interleaved attributes and tangent data that
    /// must stay intact; changing their UV layout corrupted the stock shading.
    private static func deviceFillProjection(node:SCNNode,root:SCNNode,model:MockupDevice) -> String {
        let bounds = root.boundingBox
        let lower = [Double(bounds.min.x),Double(bounds.min.y),Double(bounds.min.z)]
        let upper = [Double(bounds.max.x),Double(bounds.max.y),Double(bounds.max.z)]
        let axes = (0..<3).sorted { upper[$0]-lower[$0] > upper[$1]-lower[$1] }
        let horizontal = model.screenSize.width > model.screenSize.height
        let u = axes[horizontal ? 0 : 1], v = axes[horizontal ? 1 : 0]
        func position(_ x:CGFloat,_ y:CGFloat,_ z:CGFloat) -> [Double] {
            let p = node.convertPosition(SCNVector3(x,y,z),to:root)
            return [Double(p.x),Double(p.y),Double(p.z)]
        }
        let origin = position(0,0,0), x = position(1,0,0), y = position(0,1,0), z = position(0,0,1)
        func row(_ axis:Int) -> String {
            let extent = max(0.000001,upper[axis]-lower[axis])
            let values = [(x[axis]-origin[axis])/extent,(y[axis]-origin[axis])/extent,
                          (z[axis]-origin[axis])/extent,(origin[axis]-lower[axis])/extent]
            return "float4(" + values.map { String($0) }.joined(separator:",") + ")"
        }
        return """
        #pragma body
        float4 crLocal = scn_node.inverseModelViewTransform * float4(_surface.position, 1.0);
        // Metal textures use a top-left origin; device-space height points up.
        float2 crUV = float2(dot(crLocal, \(row(u))), 1.0 - dot(crLocal, \(row(v))));
        constexpr sampler crSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
        _surface.diffuse.rgb = u_diffuseTexture.sample(crSampler, crUV).rgb;
        """
    }
    private static func shadow() -> NSImage {
        let width = 512, height = 128
        let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:height,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:width*4,bitsPerPixel:32)!
        let pixels = rep.bitmapData!
        for y in 0..<height { for x in 0..<width {
            let dx = (Double(x)/Double(width)-0.5)*5, dy = (Double(y)/Double(height)-0.5)*5
            let i = y*rep.bytesPerRow+x*4
            pixels[i] = 0; pixels[i+1] = 0; pixels[i+2] = 0
            pixels[i+3] = UInt8(50 * exp(-(dx*dx+dy*dy)))
        } }
        let image = NSImage(size:CGSize(width:width,height:height)); image.addRepresentation(rep)
        return image
    }

}
enum MockupError: LocalizedError {
    case render, asset
    var errorDescription: String? { self == .asset ? "The detailed device model could not be loaded. Reinstall CreativeRoom to restore its bundled models." : "The mockup could not be rendered. Try a lower resolution." }
}

struct MockupScreenAnchor: Identifiable, Equatable {
    let id: Int
    let point: CGPoint
}
struct MockupViewport: NSViewRepresentable {
    let studio: MockupScene
    var turn: (Double,Double)->Void
    var zoom: (Double)->Void
    var anchors: ([MockupScreenAnchor])->Void
    func makeNSView(context:Context) -> MockupSCNView {
        let view = MockupSCNView()
        view.antialiasingMode = .multisampling4X
        view.autoenablesDefaultLighting = false
        view.backgroundColor = .clear
        view.preferredFramesPerSecond = 60
        return view
    }
    func updateNSView(_ view:MockupSCNView,context:Context) {
        if view.scene !== studio.scene { view.scene = studio.scene; view.pointOfView = studio.camera }
        view.turn = turn; view.zoom = zoom
        view.studio = studio; view.anchors = anchors
        view.needsDisplay = true
        DispatchQueue.main.async { view.updateAnchors() }
    }
}
final class MockupSCNView: SCNView {
    var turn: ((Double,Double)->Void)?
    var zoom: ((Double)->Void)?
    weak var studio: MockupScene?
    var anchors: (([MockupScreenAnchor])->Void)?
    private var previousAnchors: [MockupScreenAnchor] = []
    override func layout() { super.layout(); updateAnchors() }
    func updateAnchors() {
        guard let studio, bounds.width > 0, bounds.height > 0 else { return }
        var points: [MockupScreenAnchor] = []
        if let photo = studio.recipe.photoScene {
            let scale = max(bounds.width/photo.imageSize.width,bounds.height/photo.imageSize.height)
            let offset = CGPoint(x:(photo.imageSize.width*scale-bounds.width)/2,y:(photo.imageSize.height*scale-bounds.height)/2)
            for index in 0..<photo.screenCount {
                let corners = photo.corners(index)
                let x = corners.map(\.x).reduce(0,+)/4*scale-offset.x
                let y = corners.map(\.y).reduce(0,+)/4*scale-offset.y
                points.append(.init(id:index,point:CGPoint(x:x/bounds.width,y:y/bounds.height)))
            }
        } else {
            var found = Set<Int>()
            studio.rig.enumerateChildNodes { node,_ in
                guard let geometry = node.geometry else { return }
                for material in geometry.materials {
                    guard let name = material.name, name.hasPrefix("CRScreenSlot-"),
                          let slot = Int(name.dropFirst("CRScreenSlot-".count)), !found.contains(slot) else { continue }
                    let (lo,hi) = node.boundingBox
                    let center = node.convertPosition(SCNVector3((lo.x+hi.x)/2,(lo.y+hi.y)/2,(lo.z+hi.z)/2),to:nil)
                    let normal = node.convertVector(SCNVector3(0,0,studio.recipe.device == .iPhoneDuo && slot%2 == 1 ? -1 : 1),to:nil)
                    let eye = studio.camera.position
                    guard normal.x*(eye.x-center.x)+normal.y*(eye.y-center.y)+normal.z*(eye.z-center.z) > 0 else { continue }
                    let projected = self.projectPoint(center)
                    guard projected.z >= 0 && projected.z <= 1 else { continue }
                    let point = CGPoint(x:projected.x/self.bounds.width,y:1-projected.y/self.bounds.height)
                    guard (0.04...0.96).contains(point.x), (0.04...0.96).contains(point.y) else { continue }
                    points.append(.init(id:slot,point:point)); found.insert(slot)
                }
            }
        }
        points.sort { $0.id < $1.id }
        if points != previousAnchors { previousAnchors = points; anchors?(points) }
    }
    private var lastDrag: NSPoint?
    override func mouseDown(with event:NSEvent) { lastDrag = event.locationInWindow; NSCursor.closedHand.push() }
    override func mouseDragged(with event:NSEvent) {
        let point = event.locationInWindow
        if let previous = lastDrag { turn?((previous.y-point.y)*0.45,(point.x-previous.x)*0.45) }
        lastDrag = point
    }
    override func mouseUp(with event:NSEvent) { if lastDrag != nil { NSCursor.pop() }; lastDrag = nil }
    override func scrollWheel(with event:NSEvent) { zoom?(-event.scrollingDeltaY*0.005) }
    override func magnify(with event:NSEvent) {
        guard event.magnification.isFinite else { return }
        zoom?((studio?.recipe.zoom ?? 1)*Double(event.magnification))
    }
    override func resetCursorRects() { addCursorRect(bounds,cursor:.openHand) }
}

/// A portable copy of the source glTF material. Native USD import does not preserve
/// every base-color factor and packed roughness/metalness channel on macOS.
private struct MockupMaterialSpec: Decodable {
    struct Texture: Decodable {
        let file: String
        let uv: Int
        let strength: Double?
        struct Transform: Decodable { let offset:[Double]?; let scale:[Double]?; let rotation:Double? }
        let transform: Transform?
        func apply(to property:SCNMaterialProperty) {
            property.contents = Bundle.main.resourceURL?.appendingPathComponent("MockupAssets").appendingPathComponent(file)
            property.mappingChannel = uv
            property.maxAnisotropy = 8
            property.minificationFilter = .linear
            property.magnificationFilter = .linear
            property.mipFilter = .linear
            if let transform {
                let scale = transform.scale ?? [1,1], offset = transform.offset ?? [0,0]
                var matrix = SCNMatrix4MakeScale(CGFloat(scale[0]),CGFloat(scale[1]),1)
                matrix = SCNMatrix4Rotate(matrix,CGFloat(transform.rotation ?? 0),0,0,1)
                matrix.m41 = CGFloat(offset[0]); matrix.m42 = CGFloat(offset[1])
                property.contentsTransform = matrix
                property.wrapS = .repeat; property.wrapT = .repeat
            }
        }
    }
    let color: [Double]
    let metal: Double
    let rough: Double
    let alpha: String
    let emission: [Double]
    let base: Texture?
    let metalRough: Texture?
    let normal: Texture?
    let occlusion: Texture?
    let emissive: Texture?
    func material(name:String,replaceColor:Bool = false) -> SCNMaterial {
        let m = SCNMaterial(); m.name = name; m.lightingModel = .physicallyBased
        if name == "CRScreen" { return m }
        func srgb(_ v:Double) -> Double { v <= 0.0031308 ? v*12.92 : 1.055*pow(v,1/2.4)-0.055 }
        m.diffuse.contents = NSColor(srgbRed:srgb(color[0]),green:srgb(color[1]),blue:srgb(color[2]),alpha:1)
        if let base, !replaceColor {
            base.apply(to:m.diffuse)
            m.shaderModifiers = [.surface:"_surface.diffuse.rgb *= float3(\(color[0]), \(color[1]), \(color[2]));"]
        }
        m.metalness.contents = metal; m.roughness.contents = rough
        if let metalRough {
            metalRough.apply(to:m.metalness); m.metalness.textureComponents = .blue; m.metalness.intensity = metal
            metalRough.apply(to:m.roughness); m.roughness.textureComponents = .green; m.roughness.intensity = rough
        }
        normal?.apply(to:m.normal); m.normal.intensity = normal?.strength ?? 1
        occlusion?.apply(to:m.ambientOcclusion); m.ambientOcclusion.textureComponents = .red
        m.emission.contents = NSColor(srgbRed:srgb(emission[0]),green:srgb(emission[1]),blue:srgb(emission[2]),alpha:1)
        emissive?.apply(to:m.emission)
        if alpha == "BLEND" {
            if let base {
                base.apply(to:m.transparent)
                if let url = m.transparent.contents as? URL { m.transparent.contents = NSImage(contentsOf:url) }
                m.transparency = color[3]
            } else {
                m.transparent.contents = NSColor.white.withAlphaComponent(color[3])
            }
            m.transparencyMode = .aOne
            m.writesToDepthBuffer = false
        }
        return m
    }
}
