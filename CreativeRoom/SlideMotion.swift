import SwiftUI

enum SlideEffectKind: String, CaseIterable, Codable {
    case appear = "Appear", fadeIn = "Fade in", flyIn = "Fly in"
    case pulse = "Pulse"
    case disappear = "Disappear", fadeOut = "Fade out", flyOut = "Fly out"
    var entrance: Bool { [.appear, .fadeIn, .flyIn].contains(self) }
    var exit: Bool { [.disappear, .fadeOut, .flyOut].contains(self) }
    var instant: Bool { self == .appear || self == .disappear }
}
enum SlideStart: String, CaseIterable, Codable { case click = "On click", after = "After previous", with = "With previous" }
struct SlideEffect: Codable, Equatable, Identifiable {
    var id = UUID()
    var kind = SlideEffectKind.fadeIn
    var start = SlideStart.click
    var order = 1
    var duration = 500
    var delay = 0
    var direction: PrototypeDirection?
    var edge: PrototypeDirection { direction ?? (kind.entrance ? .left : .right) }
    var motionPath: String {
        let v = edge.vector
        let offset = "\(Int(v.width)) \(Int(v.height))"
        return kind.entrance ? "M \(offset) L 0 0" : "M 0 0 L \(offset)"
    }
    func sample(_ t: Double, base: Layer, size: CGSize, into layer: inout Layer) {
        if kind.entrance { layer.x = base.x; layer.y = base.y }
        switch kind {
        case .appear: layer.opacity = base.opacity
        case .disappear: layer.opacity = 0
        case .fadeIn: layer.opacity = base.opacity * t
        case .fadeOut: layer.opacity = base.opacity * (1 - t)
        case .flyIn, .flyOut:
            let distance = kind.entrance ? 1 - t : t
            layer.opacity = kind.entrance || t < 1 ? base.opacity : 0
            layer.x = base.x + size.width * edge.vector.width * distance
            layer.y = base.y + size.height * edge.vector.height * distance
        case .pulse: layer.opacity *= 1 - 0.65 * sin(t * .pi)
        }
    }
    var length: Int { kind.instant ? 1 : duration }
    var valid: Bool { (1...9999).contains(order) && (1...10000).contains(duration) && (0...10000).contains(delay) }
}
struct SlideTransition: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable { case none = "None", fade = "Fade", push = "Push", cover = "Cover", smart = "Smart animate" }
    var kind = Kind.none
    var direction = PrototypeDirection.left
    var duration = 500
    var reversedMotion: PrototypeMotion {
        var reverse = motion
        if kind == .cover { reverse.animation = .moveOut }
        reverse.direction = switch direction { case .up: .down; case .down: .up; case .left: .right; case .right: .left }
        return reverse
    }
    var motion: PrototypeMotion {
        let animation: PrototypeAnimation = switch kind { case .none: .instant; case .fade: .dissolve; case .push: .push; case .cover: .moveIn; case .smart: .smart }
        return PrototypeMotion(animation: animation, easing: .easeBoth, duration: duration, direction: direction)
    }
}

// Group zero plays on arrival. Each click starts one additional group.
struct SlideTimeline {
    struct Cue {
        let layer: UUID
        let effect: SlideEffect
        let group, offset: Int
        var end: Int { offset + effect.length }
    }
    let art: Artboard
    let cues: [Cue]
    var last: Int { cues.last?.group ?? 0 }
    init(_ art: Artboard) {
        self.art = art
        let effects = art.scene.ordered.filter(\.visible).flatMap { item in (item.layer.slideEffects ?? []).map { (item.id, $0) } }
        let sorted = effects.enumerated().sorted { ($0.element.1.order, $0.offset) < ($1.element.1.order, $1.offset) }
        var group = 0, previousStart = 0, groupEnd = 0
        cues = sorted.map { entry in
            let (layer, effect) = entry.element
            if effect.start == .click { group += 1; previousStart = 0; groupEnd = 0 }
            let start = (effect.start == .after ? groupEnd : previousStart) + effect.delay
            previousStart = start
            groupEnd = max(groupEnd, start + effect.length)
            return Cue(layer: layer, effect: effect, group: group, offset: start)
        }
    }
    func duration(of group: Int) -> Int { cues.lazy.filter { $0.group == group }.map(\.end).max() ?? 0 }
    func sample(group: Int, elapsed: Double) -> Artboard {
        guard !cues.isEmpty else { return art }
        var page = art
        let indices = Dictionary(uniqueKeysWithValues: art.layers.indices.map { (art.layers[$0].id, $0) })
        var initial = Set<UUID>()
        var hiddenByBuild = Set<UUID>()
        for cue in cues {
            guard let i = indices[cue.layer] else { continue }
            if initial.insert(cue.layer).inserted && cue.effect.kind.entrance {
                page.layers[i].opacity = 0
                hiddenByBuild.insert(cue.layer)
            }
            guard cue.group <= group, cue.group < group || elapsed >= Double(cue.offset) else { continue }
            let t = cue.group < group ? 1.0 : max(0, min(1, (elapsed - Double(cue.offset)) / Double(cue.effect.length)))
            let base = art.layers[i]
            if cue.effect.kind.entrance { hiddenByBuild.remove(cue.layer) }
            if cue.effect.kind.exit && (cue.effect.kind.instant || t == 1) { hiddenByBuild.insert(cue.layer) }
            cue.effect.sample(t, base: base, size: art.rect.size, into: &page.layers[i])
        }
        for id in hiddenByBuild {
            if let index = indices[id] { page.layers[index].visible = false }
        }
        return page
    }
}

