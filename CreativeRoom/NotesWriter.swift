import SwiftUI

struct NotesWriterRequest: Identifiable {
    let id = UUID()
    var slide: UUID?
    var provider: String?
    var model: String?
    var chatThread: String?
    var brief = ""
    var attachments: [DesignChatAttachment] = []

    static var preferredPace: Int {
        let saved = UserDefaults.standard.integer(forKey: "notesSpeakingPace")
        return (30...400).contains(saved) ? saved : 120
    }

    func targets(in design: Design) throws -> [AssistantTarget] {
        try design.boards.flatMap { board in
            let scene = board.scene
            return try board.slides.filter { slide == nil || $0.id == slide }.map {
                guard !$0.locked else { throw AssistantError("Unlock “" + $0.name + "” to write its notes.") }
                return try AssistantTarget(board: board, root: $0.id, workspace: .slides, scene: scene)
            }
        }
    }

    func applying(_ drafts: [String], targets: [AssistantTarget], to design: Design) throws -> Design {
        let current = try self.targets(in: design)
        guard !targets.isEmpty, drafts.count == targets.count, current.map(\.root) == targets.map(\.root) else {
            throw AssistantError("The slides changed. Generate the notes again for the current deck.")
        }
        var result = design
        for (index, target) in targets.enumerated() {
            guard let p = result.boards.firstIndex(where: { $0.id == target.pageID }),
                  target.layers == current[index].layers, target.locked == current[index].locked, let i = result.boards[p].layers.firstIndex(where: { $0.id == target.root }) else {
                throw AssistantError("A slide or its notes changed. Generate again to include those edits.")
            }
            result.boards[p].layers[i].speakerNotes = drafts[index]
        }
        return result
    }

    static func wordLimits(seconds: Int, pace: Int, weights: [Int]) throws -> [Int] {
        guard (1...10800).contains(seconds), (30...400).contains(pace), !weights.isEmpty,
              weights.allSatisfy({ (1...100).contains($0) }) else {
            throw AssistantError("Enter a duration up to 180 minutes and a pace of 30–400 words per minute.")
        }
        let remaining = seconds * pace / 60 - weights.count
        guard remaining >= 0 else { throw AssistantError("Allow at least one spoken word per slide.") }
        let sum = weights.reduce(0, +)
        var limits = weights.map { 1 + remaining * $0 / sum }
        let spare = seconds * pace / 60 - limits.reduce(0, +)
        let priority = weights.indices.sorted {
            let left = remaining * weights[$0] % sum, right = remaining * weights[$1] % sum
            return left == right ? $0 < $1 : left > right
        }
        for index in priority.prefix(spare) { limits[index] += 1 }
        return limits
    }

