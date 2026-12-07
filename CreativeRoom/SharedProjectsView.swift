import SwiftUI

struct WorkspaceTypeLabel: View {
    let kind: DesignWorkspace
    private var color: Color {
        switch kind { case .design: .purple; case .slides: .orange; case .vector: .teal }
    }
    var body: some View {
        Text(kind == .slides ? "Slide" : kind.rawValue)
            .font(.caption.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
    }
}

/// The same thumbnail/title/project layout as a local design, with a live availability badge.
struct SharedProjectCard: View {
    let bookmark: SharedRoomBookmark
    @ObservedObject var library: SharedRoomLibrary
    let folders: [URL]
    let open: () -> Void
    let move: (URL?) -> Void
    @State private var hovered = false
    @State private var preview: NSImage?
    private var status: SharedRoomLibrary.Availability { library.availability[bookmark.id] ?? .checking }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: open) {
                Rectangle().fill(.quaternary).aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay {
                        if let preview { Image(nsImage: preview).resizable().scaledToFit().padding(10) }
                        else { Image(systemName: bookmark.workspace.tabIcon).font(.largeTitle).foregroundStyle(.secondary) }
                    }
                    .overlay(alignment: .bottomLeading) {
                        HStack(spacing: 5) {
                            Circle().fill(status == .online ? Color.green : Color.white.opacity(0.6)).frame(width: 6, height: 6)
                            Text(status.rawValue).font(.caption.weight(.medium))
                        }.foregroundStyle(.white).padding(.horizontal, 8).padding(.vertical, 5)
                            .background(.black.opacity(0.72), in: Capsule()).padding(8)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 9))
            }.buttonStyle(.plain).accessibilityLabel("Open shared " + bookmark.title + ", " + status.rawValue)
                .overlay(alignment: .topTrailing) {
                    if hovered || bookmark.isFavorite {
                        Button { library.toggleFavorite(bookmark.id) } label: {
                            Image(systemName: bookmark.isFavorite ? "heart.fill" : "heart")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(bookmark.isFavorite ? Color(red: 1, green: 0.52, blue: 0.66) : .white)
                                .frame(width: 28, height: 28).background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 7))
                        }.buttonStyle(.plain).padding(7)
                            .help(bookmark.isFavorite ? "Remove from favorites" : "Add to favorites")
                            .accessibilityLabel((bookmark.isFavorite ? "Remove from favorites: " : "Add to favorites: ") + bookmark.title)
                    }
                }
            HStack {
                Button(bookmark.title, action: open).font(.headline).lineLimit(1).buttonStyle(.plain)
                Spacer(minLength: 2)
                Menu { actions } label: { Image(systemName: "ellipsis").frame(width: 24, height: 20).contentShape(Rectangle()) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More actions for " + bookmark.title)
            }
            HStack(spacing: 4) {
                WorkspaceTypeLabel(kind: bookmark.workspace)
                Image(systemName: "person.2").font(.caption2)
                Text(bookmark.projectPath.map { URL(fileURLWithPath: $0).lastPathComponent + " · " } ?? "") + Text(bookmark.host.name)
            }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }.contentShape(Rectangle()).onHover { hovered = $0 }
            .contextMenu { actions }
            .task(id: bookmark.lastJoined) { preview = bookmark.preview.flatMap(NSImage.init(data:)) }
    }
    @ViewBuilder private var actions: some View {
        Button("Join session", action: open)
        Button("Refresh availability") { library.check(bookmark) }
        Menu("Move to project") {
            ForEach(folders, id: \.self) { folder in
                Button(folder.lastPathComponent) { move(folder) }
                    .disabled(bookmark.projectPath == folder.standardizedFileURL.path)
            }
            if bookmark.projectPath != nil { Divider(); Button("Remove from project") { move(nil) } }
        }
        Button(bookmark.isFavorite ? "Remove from favorites" : "Add to favorites") { library.toggleFavorite(bookmark.id) }
        Divider()
        Text("Hosted by " + bookmark.host.name)
        Text(bookmark.access == .comment ? "Can comment" : "Can edit")
        Divider()
        Button("Remove saved connection", role: .destructive) { library.forget(bookmark.id) }
    }
}
