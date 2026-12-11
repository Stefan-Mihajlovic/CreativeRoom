import AVFoundation
import SwiftUI

struct CommentMessage: Codable, Equatable, Identifiable {
    var id = UUID()
    static var localAuthorName: String {
        StudioProfile.shared.identity.name
    }

    var author = Self.localAuthorName
    var date = Date()
    var body: String
    var voiceNote: VoiceNote?
}

enum CommentColor: String, Codable, CaseIterable {
    case violet = "A28AFF", pink = "FF6579", mint = "66DDCC", yellow = "FFBD48", coral = "FF9178"

    static func at(_ index: Int) -> Self { allCases[index % allCases.count] }
    func available(in usage: [Self: Int]) -> Self {
        let leastUsed = Self.allCases.min { usage[$0, default: 0] < usage[$1, default: 0] } ?? self
        return usage[self, default: 0] <= usage[leastUsed, default: 0] ? self : leastUsed
    }

    var ink: NSColor { NSColor(hex: rawValue) }
}

struct CommentMarker: Identifiable {
    let thread: CanvasThread
    let color: CommentColor
    let number: Int?
    var id: UUID { thread.id }

    static func list(_ threads: [CanvasThread], resolved: Bool = false) -> [Self] {
        var markers: [Self] = []
        var usage: [CommentColor: Int] = [:]
        for thread in threads where thread.resolved == resolved {
            if let color = thread.color { usage[color, default: 0] += 1 }
        }
        for (index, thread) in threads.enumerated() where thread.resolved == resolved {
            let color = thread.color ?? CommentColor.at(index).available(in: usage)
            if thread.color == nil { usage[color, default: 0] += 1 }
            markers.append(Self(thread: thread, color: color,
                                number: resolved ? nil : markers.count + 1))
        }
        return markers
    }
}

struct CanvasThread: Codable, Equatable, Identifiable {
    var id = UUID()
    var anchor: UUID?
    var point: CGPoint
    var size: CGSize?
    var resolved = false
    var color: CommentColor?
    var messages: [CommentMessage] = []

    init(at world: CGPoint, size: CGSize? = nil, scene: PageScene) {
        self.size = size
        let root = scene.ordered.last { $0.depth == 0 && $0.visible && $0.rect.contains(world) }
        if let root, root.layer.kind == .frame {
            anchor = root.id; point = CGPoint(x:world.x-root.rect.minX,y:world.y-root.rect.minY)
        } else { point = world }
    }
    func location(in scene: PageScene) -> CGPoint {
        guard let anchor, let rect = scene.byID[anchor]?.rect else { return point }
        return CGPoint(x:point.x+rect.minX,y:point.y+rect.minY)
    }
    mutating func post(_ body: String, voiceNote: VoiceNote? = nil) -> Bool {
        let text = body.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !resolved, !text.isEmpty || voiceNote != nil, voiceNote?.isValid != false else { return false }
        messages.append(CommentMessage(body: text, voiceNote: voiceNote)); return true
    }
}

extension Artboard {
    /// Returns true when the first message places a new pin.
    mutating func saveComment(_ thread: CanvasThread) -> Bool {
        var rows = comments ?? []
        // Older documents have no stored colors. Keep their visible colors on the first edit.
        if rows.contains(where: { $0.color == nil }) {
            let markers = CommentMarker.list(rows) + CommentMarker.list(rows, resolved: true)
            let colors = Dictionary(uniqueKeysWithValues: markers.map { ($0.id, $0.color) })
            for i in rows.indices where rows[i].color == nil { rows[i].color = colors[rows[i].id] }
        }
        let index = rows.firstIndex { $0.id == thread.id }
        var updated = thread
        let preferred = index.flatMap { rows[$0].color } ?? .at(index ?? rows.count)
        updated.color = preferred
        if index == nil || (index.map { rows[$0].resolved } == true && !thread.resolved) {
            let usage = Dictionary(grouping: CommentMarker.list(rows), by: \.color).mapValues(\.count)
            updated.color = preferred.available(in: usage)
        }
        if let index { rows[index] = updated } else { rows.append(updated) }
        comments = rows
        return index == nil
    }

    var validComments: Bool {
        guard let comments else { return true }
        return Set(comments.map(\.id)).count == comments.count && comments.allSatisfy { thread in
            !thread.messages.isEmpty && Set(thread.messages.map(\.id)).count == thread.messages.count &&
            thread.messages.allSatisfy { $0.voiceNote?.isValid != false } &&
            thread.point.x.isFinite && thread.point.y.isFinite &&
            (thread.size.map { $0.width >= 0 && $0.height >= 0 } ?? true)
        }
    }
}

struct CommentRequest: Equatable { let thread:UUID; var event = UUID() }

final class OpenComment: ObservableObject {
    @Published private(set) var thread: CanvasThread

    init(_ thread: CanvasThread) { self.thread = thread }

    func refresh(_ updated: CanvasThread) {
        if updated.id == thread.id && updated != thread { thread = updated }
    }
}

