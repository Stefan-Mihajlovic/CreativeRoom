import SwiftUI

enum PrototypeTrigger: String, CaseIterable, Codable {
    case tap = "On tap", drag = "On drag", enter = "Mouse enter", leave = "Mouse leave"
    case down = "Mouse down", up = "Mouse up", hover = "While hovering", press = "While pressing"
    case key = "Key press", delay = "After delay"
}
enum PrototypeAction: String, CaseIterable, Codable {
    case setVariable = "Set variable", conditional = "Conditional", setMode = "Set variable mode", openLink = "Open link", scrollTo = "Scroll to", changeTo = "Change to"
    case navigate = "Navigate to", back = "Back", overlay = "Open overlay", swap = "Swap overlay", close = "Close overlay"
    var needsDestination: Bool { [.navigate,.overlay,.swap,.conditional,.scrollTo,.changeTo].contains(self) }
}
enum PrototypeAnimation: String, CaseIterable, Codable {
    case instant = "Instant", dissolve = "Dissolve", smart = "Smart animate", moveIn = "Move in", moveOut = "Move out"
    case push = "Push", slideIn = "Slide in", slideOut = "Slide out"
    var directional: Bool { ![.instant, .dissolve, .smart].contains(self) }
}
enum PrototypeDirection: String, CaseIterable, Codable {
    case left = "Left", right = "Right", up = "Up", down = "Down"
    var vector: CGSize {
        switch self {
        case .left: CGSize(width: -1, height: 0)
        case .right: CGSize(width: 1, height: 0)
        case .up: CGSize(width: 0, height: -1)
        case .down: CGSize(width: 0, height: 1)
        }
    }
}
enum PrototypeEasing: String, CaseIterable, Codable {
    case linear = "Linear", easeIn = "Ease in", easeOut = "Ease out", easeBoth = "Ease in and out"
    case gentle = "Gentle spring", quick = "Quick spring", bouncy = "Bouncy spring", slow = "Slow spring"
    case inBack = "Ease in back", outBack = "Ease out back", bothBack = "Ease in and out back"
    case custom = "Custom Bézier", spring = "Custom spring"
}
struct PrototypeCurve: Codable, Equatable {
    var x1 = 0.25, y1 = 0.1, x2 = 0.25, y2 = 1.0
    func value(_ x: Double) -> Double {
        func cubic(_ t: Double, _ a: Double, _ b: Double) -> Double {
            3*(1-t)*(1-t)*t*a + 3*(1-t)*t*t*b + t*t*t
        }
        var lo = 0.0, hi = 1.0
        for _ in 0..<15 {
            let t = (lo + hi) / 2
            if cubic(t, x1, x2) < x { lo = t } else { hi = t }
        }
        return cubic((lo + hi) / 2, y1, y2)
    }
}
struct PrototypeSpring: Equatable, Codable {
    var stiffness = 180.0, damping = 20.0, mass = 1.0
    var spring: Spring { Spring(mass: mass, stiffness: stiffness, damping: damping) }
}
struct PrototypeMotion: Equatable, Codable {
    var animation = PrototypeAnimation.instant
    var easing = PrototypeEasing.easeOut
    var duration = 300
    var direction = PrototypeDirection.left
    var curve = PrototypeCurve()
    var spring = PrototypeSpring()
    var matchLayers = false

    func progress(_ fraction: Double) -> Double {
        guard fraction > 0, fraction < 1 else { return min(1, max(0, fraction)) }
        switch easing {
        case .linear: return fraction
        case .easeIn: return PrototypeCurve(x1: 0.42, y1: 0, x2: 1, y2: 1).value(fraction)
        case .easeOut: return PrototypeCurve(x1: 0, y1: 0, x2: 0.58, y2: 1).value(fraction)
        case .easeBoth: return PrototypeCurve(x1: 0.42, y1: 0, x2: 0.58, y2: 1).value(fraction)
        case .inBack: return PrototypeCurve(x1: 0.6, y1: -0.28, x2: 0.735, y2: 0.045).value(fraction)
        case .outBack: return PrototypeCurve(x1: 0.175, y1: 0.885, x2: 0.32, y2: 1.275).value(fraction)
        case .bothBack: return PrototypeCurve(x1: 0.68, y1: -0.55, x2: 0.265, y2: 1.55).value(fraction)
        case .spring: return spring.spring.value(target: 1.0, time: fraction * spring.spring.settlingDuration)
        case .custom: return curve.value(fraction)
        default:
            let decay = easing == .slow ? 5.5 : easing == .quick ? 10.0 : 7.0
            let frequency = easing == .bouncy ? 15.0 : easing == .gentle ? 5.0 : 9.0
            return 1 - exp(-decay*fraction) * (cos(frequency*fraction) + decay/frequency*sin(frequency*fraction))
        }
    }