struct SlideAnimationPreview {
    let id = UUID()
    let layer: UUID
    let slideSize: CGSize
    let effect: SlideEffect
}

struct SlideEffectsInspector: View {
    let layer: Layer
    let nextOrder: Int
    let preview: (SlideEffect) -> Void
    let apply: ([SlideEffect]) -> Void
    private func binding(_ effect: SlideEffect) -> Binding<SlideEffect> {
        Binding(get: { effect }, set: { updated in apply((layer.slideEffects ?? []).map { $0.id == updated.id ? updated : $0 }) })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Object animations").font(.headline)
                Spacer()
                Menu {
                    ForEach(SlideEffectKind.allCases, id: \.self) { kind in
                        Button(kind.rawValue) { apply((layer.slideEffects ?? []) + [SlideEffect(kind: kind, order: min(9999, nextOrder))]) }
                    }
                } label: { Image(systemName: "plus") }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Add animation")
            }
            ForEach((layer.slideEffects ?? []).sorted { $0.order < $1.order }) { effect in
                let value = binding(effect)
                HStack {
                    Picker("Effect", selection: value.kind) { ForEach(SlideEffectKind.allCases, id: \.self) { Text($0.rawValue) } }.labelsHidden()
                    Button { preview(effect) } label: { Image(systemName: "play.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Preview animation")
                    Button { apply((layer.slideEffects ?? []).filter { $0.id != effect.id }) } label: { Image(systemName: "trash") }
                        .buttonStyle(.plain).accessibilityLabel("Remove animation")
                }
                if effect.kind == .flyIn || effect.kind == .flyOut {
                    Picker(effect.kind.entrance ? "From" : "To", selection: Binding(get: { effect.edge }, set: { value.direction.wrappedValue = $0 })) {
                        ForEach(PrototypeDirection.allCases, id: \.self) { Text($0.rawValue) }
                    }
                }
                Picker("Start", selection: value.start) { ForEach(SlideStart.allCases, id: \.self) { Text($0.rawValue) } }
                Stepper("Order  \(effect.order)", value: value.order, in: 1...9999)
                if !effect.kind.instant { SlideTimeField(title: "Duration", value: value.duration, range: 1...10000) }
                SlideTimeField(title: "Delay", value: value.delay, range: 0...10000)
                Divider()
            }
        }
    }
}
struct SlideTimeField: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var body: some View {
        HStack {
            Text(title); Spacer()
            TextField(title, value: Binding(get: { value }, set: { value = min(range.upperBound, max(range.lowerBound, $0)) }),
                      format: .number.grouping(.never)).labelsHidden().frame(width: 58)
            Text("ms").foregroundStyle(.secondary)
        }
    }
}
struct SlideTransitionInspector: View {
    @Binding var transition: SlideTransition
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Slide transition").font(.headline)
            Picker("On arrival", selection: $transition.kind) { ForEach(SlideTransition.Kind.allCases, id: \.self) { Text($0.rawValue) } }
            if [.cover,.push].contains(transition.kind) {
                Picker("Direction", selection: $transition.direction) { ForEach(PrototypeDirection.allCases, id: \.self) { Text($0.rawValue) } }
            }
            if transition.kind != .none { SlideTimeField(title: "Duration", value: $transition.duration, range: 1...10000) }
        }
    }
}
