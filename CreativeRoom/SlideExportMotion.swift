import AppKit
import CryptoKit

/// A run of consecutive layers with the same animation owners can be painted together.
/// Keeping the full slide coordinate system preserves clipping, alignment and z-order.
struct SlideArtwork {
    let file: String
    let owners: [UUID]
    var bounds: CGRect?
    var morphName: String?
    var native: Layer?
}
struct ExportedSlide {
    let size: CGSize
    let speakerNotes: String?
    let transition: SlideTransition
    let cues: [SlideTimeline.Cue]
    let pictures: [SlideArtwork]

    @MainActor init(art: Artboard, slide: Layer, number: Int, images: URL, morphObjects: Bool = false, editable: Bool = false) throws {
        size = art.rect.size
        speakerNotes = slide.speakerNotes
        transition = slide.slideTransition ?? SlideTransition()
        let timeline = SlideTimeline(art)
        cues = timeline.cues
        let scale = min(2, 2560 / max(art.width, art.height))
        let animated = Set(cues.map(\.layer))
        let scene = art.scene
        // Ancestor compositing and masks must keep their backdrop when rasterized.
        let separable = editable && !scene.ordered.contains { item in
            let layer = item.layer
            return layer.maskMode != nil || layer.booleanOperation != nil ||
                (scene.children[item.id]?.isEmpty == false && (layer.opacity < 1 || layer.effects?.isEmpty == false)) ||
                layer.effects?.contains { $0.kind.usesBackdrop } == true ||
                layer.fillStack.contains { $0.blend ?? .normal != .normal }
        }
        let native = separable ? Set(scene.ordered.filter { PowerPointShape.supports($0) }.map(\.id)) : []
        if animated.isEmpty && !morphObjects && native.isEmpty {
            let file = "slide\(number).png"
            try BoardRenderer.png(art, scale: scale).write(to: images.appendingPathComponent(file))
            pictures = [SlideArtwork(file: file, owners: [])]
            return
        }
        var names: [UUID: String] = [:]
        var siblingCounts: [String: Int] = [:]
        if morphObjects {
            for item in scene.ordered {
                guard let parent = item.layer.parentID else { names[item.id] = "!!Slide"; continue }
                let scope = (names[parent] ?? "") + "/" + item.layer.kind.rawValue + "/" + item.layer.name
                let ordinal = siblingCounts[scope, default: 0]
                siblingCounts[scope] = ordinal + 1
                let digest = SHA256.hash(data: Data((scope + "/" + String(ordinal)).utf8))
                names[item.id] = "!!" + digest.prefix(16).map { String(format: "%02x", $0) }.joined()
            }
        }
        var runs: [(owners: [UUID], layers: Set<UUID>)] = []
        for item in scene.ordered where item.visible {
            let owners = ([item.id] + scene.ancestors(of: item.id)).filter(animated.contains)
            if !morphObjects, !native.contains(item.id), let previous = runs.last, previous.layers.isDisjoint(with: native), previous.owners == owners { runs[runs.count-1].layers.insert(item.id) }
            else { runs.append((owners, [item.id])) }
        }
        pictures = try runs.enumerated().compactMap { index, run in
            if run.layers.count == 1, let id = run.layers.first, native.contains(id), let item = scene.byID[id] {
                return SlideArtwork(file: "", owners: run.owners, bounds: item.visualRect, morphName: names[id], native: item.layer)
            }
            var part = art
            let ancestors = Set(run.layers.flatMap(scene.ancestors))
            part.transparent = true
            part.layers = art.layers.compactMap { layer in
                if run.layers.contains(layer.id) { return layer }
                guard ancestors.contains(layer.id) else { return nil }
                var container = layer
                container.frameFill = false; container.strokes = nil; container.strokeWidth = 0; container.effects = nil
                return container
            }
            let file = "slide\(number)-\(index+1).png"
            var bounds = art.rect
            var name: String?
            if morphObjects, let id = run.layers.first, let item = scene.byID[id] {
                let local = EffectRenderer.visualBounds(item.layer, children: [:], exact: true)
                bounds = local.applying(item.parentToPage)
                    .integral.intersection(item.clip).intersection(art.rect)
                guard !bounds.isEmpty else { return nil }
                name = names[id]
            }
            try BoardRenderer.png(part, scale: scale, bounds: bounds).write(to: images.appendingPathComponent(file))
            return SlideArtwork(file: file, owners: run.owners, bounds: bounds, morphName: name)
        }
    }
    var pptTransition: String {
        guard transition.kind != .none else { return "" }
        let direction: String = switch transition.direction { case .left: "l"; case .right: "r"; case .up: "u"; case .down: "d" }
        let effect = [.fade, .smart].contains(transition.kind) ? "<p:fade/>" : "<p:\(transition.kind == .cover ? "cover" : "push") dir=\"\(direction)\"/>"
        let speed = transition.duration < 450 ? "fast" : transition.duration > 900 ? "slow" : "med"
        let compatible = #"<p:transition spd="\#(speed)" p14:dur="\#(transition.duration)">\#(effect)</p:transition>"#
        guard transition.kind == .smart, pictures.contains(where: { $0.morphName != nil }) else { return compatible }
        return """
        <mc:AlternateContent xmlns:p159="http://schemas.microsoft.com/office/powerpoint/2015/09/main"><mc:Choice Requires="p159"><p:transition spd="\(speed)" p14:dur="\(transition.duration)"><p159:morph option="byObject"/></p:transition></mc:Choice><mc:Fallback>\(compatible)</mc:Fallback></mc:AlternateContent>
        """
    }