    // The outgoing and incoming screens share a viewport. Outgoing-on-top transitions
    // reverse the painting order, so moving away reveals the destination underneath.
    func placement(_ t: Double) -> (old: Double, new: Double, oldAlpha: Double, newAlpha: Double, oldOnTop: Bool) {
        let fade = min(1, max(0, t))
        switch animation {
        case .moveIn: return (0, t-1, 1, 1, false)
        case .moveOut: return (t, 0, 1, 1, true)
        case .push: return (t, t-1, 1, 1, false)
        case .slideIn: return (t*0.25, t-1, 1-fade, 1, false)
        case .slideOut: return (t, (t-1)*0.25, 1, fade, true)
        case .instant: return (0, 0, 0, 1, false)
        case .smart, .dissolve: return (0, 0, 1, fade, false)
        }
    }
}

struct PrototypeInteraction: Identifiable, Equatable, Codable {
    var id = UUID()
    var trigger = PrototypeTrigger.tap
    var action = PrototypeAction.navigate
    var destination: UUID?
    var motion = PrototypeMotion()
    var variableID: UUID?
    var stateValue: String?
    var elseDestination: UUID?
    var collectionID: UUID?
    var modeID: UUID?
    var instanceID: UUID?
    var url: String?
    var durationVariable: UUID?
    var easingVariable: UUID?
    var delay = 800
    var key = "Space"
    var valid: Bool {
        (1...10000).contains(delay) && (1...10000).contains(motion.duration) &&
        (0...1).contains(motion.curve.x1) && (0...1).contains(motion.curve.x2) &&
        (0.1...1000).contains(motion.spring.stiffness) && (0.1...100).contains(motion.spring.damping) &&
        (0.1...100).contains(motion.spring.mass) && (-3...3).contains(motion.curve.y1) && (-3...3).contains(motion.curve.y2)
    }
}
extension Layer {
    var interactions: [PrototypeInteraction] {
        get { prototypeInteractions ?? prototypeTarget.map { [PrototypeInteraction(id: id, destination: $0)] } ?? [] }
        set { prototypeInteractions = newValue.isEmpty ? nil : newValue; prototypeTarget = nil }
    }
}

