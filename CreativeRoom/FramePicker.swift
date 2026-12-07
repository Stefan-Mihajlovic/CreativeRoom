import SwiftUI

/// A frame and its source page travel together so previews and selection use the same content.
struct FrameChoice: Identifiable {
    let page: Artboard
    let layer: Layer
    var id: UUID { layer.id }
    var detail: String { "\(page.name) · \(Int(layer.width)) × \(Int(layer.height))" }
    static func frames(in pages: [Artboard]) -> [Self] {
        pages.flatMap { page in page.screens.map { Self(page: page, layer: $0) } }
    }
}

struct FramePicker: View {
    let title: String
    let choices: [FrameChoice]
    @Binding var selection: UUID?
    var placeholder = "Choose frame…"
    var emptyOption: String? = nil
    @State private var presented = false
    var body: some View {
        Button { presented = true } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.dashed")
                Text(choices.first { $0.id == selection }?.layer.name ?? placeholder).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down").font(.caption2)
            }
        }.accessibilityLabel(title).help(title)
            .popover(isPresented: $presented, arrowEdge: .leading) {
                FramePickerPanel(title: title, choices: choices, selection: selection, emptyOption: emptyOption, clear: {
                    selection = nil; presented = false
                }) { choice in
                    selection = choice.id; presented = false
                }
            }
    }
}

struct FramePickerPanel: View {
    let title: String
    let choices: [FrameChoice]
    var selection: UUID? = nil
    var emptyOption: String? = nil
    var clear: (() -> Void)? = nil
    var upload: (() -> Void)? = nil
    let choose: (FrameChoice) -> Void
    @State private var query = ""
    @FocusState private var searching: Bool
    private var matches: [FrameChoice] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return choices.filter { search.isEmpty || $0.layer.name.localizedCaseInsensitiveContains(search) || $0.page.name.localizedCaseInsensitiveContains(search) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text(title).font(.headline); Spacer(); Text("\(matches.count)").font(.caption).foregroundStyle(.secondary) }
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search frames or pages", text: $query).textFieldStyle(.plain).focused($searching)
                    .onSubmit { if let first = matches.first { choose(first) } }
                if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).help("Clear search") }
            }.padding(9).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            ScrollView {
                if matches.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "No frames available" : "No matching frames", systemImage: "square.dashed", description: Text(query.isEmpty ? "Create a frame on the canvas to use it here." : "Try another frame or page name."))
                        .frame(maxWidth: .infinity).padding(.top, 40)
                } else {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        ForEach(matches) { choice in
                            Button { choose(choice) } label: {
                                FrameChoiceCard(choice: choice, selected: choice.id == selection)
                            }.buttonStyle(.plain)
                                .accessibilityLabel("\(choice.layer.name), \(choice.detail)")
                                .accessibilityAddTraits(choice.id == selection ? [.isSelected] : [])
                                .help("\(choice.layer.name)\n\(choice.detail)")
                        }
                    }.padding(3)
                }
            }.frame(height: 350)
            if emptyOption != nil || upload != nil {
                Divider()
                HStack {
                    if let emptyOption, let clear { Button(emptyOption, action: clear) }
                    Spacer()
                    if let upload { Button(action: upload) { Label("Upload screen…", systemImage: "photo.badge.plus") } }
                }
            }
        }.padding(16).frame(width: 430)
            .background(Color(nsColor: .windowBackgroundColor))
            .onAppear { searching = true }
    }
}

private struct FrameChoiceCard: View {
    let choice: FrameChoice
    let selected: Bool
    @State private var image: NSImage?
    @State private var failed = false
    @State private var hovered = false
    private let accent = Color(nsColor: NSColor(hex: "AC91FF"))
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor))
                Group {
                    if let image { Image(nsImage: image).resizable().scaledToFit().padding(8) }
                    else if failed { Image(systemName: "square.dashed").font(.title).foregroundStyle(.secondary) }
                    else { ProgressView().controlSize(.small) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, accent).padding(7) }
            }.frame(height: 112).clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? accent : hovered ? .secondary.opacity(0.6) : .secondary.opacity(0.15), lineWidth: selected ? 2 : 1))
            Text(choice.layer.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
            Text(choice.detail).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
        }.contentShape(Rectangle()).onHover { hovered = $0 }
            .task {
                await Task.yield()
                guard !Task.isCancelled else { return }
                do {
                    let area = try choice.page.exportArea(selection: [choice.id])
                    let scale = min(2, 360 / max(1, max(area.width, area.height)))
                    let data = try BoardRenderer.png(area, scale: scale)
                    image = NSImage(data: data); failed = image == nil
                } catch { failed = true }
            }
    }
}