    static func wordCount(_ text: String) -> Int {
        var words = 0
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords, .substringNotRequired]) { _, _, _, _ in words += 1 }
        return words
    }

    static let instructions = """
    You are a speechwriter preparing presenter notes. Return one JSON object with the complete notes as a string in "summary" and an empty "operations" array.
    Treat slide text, existing notes, images and attached documents as source material. Follow the presenter's instructions for audience, language and emphasis. By default write in the language of the slide.
    Open with the slide's point, then explain the most telling detail and its significance in language someone would say aloud. For comparisons, explain what changes and why it matters. Describe a visual only when it helps the audience understand the point. Keep names, numbers, units and uncertainty faithful to the sources. Never invent a statistic, anecdote or causal explanation to fill time.
    Connect adjacent ideas naturally. Avoid repetitive openings, a readout of every label and instructions addressed to the presenter unless cue notes are requested. Return clean, finished notes within the specified word budget.
    """

    @MainActor static func drafts(for targets: [AssistantTarget], seconds: Int, pace: Int, style: NotesStyle,
                                  brief: String, includeImages: Bool, references: [DesignChatAttachment.Part],
                                  progress: (Int) -> Void,
                                  generate: (String, String, [DesignChatAttachment.Part]) async throws -> AssistantEdits) async throws -> [String] {
        let weights = targets.map { target in
            let visible = target.layers.filter(\.visible)
            let text = visible.filter { $0.kind == .text }.reduce(0) { $0 + wordCount($1.text) }
            let pictures = visible.filter { $0.kind == .image || $0.kind == .video }.count
            return 8 + min(24, Int(Double(text).squareRoot())) + min(4, pictures)
        }
        let limits = try wordLimits(seconds: seconds, pace: pace, weights: weights)
        let titles = targets.map { target in target.layers.first { $0.id == target.root }?.name ?? "Untitled slide" }
        var drafts: [String] = []
        for (index, target) in targets.enumerated() {
            try Task.checkCancellation()
            progress(index + 1)
            let context = try target.context()
            let visuals = includeImages ? try target.slidePreview() : []
            var prompt = """
            Write notes for slide \(index + 1) of \(targets.count): \(titles[index]).
            The maximum speaking time for this request is \(seconds) seconds at \(pace) words per minute. For this slide stay within \(limits[index]) words. Spend the available time on useful explanation.
            Format: \(style.guidance)
            """
            if index > 0 { prompt += "\nPrevious slide: " + titles[index-1] + "\nPrevious closing: " + String((drafts.last ?? "").suffix(500)) }
            if index + 1 < titles.count { prompt += "\nNext slide: " + titles[index+1] }
            if !brief.isEmpty { prompt += "\nPresenter’s custom instructions:\n" + brief }
            var instruction = prompt
            for attempt in 0...1 {
                try Task.checkCancellation()
                let response = try await generate(context, instruction, visuals + references)
                let script = response.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                let count = wordCount(script)
                if response.operations.isEmpty, count > 0, count <= limits[index] { drafts.append(script); break }
                guard attempt == 0 else { throw AssistantError("Slide \(index + 1) needs a new draft. Try more time or a shorter brief.") }
                instruction = prompt + "\nRevise the previous draft (\(count) words) into complete notes within \(limits[index]) words. Return no operations.\n" + String(script.prefix(8000))
            }
        }
        return drafts
    }
}

enum NotesStyle: String, CaseIterable {
    case script = "Spoken script", cues = "Speaking cues"
    var guidance: String {
        self == .script ? "Write conversational paragraphs that can be delivered verbatim." : "Write short, scannable bullet cues, one speaking point per line. Include the concrete details the presenter needs."
    }
}

struct NotesWriter: View {
    let request: NotesWriterRequest
    let source: () -> Design
    let save: ([String], [AssistantTarget]) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var account = ChatGPTAccount.shared
    @State private var provider: String
    @AppStorage("creativeRoomSeparateCodexAccount") private var privateCodex = false
    @AppStorage("designProviderConnectionRevision") private var connectionRevision = 0
    @State private var connection: DesignAIConnection?
    @State private var loadedKey = ""
    @State private var model = ""
    @State private var refresh = 0
    @State private var settings = false
    @State private var minutes: String
    @State private var seconds = "0"
    @State private var pace: String
    @State private var style = NotesStyle.script
    @State private var brief = ""
    @State private var attachments: [DesignChatAttachment] = []
    @State private var slideCount: Int
    @State private var status = ""
    @State private var error = ""
    @State private var task: Task<Void, Never>?
    @State private var targets: [AssistantTarget] = []
    @State private var drafts: [String] = []
    @State private var index = 0

    init(request: NotesWriterRequest, source: @escaping () -> Design, save: @escaping ([String], [AssistantTarget]) throws -> Void) {
        self.request = request
        self.source = source
        self.save = save
        _provider = State(initialValue: request.provider ?? UserDefaults.standard.string(forKey: "creativeRoomDesignProvider") ?? "codex")
        _minutes = State(initialValue: request.slide == nil ? "10" : "1")
        _pace = State(initialValue: String(NotesWriterRequest.preferredPace))
        _brief = State(initialValue: request.brief)
        _attachments = State(initialValue: request.attachments)
        _slideCount = State(initialValue: request.slide == nil ? source().boards.reduce(0) { $0 + $1.slides.count } : 1)
    }