struct InteractionInspector: View {
    var design = Design()
    let layer: Layer
    let boards: [Artboard]
    let apply: ([PrototypeInteraction]) -> Void
    @Binding var editing: UUID?
    private func write(_ interaction: PrototypeInteraction) {
        var list = layer.interactions
        if let i = list.firstIndex(where: { $0.id == interaction.id }) { list[i] = interaction; apply(list) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Interactions").font(.headline)
                Spacer()
                Button {
                    var next = PrototypeInteraction()
                    next.trigger = PrototypeTrigger.allCases.first { trigger in !layer.interactions.contains { $0.trigger == trigger } } ?? .key
                    apply(layer.interactions + [next]); editing = next.id
                } label: { Image(systemName: "plus") }.buttonStyle(.plain).accessibilityLabel("Add interaction")
            }
            ForEach(layer.interactions) { interaction in
                Button { editing = interaction.id } label: {
                    HStack {
                        Text(interaction.trigger.rawValue)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        Text(boards.lazy.compactMap { $0.layers.first { $0.id == interaction.destination }?.name }.first ?? interaction.action.rawValue)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "slider.horizontal.3")
                    }.font(.callout).padding(7).contentShape(Rectangle())
                        .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                }.buttonStyle(.plain)
                .popover(isPresented: Binding(get: { editing == interaction.id }, set: { if !$0 { editing = nil } }), arrowEdge: .leading) {
                    InteractionForm(design:design,rule: Binding(get: { interaction }, set: write), boards: boards, remove: {
                        editing = nil; apply(layer.interactions.filter { $0.id != interaction.id })
                    })
                }
            }
        }.id(layer.id)
    }
}
private struct InteractionForm: View {
    var design = Design()
    @Binding var rule: PrototypeInteraction
    let boards: [Artboard]
    let remove: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var replay = Date()
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Text("Interaction").font(.headline); Spacer()
                Button(action: remove) { Image(systemName: "trash") }.buttonStyle(.plain).help("Remove interaction")
            }
            Divider()
            Picker("Trigger", selection: $rule.trigger) {
                ForEach(PrototypeTrigger.allCases, id: \.self) { Text($0.rawValue) }
            }
            if rule.trigger == .key {
                TextField("Key", text: $rule.key).help("Enter the character that activates this interaction")
            } else if rule.trigger == .delay {
                milliseconds("Delay", value: $rule.delay)
            }
            Picker("Action", selection: $rule.action) {
                ForEach(PrototypeAction.allCases, id: \.self) { Text($0.rawValue) }
            }
            if rule.action.needsDestination {
                FramePicker(title:"Destination",choices:boards.flatMap { board in
                    (rule.action == .scrollTo ? board.layers : rule.action == .changeTo ? board.layers.filter { $0.component != nil } : board.screens).map { FrameChoice(page:board,layer:$0) }
                },selection:$rule.destination,emptyOption:"No destination")
            }
            PrototypeStateFields(rule:$rule,design:design)
            Divider()
            Picker("Animation", selection: $rule.motion[dynamicMember: \.animation]) {
                ForEach(PrototypeAnimation.allCases, id: \.self) { Text($0.rawValue) }
            }
            if rule.motion.animation.directional {
                Toggle("Animate matching layers", isOn: $rule.motion.matchLayers)
                Picker("Direction", selection: $rule.motion.direction) {
                    ForEach(PrototypeDirection.allCases, id: \.self) { Text($0.rawValue) }
                }
            }
            if rule.motion.animation != .instant {
                Picker("Easing", selection: $rule.motion.easing) {
                    ForEach(PrototypeEasing.allCases, id: \.self) { Text($0.rawValue) }
                }
                if rule.motion.easing == .custom {
                    HStack {
                        ForEach([\PrototypeCurve.x1, \.y1, \.x2, \.y2], id: \.self) { path in
                            TextField("Control point", value: Binding(get: { rule.motion.curve[keyPath: path] }, set: {
                                let limit = (path == \.x1 || path == \.x2) ? 0.0...1.0 : -3.0...3.0
                                rule.motion.curve[keyPath: path] = min(limit.upperBound, max(limit.lowerBound, $0))
                            }), format: .number)
                        }
                    }
                }
                if rule.motion.easing == .spring {
                    springField("Stiffness", \.stiffness, limit: 1000)
                    springField("Damping", \.damping, limit: 100)
                    springField("Mass", \.mass, limit: 100)
                }
                milliseconds("Duration", value: $rule.motion.duration)
                Button { replay = Date() } label: {
                    TimelineView(.explicit(previewDates)) { clock in
                        let fraction = clock.date.timeIntervalSince(replay) * 1000 / Double(max(1, rule.motion.duration))
                        let t = rule.motion.progress(reduceMotion ? 1 : fraction)
                        let p = rule.motion.placement(t), dir = rule.motion.direction.vector
                        ZStack {
                            RoundedRectangle(cornerRadius: 4).fill(.secondary.opacity(0.45)).frame(width: 36, height: 23)
                                .offset(x: dir.width*46*p.old, y: dir.height*27*p.old).opacity(p.oldAlpha).zIndex(p.oldOnTop ? 1 : 0)
                            RoundedRectangle(cornerRadius: 4).fill(.purple).frame(width: rule.motion.animation == .smart ? 20+16*t : 36, height: 23)
                                .offset(x: dir.width*46*p.new, y: dir.height*27*p.new).opacity(p.newAlpha)
                        }.frame(width: 84, height: 42).clipped()
                    }.frame(maxWidth: .infinity).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 5))
                }.buttonStyle(.plain).help("Replay transition").onHover { if $0 { replay = Date() } }.onChange(of: rule.motion) { replay = Date() }
            }
        }.padding(14).frame(width: 280)
    }
    private func springField(_ label: String, _ key: WritableKeyPath<PrototypeSpring, Double>, limit: Double) -> some View {
        HStack {
            Text(label); Spacer()
            TextField(label, value: Binding(get: { rule.motion.spring[keyPath: key] }, set: {
                rule.motion.spring[keyPath: key] = min(limit, max(0.1, $0))
                rule.motion.duration = min(10000, max(1, Int(rule.motion.spring.spring.settlingDuration * 1000)))
            }), format: .number).labelsHidden().frame(width: 72)
        }
    }
    private var previewDates: [Date] {
        guard !reduceMotion else { return [replay] }
        let seconds = Double(rule.motion.duration) / 1000
        return stride(from: 0.0, to: seconds, by: 1.0/30).map { replay.addingTimeInterval($0) } + [replay.addingTimeInterval(seconds)]
    }
    private func milliseconds(_ label: String, value: Binding<Int>) -> some View {
        HStack {
            Text(label); Spacer()
            TextField(label, value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = min(10000, max(1, $0)) }),
                      format: .number.grouping(.never)).labelsHidden().frame(width: 65)
            Text("ms").foregroundStyle(.secondary)
        }
    }
}
