import SwiftUI

struct NotesWriterRequest: Identifiable {
    let id = UUID()
    var slide: UUID?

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

    /// At 120 words per minute, distribute whole words without exceeding the deck budget.
    static func wordLimits(minutes: Int, slides: Int) throws -> [Int] {
        guard (1...180).contains(minutes), slides > 0, minutes * 120 >= slides else {
            throw AssistantError("Choose a longer duration for this number of slides.")
        }
        let total = minutes * 120
        return (0..<slides).map { total / slides + ($0 < total % slides ? 1 : 0) }
    }

    @MainActor static func drafts(for targets: [AssistantTarget], minutes duration: Int, progress: (Int) -> Void,
                                  generate: (String, String, [DesignChatAttachment.Part]) async throws -> AssistantEdits) async throws -> [String] {
        let limits = try wordLimits(minutes: duration, slides: targets.count)
        let outline = targets.compactMap { target in target.layers.first { $0.id == target.root }?.name }.joined(separator: " · ")
        var drafts: [String] = []
        for (index, target) in targets.enumerated() {
            try Task.checkCancellation()
            progress(index + 1)
            let context = try target.context()
            let visuals = try target.slidePreview()
            let prompt = "Write only the actual speaker script for slide \(index + 1) of \(targets.count) in summary, with operations empty. Use the language of the slide, its text, layout and image. Sound natural. Stay within \(limits[index]) words. The total speaking time is \(duration) minutes. Slide titles in order: " + String(outline.prefix(3000))
            var instruction = prompt
            for attempt in 0...1 {
                let response = try await generate(context, instruction, visuals)
                let script = response.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                if response.operations.isEmpty, !script.isEmpty, script.split(whereSeparator: \.isWhitespace).count <= limits[index] {
                    drafts.append(script)
                    break
                }
                guard attempt == 0 else { throw AssistantError("The model could not produce notes within the time limit for slide \(index + 1). Try a longer duration.") }
                instruction = prompt + " Return a shorter, complete spoken script and no edit operations."
            }
        }
        return drafts
    }
}

struct NotesWriter: View {
    let request: NotesWriterRequest
    let source: () -> Design
    let save: ([String], [AssistantTarget]) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("creativeRoomDesignProvider") private var provider = "codex"
    @AppStorage("creativeRoomSeparateCodexAccount") private var privateCodex = false
    @State private var minutes: Int
    @State private var status = ""
    @State private var error = ""
    @State private var task: Task<Void, Never>?

    init(request: NotesWriterRequest, source: @escaping () -> Design, save: @escaping ([String], [AssistantTarget]) throws -> Void) {
        self.request = request
        self.source = source
        self.save = save
        _minutes = State(initialValue: request.slide == nil ? 10 : 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Notes Writer", systemImage: "sparkles").font(.title2.bold())
            Text(request.slide == nil ? "Write speaker notes for every slide using its text and appearance." : "Write speaker notes using this slide’s text and appearance.")
            HStack {
                Text("Maximum speaking time")
                TextField("Minutes", value: $minutes, format: .number).frame(width: 50)
                Stepper("minutes", value: $minutes, in: 1...180)
            }.disabled(task != nil)
            Text("Estimated at 120 words per minute. Generated notes replace existing notes and can be undone.").font(.caption).foregroundStyle(.secondary)
            if !error.isEmpty { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if task != nil { ProgressView().controlSize(.small); Text(status).font(.callout) }
                Spacer()
                Button("Cancel") { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Write notes") { start() }.keyboardShortcut(.defaultAction).disabled(task != nil || !(1...180).contains(minutes))
            }
        }
        .padding(22).frame(width: 440)
        .onDisappear { task?.cancel() }
    }

    @MainActor private func start() {
        guard task == nil else { return }
        let snapshot = source(), duration = minutes, chosenProvider = provider
        error = ""
        status = "Connecting…"
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let targets = try request.targets(in: snapshot)
                if ModelProvider(rawValue: chosenProvider) != nil, UserDefaults.standard.object(forKey: "designImages-" + chosenProvider) as? Bool == false {
                    throw AssistantError("Enable image input for your provider in Design chat to use Notes Writer.")
                }
                let connection = try await DesignAIConnection.connect(provider: chosenProvider, privateCodex: privateCodex)
                guard let model = connection.preferredModel else { throw AssistantError("Connect a model in Design chat first.") }
                let drafts = try await NotesWriterRequest.drafts(for: targets, minutes: duration, progress: { number in
                    status = "Slide \(number) of \(targets.count)…"
                }) { context, instruction, visuals in
                    try await connection.generate(model: model, context: context, history: [], prompt: instruction, references: visuals, images: true)
                }
                try Task.checkCancellation()
                try save(drafts, targets)
                dismiss()
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