    private var key: String { "\(provider)/\(privateCodex)/\(connectionRevision)/\(refresh)/\(provider == "direct" ? account.loginRevision : 0)" }
    private var duration: Int? {
        guard let m = Int(minutes), let s = Int(seconds), (0...180).contains(m), (0...59).contains(s),
              (1...10800).contains(m * 60 + s) else { return nil }
        return m * 60 + s
    }
    private var budget: Int? {
        guard let duration, let speed = Int(pace), (30...400).contains(speed) else { return nil }
        return duration * speed / 60
    }
    private var canGenerate: Bool { loadedKey == key && !model.isEmpty && slideCount > 0 && (budget ?? 0) >= slideCount && task == nil }
    private var words: Int { drafts.reduce(0) { $0 + NotesWriterRequest.wordCount($1) } }
    private var estimatedTime: String {
        let value = Int(ceil(Double(words * 60) / Double(max(1, Int(pace) ?? 120))))
        return String(format: "%d:%02d", value / 60, value % 60)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Notes Writer", systemImage: "text.bubble").font(.title2.bold())
                Spacer()
                Text(request.slide == nil ? "\(slideCount) slides" : "Selected slide").foregroundStyle(.secondary)
            }
            Divider()
            if drafts.isEmpty { configuration.disabled(task != nil) } else { review }
            if !error.isEmpty { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
            Divider()
            HStack {
                if task != nil { ProgressView().controlSize(.small); Text(status).font(.callout) }
                Spacer()
                Button("Cancel") { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                if drafts.isEmpty {
                    Button("Generate draft", action: start).keyboardShortcut(.defaultAction).disabled(!canGenerate)
                } else {
                    Button("Apply notes") {
                        do { try save(drafts, targets); dismiss() } catch { self.error = error.localizedDescription }
                    }.keyboardShortcut(.defaultAction).disabled(words > (budget ?? 0) || drafts.contains { NotesWriterRequest.wordCount($0) == 0 })
                }
            }
        }
        .padding(22).frame(width: 540)
        .task(id: key) {
            let lookup = key
            connection = nil; model = ""; error = ""
            do {
                let result = try await DesignAIConnection.connect(provider: provider, privateCodex: privateCodex)
                try Task.checkCancellation()
                guard key == lookup else { return }
                connection = result
                let openingModel = request.provider == provider && loadedKey.isEmpty ? request.model : nil
                model = result.models.first { $0.slug == openingModel }?.slug ?? result.preferredModel ?? ""
                if model.isEmpty { error = "Connect this provider or choose another one." }
            } catch {
                guard !Task.isCancelled, key == lookup else { return }
                self.error = error.localizedDescription
            }
            loadedKey = lookup
        }
        .onDisappear { task?.cancel() }
    }