    var pptTiming: String {
        guard !cues.isEmpty else { return "" }
        var nextID = 2
        func id() -> Int { nextID += 1; return nextID }
        func condition(_ delay: String) -> String { #"<p:stCondLst><p:cond delay="\#(delay)"/></p:stCondLst>"# }
        func parallel(_ children: String, delay: String) -> String {
            #"<p:par><p:cTn id="\#(id())" fill="hold">\#(condition(delay))<p:childTnLst>\#(children)</p:childTnLst></p:cTn></p:par>"#
        }
        func behavior(_ shape: Int, _ duration: Int, attribute: String? = nil) -> String {
            let attr = attribute.map { "<p:attrNameLst><p:attrName>\($0)</p:attrName></p:attrNameLst>" } ?? ""
            return #"<p:cBhvr><p:cTn id="\#(id())" dur="\#(duration)" fill="hold"/><p:tgtEl><p:spTgt spid="\#(shape)"/></p:tgtEl>\#(attr)</p:cBhvr>"#
        }
        func effect(_ cue: SlideTimeline.Cue, _ shape: Int) -> String {
            let kind = cue.effect.kind, length = cue.effect.length
            let cls = kind.entrance ? "entr" : kind.exit ? "exit" : "emph"
            func visibility(_ visible: Bool) -> String {
                #"<p:set>\#(behavior(shape,1,attribute:"style.visibility"))<p:to><p:strVal val="\#(visible ? "visible" : "hidden")"/></p:to></p:set>"#
            }
            var actions = kind.entrance ? visibility(true) : ""
            let preset: Int
            switch kind {
            case .appear, .disappear: preset = 1
            case .fadeIn, .fadeOut:
                preset = 10
                actions += #"<p:animEffect transition="\#(kind.entrance ? "in" : "out")" filter="fade">\#(behavior(shape,length))</p:animEffect>"#
            case .flyIn, .flyOut:
                preset = 2
                let path = cue.effect.motionPath + " E"
                actions += #"<p:animMotion origin="layout" path="\#(path)" pathEditMode="relative">\#(behavior(shape,length))</p:animMotion>"#
            case .pulse:
                preset = 0
                let values = [(0,"1"),(50000,"0.35"),(100000,"1")].map { #"<p:tav tm="\#($0.0)"><p:val><p:fltVal val="\#($0.1)"/></p:val></p:tav>"# }.joined()
                actions += #"<p:anim calcmode="lin" valueType="num">\#(behavior(shape,length,attribute:"style.opacity"))<p:tavLst>\#(values)</p:tavLst></p:anim>"#
            }
            if kind.exit { actions += parallel(visibility(false), delay: String(kind.instant ? 0 : length)) }
            let node = cue.effect.start == .click ? "clickEffect" : cue.effect.start == .with ? "withEffect" : "afterEffect"
            return #"<p:par><p:cTn id="\#(id())" presetID="\#(preset)" presetClass="\#(cls)" presetSubtype="0" fill="hold" nodeType="\#(node)">\#(condition(String(cue.offset)))<p:childTnLst>\#(actions)</p:childTnLst></p:cTn></p:par>"#
        }
        let groups = Dictionary(grouping: cues, by: \.group)
        let sequence = groups.keys.sorted().map { group in
            let list = (groups[group] ?? []).map { cue in
                pictures.indices.filter { pictures[$0].owners.contains(cue.layer) }.map { effect(cue,$0+2) }.joined()
            }.joined()
            return parallel(parallel(list, delay: "0"), delay: group == 0 ? "0" : "indefinite")
        }.joined()
        return """
        <p:timing><p:tnLst><p:par><p:cTn id="1" dur="indefinite" restart="never" nodeType="tmRoot"><p:childTnLst><p:seq concurrent="1" nextAc="seek"><p:cTn id="2" dur="indefinite" nodeType="mainSeq"><p:childTnLst>\(sequence)</p:childTnLst></p:cTn><p:prevCondLst><p:cond evt="onPrev" delay="0"><p:tgtEl><p:sldTgt/></p:tgtEl></p:cond></p:prevCondLst><p:nextCondLst><p:cond evt="onNext" delay="0"><p:tgtEl><p:sldTgt/></p:tgtEl></p:cond></p:nextCondLst></p:seq></p:childTnLst></p:cTn></p:par></p:tnLst></p:timing>
        """
    }
    func odpTiming(page: Int) -> String {
        guard !cues.isEmpty || transition.kind != .none else { return "" }
        func seconds(_ ms: Int) -> String { "\(Double(ms)/1000)s" }
        var sequence = ""
        if transition.kind != .none {
            let type = [.fade, .smart].contains(transition.kind) ? "fade" : transition.kind == .push ? "pushWipe" : "slideWipe"
            let subtype = switch transition.direction { case .left: "fromRight"; case .right: "fromLeft"; case .up: "fromBottom"; case .down: "fromTop" }
            sequence = #"<anim:par smil:begin="page\#(page).begin"><anim:transitionFilter smil:dur="\#(seconds(transition.duration))" smil:targetElement="page\#(page)" smil:type="\#(type)" smil:subtype="\#(type == "fade" ? "crossfade" : subtype)"/></anim:par>"#
        }
        let groups = Dictionary(grouping: cues, by: \.group)
        let steps = groups.keys.sorted().map { group in
            let actions = (groups[group] ?? []).map { cue in
                pictures.indices.filter { pictures[$0].owners.contains(cue.layer) }.map { i in
                    let target = #"smil:targetElement="p\#(page)s\#(i+2)""#
                    let kind = cue.effect.kind, duration = seconds(cue.effect.length)
                    func visibility(_ visible: Bool, at: String) -> String {
                        #"<anim:set \#(target) smil:attributeName="visibility" smil:to="\#(visible ? "visible" : "hidden")" smil:begin="\#(at)" smil:dur="0.001s" smil:fill="hold"/>"#
                    }
                    var effects = kind.entrance ? visibility(true, at: "0s") : ""
                    switch kind {
                    case .fadeIn, .fadeOut:
                        effects += #"<anim:transitionFilter \#(target) smil:type="fade" smil:mode="\#(kind.entrance ? "in" : "out")" smil:dur="\#(duration)" smil:fill="hold"/>"#
                    case .flyIn, .flyOut:
                        let path = cue.effect.motionPath
                        effects += #"<anim:animateMotion \#(target) svg:path="\#(path)" smil:dur="\#(duration)" smil:fill="hold"/>"#
                    case .pulse:
                        effects += #"<anim:animate \#(target) smil:attributeName="opacity" smil:values="1;0.35;1" smil:dur="\#(duration)" smil:fill="hold"/>"#
                    default: break
                    }
                    if kind.exit { effects += visibility(false, at: kind.instant ? "0s" : duration) }
                    let cls = kind.entrance ? "entrance" : kind.exit ? "exit" : "emphasis"
                    let mode = cue.effect.start == .click ? "on-click" : cue.effect.start == .with ? "with-previous" : "after-previous"
                    return #"<anim:par smil:begin="\#(seconds(cue.offset))" smil:fill="hold" presentation:node-type="\#(mode)" presentation:preset-class="\#(cls)">\#(effects)</anim:par>"#
                }.joined()
            }.joined()
            return #"<anim:par smil:begin="\#(group == 0 ? "0s" : "next")" smil:fill="hold"><anim:par smil:begin="0s" smil:fill="hold">\#(actions)</anim:par></anim:par>"#
        }.joined()
        if !steps.isEmpty { sequence += #"<anim:seq presentation:node-type="main-sequence">\#(steps)</anim:seq>"# }
        return #"<anim:par presentation:node-type="timing-root">\#(sequence)</anim:par>"#
    }
}
