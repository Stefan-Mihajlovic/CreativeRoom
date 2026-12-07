import SwiftUI

struct QuickCommand: Identifiable {
    let id: String
    let title: String
    let icon: String
    var detail = ""
    let run: () -> Void
}

struct QuickCommandPicker: View {
    let results: (String) -> [QuickCommand]
    @State private var query = ""
    @State private var cursor = 0
    @Environment(\.dismiss) private var dismiss

    private func choose(_ item: QuickCommand) {
        dismiss()
        DispatchQueue.main.async { item.run() }
    }

    var body: some View {
        let matches = results(query)
        VStack(spacing:0) {
            HStack {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                CommandSearchField(query:$query, move:{ delta in
                    cursor = min(max(0,cursor + delta),max(0,matches.count - 1))
                }, submit:{ if matches.indices.contains(cursor) { choose(matches[cursor]) } }, cancel:{ dismiss() })
                .frame(height:22)

            }.padding(14)
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing:2) {
                        ForEach(Array(matches.enumerated()),id:\.element.id) { index, item in
                            Button { choose(item) } label: {
                                HStack {
                                    Image(systemName:item.icon).frame(width:20)
                                    Text(item.title).lineLimit(1)
                                    Spacer()
                                    Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }.padding(.horizontal,10).frame(height:30).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .background(index == cursor ? Color.accentColor.opacity(0.2) : .clear,in:RoundedRectangle(cornerRadius:5))
                                .id(item.id)
                        }
                        if matches.isEmpty { Text("No matches").foregroundStyle(.secondary).padding() }
                    }.padding(6)
                }.onChange(of:cursor) { if matches.indices.contains(cursor) { reader.scrollTo(matches[cursor].id) } }
            }
        }.frame(width:440,height:320)
            .onChange(of:query) { cursor = 0 }
            .onExitCommand { dismiss() }
    }
}

private struct CommandSearchField: NSViewRepresentable {
    @Binding var query: String
    let move: (Int) -> Void
    let submit: () -> Void
    let cancel: () -> Void
    final class Field: NSTextField, NSTextFieldDelegate {
        var actions: CommandSearchField?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { DispatchQueue.main.async { [weak self] in self?.selectText(nil) } }
        }
        func controlTextDidChange(_ notification: Notification) { actions?.query = stringValue }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.moveUp(_:)): actions?.move(-1)
            case #selector(NSResponder.moveDown(_:)): actions?.move(1)
            case #selector(NSResponder.insertNewline(_:)): actions?.submit()
            case #selector(NSResponder.cancelOperation(_:)): actions?.cancel()
            default: return false
            }
            return true
        }
    }
    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.delegate = field
        field.isBordered = false
        field.focusRingType = .none
        field.drawsBackground = false
        field.placeholderString = "Search commands and layers…"
        field.setAccessibilityLabel("Search commands and layers")
        return field
    }
    func updateNSView(_ field: Field, context: Context) { field.actions = self }
}