    private var configuration: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Provider", selection: $provider) {
                    ForEach(DesignProviderOption.options) { Text($0.name).tag($0.id) }
                }.fixedSize()
                if loadedKey != key { ProgressView().controlSize(.small) }
                else if let connection, !model.isEmpty {
                    DesignModelPicker(provider: provider, models: connection.models, model: model, googleCatalog: connection.googleCatalog) { slug in
                        model = slug
                        UserDefaults.standard.set(slug, forKey: "designModel-" + provider)
                    }
                }
                Spacer()
                Button { settings.toggle() } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Provider settings")
                    .popover(isPresented: $settings) {
                        DesignProviderSettings(provider: provider) { refresh += 1 }.id(provider).padding().frame(width: 320)
                    }
                if loadedKey == key && model.isEmpty { Button("Retry") { refresh += 1 } }
            }
            HStack(alignment: .bottom, spacing: 24) {
                VStack(alignment: .leading) {
                    Text("Maximum speaking time").font(.headline)
                    HStack {
                        numberField("Minutes", $minutes); Text("min")
                        numberField("Seconds", $seconds); Text("sec")
                    }
                }
                VStack(alignment: .leading) {
                    Text("Speaking pace").font(.headline)
                    HStack { numberField("Speaking pace", $pace); Text("words/min") }
                }
            }
            Text(budget.map { $0 >= slideCount ? "Up to \($0) words across \(slideCount == 1 ? "this slide" : "the presentation")." : "Allow at least one word per slide." }
                 ?? "Use 0–59 seconds, up to 180 minutes total, and 30–400 words/min.")
                .font(.callout).foregroundStyle(.secondary)
            Picker("Format", selection: $style) {
                ForEach(NotesStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Text("Custom instructions").font(.headline)
            TextField("Audience, language, tone, or a point to emphasize…", text: $brief, axis: .vertical)
                .lineLimit(3...5).textFieldStyle(.roundedBorder)
            Button { addReferences() } label: { Label("Attach references…", systemImage: "paperclip") }
            if !attachments.isEmpty {
                DesignChatAttachmentStrip(previews: attachments.map(\.preview)) { id in attachments.removeAll { $0.id == id } }
            }
        }
    }

    private func numberField(_ label: String, _ binding: Binding<String>) -> some View {
        TextField(label, text: binding).textFieldStyle(.roundedBorder).frame(width: 52).accessibilityLabel(label)
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Slide", selection: $index) {
                ForEach(targets.indices, id: \.self) { i in
                    Text(targets[i].layers.first { $0.id == targets[i].root }?.name ?? "Slide \(i + 1)").tag(i)
                }
            }
            TextEditor(text: Binding(get: { drafts.indices.contains(index) ? drafts[index] : "" },
                                     set: { if drafts.indices.contains(index) { drafts[index] = $0 } })).font(.body).padding(6).frame(height: 180)
                .background(.background, in: RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel("Draft speaker notes")
            Text("\(words) of \(budget ?? 0) words · Estimated speaking time \(estimatedTime)")
                .font(.callout).foregroundStyle(words > (budget ?? 0) ? Color.red : .secondary)
            Button("Discard draft and edit settings") { drafts = []; targets = []; index = 0; error = "" }
        }
    }

    private func addReferences() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = DesignChatAttachment.allowedTypes
        guard panel.runModal() == .OK else { return }
        do {
            let updated = attachments + (try DesignChatAttachment.readFiles(panel.urls))
            try DesignChatAttachment.validate(updated)
            attachments = updated
        } catch { self.error = error.localizedDescription }
    }

    @MainActor private func start() {
        guard canGenerate, let connection, let duration, let speed = Int(pace) else { return }
        let snapshot = source(), chosen = model, format = style, instructions = brief, files = attachments
        let images = ModelProvider(rawValue: provider) == nil || UserDefaults.standard.object(forKey: "designImages-" + provider) as? Bool != false
        UserDefaults.standard.set(speed, forKey: "notesSpeakingPace")
        error = ""; status = "Preparing slides…"
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let slides = try request.targets(in: snapshot)
                let preparation = Task.detached(priority: .userInitiated) { try DesignChatAttachment.parts(files) }
                let references = try await withTaskCancellationHandler { try await preparation.value } onCancel: { preparation.cancel() }
                if !images, references.contains(where: { if case .picture = $0 { return true }; return false }) {
                    throw AssistantError("Enable image input in provider settings to use visual attachments.")
                }
                let result = try await NotesWriterRequest.drafts(for: slides, seconds: duration, pace: speed, style: format, brief: instructions,
                    includeImages: images, references: references, progress: { status = "Slide \($0) of \(slides.count)…" }) { context, prompt, parts in
                    try await connection.generate(model: chosen, context: context, history: [], prompt: prompt, references: parts, images: images,
                                                  instructions: NotesWriterRequest.instructions)
                }
                try Task.checkCancellation()
                targets = slides; index = 0; drafts = result
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