struct ThreadPanel: View {
    @ObservedObject var comment: OpenComment
    private var thread: CanvasThread { comment.thread }
    let reply: (String, VoiceNote?) -> Bool
    @StateObject private var audio = CommentAudio()
    let setResolved: (Bool) -> Void
    let close: ()->Void
    @State private var draft = ""
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label(thread.messages.isEmpty ? "New comment" : "Comment",systemImage:"bubble.left").font(.headline)
                Spacer()
                if !thread.messages.isEmpty {
                    Button(thread.resolved ? "Reopen" : "Resolve") { setResolved(!thread.resolved); close() }
                }
                Button(action:close) { Image(systemName:"xmark").frame(width:20,height:22) }.buttonStyle(.plain).accessibilityLabel("Close comment")
            }
            if !thread.messages.isEmpty {
                Divider()
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment:.leading,spacing:12) {
                            ForEach(thread.messages) { message in
                                VStack(alignment:.leading,spacing:4) {
                                    HStack { Text(message.author).bold(); Spacer(); Text(message.date,style:.relative).foregroundStyle(.secondary) }.font(.caption)
                                    if !message.body.isEmpty {
                                        Text(message.body).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                                    }
                                    if let note = message.voiceNote {
                                        VoiceNoteRow(note: note, id: message.id, audio: audio)
                                    }
                                }.id(message.id)
                            }
                        }
                    }.frame(maxHeight:min(240,CGFloat(thread.messages.count)*105+40))
                     .onChange(of:thread.messages.count) { if let id = thread.messages.last?.id { reader.scrollTo(id,anchor:.bottom) } }
                }
            }
            if !thread.resolved {
                TextField(thread.messages.isEmpty ? "Leave a comment…" : "Reply…",text:$draft,axis:.vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(2...6).focused($focused)
                if let note = audio.draft {
                    VoiceNoteRow(note: note, id: audio.draftID, audio: audio)
                }
                HStack(spacing: 6) {
                    if let input = audio.recorder {
                        Button { audio.finish() } label: {
                            Label("Stop", systemImage: "stop.circle.fill").foregroundStyle(.red)
                        }.help("Stop and review recording")
                        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                            Text(VoiceNote.time(input.currentTime) + " / " + VoiceNote.time(VoiceNote.limit))
                                .font(.caption.monospacedDigit())
                        }
                    } else if audio.requesting {
                        ProgressView().controlSize(.small)
                        Text("Microphone…").font(.caption)
                    } else if audio.draft == nil {
                        Button { audio.record() } label: {
                            Label("Voice note", systemImage: "mic")
                        }.help("Record a voice note (up to 3 minutes)")
                    }
                    Spacer(minLength: 0)
                    Button(thread.messages.isEmpty ? "Post comment" : "Reply") {
                        if reply(draft, audio.draft) {
                            audio.discard()
                            draft = ""
                            focused = true
                        }
                    }.keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent)
                        .disabled(audio.busy || (audio.draft == nil && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }
            }
            if let error = audio.error {
                Text(error).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(14).frame(width: 330).onAppear { focused = true }.onExitCommand(perform: close)
            .onChange(of: thread.resolved) { if thread.resolved { audio.discard() } }
            .onDisappear { audio.discard(); audio.stopPlayback() }
    }
}

struct CommentList: View {
    let threads: [CanvasThread]
    let open: (UUID)->Void
    @State private var resolved = false
    var body: some View {
        LazyVStack(alignment:.leading,spacing:12) {
            Text("Comments").font(.headline)
            Picker("Threads",selection:$resolved) { Text("Open").tag(false); Text("Resolved").tag(true) }.pickerStyle(.segmented).labelsHidden()
            let visible = CommentMarker.list(threads, resolved: resolved)
            if visible.isEmpty { Text(resolved ? "No resolved comments." : "Click the canvas to leave a comment, or drag to mark an area.").font(.callout).foregroundStyle(.secondary) }
            ForEach(visible) { marker in
                let thread = marker.thread
                Button { open(thread.id) } label: {
                    VStack(alignment:.leading,spacing:4) {
                        HStack(spacing: 6) {
                            Circle().fill(Color(nsColor: marker.color.ink))
                                .frame(width: 19, height: 19)
                                .overlay { if let number = marker.number { Text(String(number)).font(.caption2.bold()).foregroundStyle(.black).minimumScaleFactor(0.6) } }
                            Text(thread.messages.first?.author ?? "Comment").font(.caption.bold())
                        }
                        if let text = thread.messages.first?.body, !text.isEmpty { Text(text).lineLimit(3) }
                        if let note = thread.messages.first?.voiceNote {
                            Label("Voice note · " + VoiceNote.time(note.duration), systemImage: "waveform").font(.callout)
                        } else if thread.messages.contains(where: { $0.voiceNote != nil }) {
                            Label("Voice reply", systemImage: "waveform").font(.caption)
                        }
                        if thread.messages.count > 1 { Text("\(thread.messages.count-1) replies").font(.caption).foregroundStyle(.secondary) }
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(7).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Divider()
            }
        }
    }
}
