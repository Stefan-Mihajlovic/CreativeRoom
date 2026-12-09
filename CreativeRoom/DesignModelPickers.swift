import SwiftUI

private func effortName(_ value: String) -> String {
    value.lowercased() == "xhigh" ? "Extra High" : value.capitalized
}

struct ModelMenuChoice: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if selected { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
    }
}

struct CodexModelPicker: View {
    let model: ChatGPTModel
    let options: CodexModelOptions
    let models: [ChatGPTModel]
    let selectModel: (String) -> Void
    @AppStorage private var savedEffort: String?
    @AppStorage private var savedTier: String?

    init(model: ChatGPTModel, options: CodexModelOptions, models: [ChatGPTModel], selectModel: @escaping (String) -> Void) {
        self.model = model
        self.options = options
        self.models = models
        self.selectModel = selectModel
        _savedEffort = AppStorage(CodexModelOptions.effortKey(model.slug))
        _savedTier = AppStorage(CodexModelOptions.tierKey(model.slug))
    }

    private var effort: String? { options.effort(savedEffort) }
    private var tier: CodexModelOptions.Tier? { options.tier(savedTier) }
    private var title: String {
        [model.display_name, effort.map(effortName)].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 3) {
            if let tier, ["fast", "priority", "ultrafast"].contains(tier.id) {
                Image(tier.id == "ultrafast" ? .codexUltrafast : .codexFast)
                    .renderingMode(.template)
                    .foregroundStyle(.primary)
                    .help(tier.name).accessibilityLabel(Text(tier.name))
            }
            Menu {
                Text("Codex")
                ForEach(models) { item in
                    ModelMenuChoice(title: item.display_name, selected: item.slug == model.slug) { selectModel(item.slug) }
                }
                if !options.efforts.isEmpty || !options.tiers.isEmpty {
                    Divider()
                    if let effort {
                        Menu("Thinking level · \(effortName(effort))") {
                            ForEach(options.efforts, id: \.self) { level in
                                ModelMenuChoice(title: effortName(level), selected: effort == level) { savedEffort = level }
                            }
                        }
                    }
                    if !options.tiers.isEmpty {
                        Menu("Speed · \(tier?.name ?? "Standard")") {
                            ModelMenuChoice(title: "Standard", selected: tier == nil) { savedTier = "" }
                            ForEach(options.tiers) { item in
                                ModelMenuChoice(title: item.name, selected: tier?.id == item.id) { savedTier = item.id }
                                    .help(item.description)
                            }
                        }
                    }
                    Button("Reset model defaults") {
                        savedEffort = nil
                        savedTier = nil
                    }
                    .disabled(savedEffort == nil && savedTier == nil)
                }
            } label: {
                Text(title).font(.caption.weight(.medium)).lineLimit(1)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("Choose model, thinking level and speed")
        }
    }
}

struct AntigravityModelFamily: Identifiable {
    let id, name: String
    var variants: [ChatGPTModel]
    let isOrchestrator: Bool
    private static let levels = ["minimal", "low", "medium", "high", "xhigh", "max", "ultra"]

    static func groups(in models: [ChatGPTModel]) -> [Self] {
        var families: [Self] = []
        for model in models {
            let title = model.display_name
            let suffix = parenthetical(title)
            let orchestrator = title.hasPrefix("Orchestrator (") && suffix != nil
            let level = suffix?.lowercased()
            let hasEffort = level.map { levels.contains($0) && model.slug.hasSuffix("-" + $0) } ?? false
            let name = hasEffort || orchestrator ? String(title.dropLast((suffix?.count ?? 0) + 2)).trimmingCharacters(in: .whitespaces) : title
            let id = hasEffort ? String(model.slug.dropLast((level?.count ?? 0) + 1)) : orchestrator ? "orchestrator" : model.slug
            if let i = families.firstIndex(where: { $0.id == id }) {
                families[i].variants.append(model)
            } else {
                families.append(Self(id: id, name: name, variants: [model], isOrchestrator: orchestrator))
            }
        }
        return families
    }

    private static func parenthetical(_ title: String) -> String? {
        guard title.last == ")", let start = title.lastIndex(of: "(") else { return nil }
        return String(title[title.index(after: start)..<title.index(before: title.endIndex)])
    }

    func variantName(_ model: ChatGPTModel) -> String {
        guard name != model.display_name, let value = Self.parenthetical(model.display_name) else { return "" }
        return isOrchestrator ? value : effortName(value)
    }

    var orderedVariants: [ChatGPTModel] {
        guard !isOrchestrator else { return variants }
        return variants.sorted {
            (Self.levels.firstIndex(of: Self.parenthetical($0.display_name)?.lowercased() ?? "") ?? 0) <
            (Self.levels.firstIndex(of: Self.parenthetical($1.display_name)?.lowercased() ?? "") ?? 0)
        }
    }
}

struct AntigravityModelPicker: View {
    let catalog: AntigravityDesignClient.Catalog
    let selected: String
    let selectModel: (String) -> Void
    @AppStorage("creativeRoomLastGoogleTokens") private var lastTokens = -1

    private var families: [AntigravityModelFamily] { AntigravityModelFamily.groups(in: catalog.models) }
    private var current: AntigravityModelFamily? { families.first { $0.variants.contains { $0.slug == selected } } }

    private func preferred(in family: AntigravityModelFamily) -> ChatGPTModel {
        let last = UserDefaults.standard.string(forKey: "designGoogleVariant-" + family.id)
        return family.variants.first { $0.slug == selected } ?? family.variants.first { $0.slug == last } ?? family.variants[0]
    }

    private func choose(_ variant: ChatGPTModel, in family: AntigravityModelFamily) {
        UserDefaults.standard.set(variant.slug, forKey: "designGoogleVariant-" + family.id)
        selectModel(variant.slug)
    }

    private func title(for family: AntigravityModelFamily) -> String {
        let variant = family.variantName(preferred(in: family))
        return variant.isEmpty ? family.name : family.name + " · " + variant
    }

    var body: some View {
        Menu {
            Text("Google Antigravity")
            ForEach(families) { family in
                if family.variants.count > 1 {
                    Menu {
                        Text(family.isOrchestrator ? "Model" : "Thinking effort")
                        ForEach(family.orderedVariants) { variant in
                            ModelMenuChoice(title: family.variantName(variant), selected: variant.slug == selected) {
                                choose(variant, in: family)
                            }
                        }
                    } label: {
                        // Submenu titles do not expose the native on/off state of a selectable row.
                        Text((current?.id == family.id ? "✓  " : "") + title(for: family))
                    }
                } else if let variant = family.variants.first {
                    ModelMenuChoice(title: title(for: family), selected: variant.slug == selected) {
                        choose(variant, in: family)
                    }
                }
            }
            Divider()
            Menu("View Usage") {
                if lastTokens >= 0 { Text("Last request · " + lastTokens.formatted() + " tokens") }
                if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.antigravity") {
                    Button("Open Antigravity") { NSWorkspace.shared.openApplication(at: app, configuration: .init()) }
                        .help("View quota in Settings → Models")
                } else {
                    Link("Model quota help", destination: URL(string: "https://antigravity.google/docs/cli/commands/usage")!)
                }
            }
            if let plan = catalog.plan { Text(plan) }
            if let url = catalog.upgradeURL { Link("Upgrade", destination: url) }
        } label: {
            Text(current.map { title(for: $0) } ?? "Google Antigravity").font(.caption.weight(.medium)).lineLimit(1)
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("Choose Antigravity model and thinking effort")
    }
}

struct DesignModelPicker: View {
    let provider: String
    let models: [ChatGPTModel]
    let model: String
    let googleCatalog: AntigravityDesignClient.Catalog?
    let selectModel: (String) -> Void
    private var providerName: String { DesignProviderOption.options.first { $0.id == provider }?.name ?? provider }

    var body: some View {
        if provider == "codex", let selected = models.first(where: { $0.slug == model }), let options = selected.codexOptions {
            CodexModelPicker(model: selected, options: options, models: models, selectModel: selectModel)
                .id(selected.slug)
        } else if provider == "antigravity", let googleCatalog {
            AntigravityModelPicker(catalog: googleCatalog, selected: model, selectModel: selectModel)
        } else {
            Menu {
                Text(providerName)
                ForEach(models) { option in
                    ModelMenuChoice(title: option.display_name, selected: model == option.slug) {
                        selectModel(option.slug)
                    }
                }
            } label: {
                Text(models.first { $0.slug == model }?.display_name ?? providerName).font(.caption.weight(.medium)).lineLimit(1)
            }.menuStyle(.borderlessButton).fixedSize()
        }
    }
}
