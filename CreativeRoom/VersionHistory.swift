import SwiftUI

struct DesignCheckpoint: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var name: String
    var design: Design
}

struct VersionArchive {
    var directory: URL
    init(document: UUID, root: URL? = nil) {
        directory = (root ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("CreativeRoom/Versions"))
            .appendingPathComponent(document.uuidString)
    }
    func list() throws -> [DesignCheckpoint] {
        guard FileManager.default.fileExists(atPath:directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)
            .filter { $0.pathExtension == "json" }
            .map { try JSONDecoder().decode(DesignCheckpoint.self,from:Data(contentsOf:$0)) }
            .sorted { $0.date > $1.date }
    }
    @discardableResult func save(_ design: Design, name: String) throws -> DesignCheckpoint {
        let checkpoint = DesignCheckpoint(name:name,design:design)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        try JSONEncoder().encode(checkpoint).write(to:directory.appendingPathComponent(checkpoint.id.uuidString+".json"),options:.atomic)
        return checkpoint
    }
    static func difference(_ a: Design, _ b: Design) -> String {
        let before = Dictionary(uniqueKeysWithValues:a.boards.flatMap { page in page.layers.map { (page.id.uuidString + $0.id.uuidString,$0) } })
        let after = Dictionary(uniqueKeysWithValues:b.boards.flatMap { page in page.layers.map { (page.id.uuidString + $0.id.uuidString,$0) } })
        let added = Set(after.keys).subtracting(before.keys).count, removed = Set(before.keys).subtracting(after.keys).count
        let changed = before.keys.filter { after[$0] != nil && after[$0] != before[$0] }.count
        return "\(added) added · \(removed) removed · \(changed) changed layers"
    }
}

extension Design {
    mutating func restoreLayer(_ id: UUID, from saved: Artboard) throws {
        let scene = saved.scene
        guard let root = scene.byID[id] else { throw AssistantError("The saved layer could not be found.") }
        var next = self
        if !next.boards.contains(where: { $0.id == saved.id }) {
            var page = saved
            page.layers = []; page.comments = nil; page.startingFrame = nil
            next.boards.append(page)
        }
        guard let index = next.boards.firstIndex(where: { $0.id == saved.id }) else { return }
        var page = next.boards[index]
        let branch = Set(scene.subtree([id]).map(\.id))
        var restored = saved.layers.filter { branch.contains($0.id) }
        if let parent = root.layer.parentID, !page.layers.contains(where: { $0.id == parent }),
           let r = restored.firstIndex(where: { $0.id == id }) {
            restored[r].parentID = nil
            restored[r].x = root.rect.midX - root.layer.width / 2
            restored[r].y = root.rect.midY - root.layer.height / 2
            restored[r].setOrientation(root.toPage, flipX: root.layer.flippedX == true)
        }
        let existing = Dictionary(uniqueKeysWithValues: restored.map { ($0.id, $0) })
        let present = Set(page.layers.map(\.id))
        page.layers = page.layers.map { existing[$0.id] ?? $0 }
        // Insert missing siblings beside their surviving saved neighbours.
        for layer in restored where !present.contains(layer.id) {
            let siblings = saved.layers.drop(while: { $0.id != layer.id }).dropFirst()
            let nextSibling = siblings.first { $0.parentID == layer.parentID && present.contains($0.id) }
            let position = nextSibling.flatMap { sibling in page.layers.firstIndex { $0.id == sibling.id } } ?? page.layers.count
            page.layers.insert(layer, at: position)
        }
        guard Artboard.validLayers(page.layers) else { throw AssistantError("Restoring here would create an invalid layer hierarchy.") }
        page.reflow()
        next.boards[index] = page
        next.refreshSlideNumbers()
        guard next.hasReadableStructure else { throw AssistantError("This layer cannot be restored into the current document.") }
        self = next
    }
}

struct VersionHistoryPanel: View {
    @Binding var design: Design
    let identity: UUID
    @State private var checkpoints: [DesignCheckpoint] = []
    @State private var name = ""
    @State private var error: String?
    @State private var selected: UUID?
    @Environment(\.dismiss) private var dismiss
    private var archive: VersionArchive { VersionArchive(document:identity) }
    private func perform(_ action: () throws -> Void) {
        do { try action(); checkpoints = try archive.list(); error = nil }
        catch { self.error = error.localizedDescription }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack { Label("Version history",systemImage:"clock.arrow.circlepath").font(.title2.bold()); Spacer(); Button("Done") { dismiss() } }
            HStack {
                TextField("Name this version…",text:$name)
                Button("Save version") { perform { try archive.save(design,name:name.trimmingCharacters(in:.whitespaces).isEmpty ? "Named version" : name); name = "" } }
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack(alignment:.top,spacing:16) {
                List(checkpoints,selection:$selected) { checkpoint in
                    VStack(alignment:.leading,spacing:4) {
                        Text(checkpoint.name).fontWeight(.medium)
                        Text(checkpoint.date,format:.dateTime.day().month().hour().minute()).font(.caption).foregroundStyle(.secondary)
                    }.tag(checkpoint.id)
                }.frame(width:220)
                if let checkpoint = checkpoints.first(where: { $0.id == selected }) {
                    VStack(alignment:.leading,spacing:12) {
                        Text(VersionArchive.difference(checkpoint.design,design)).font(.callout)
                        Text("Compared with the current document").foregroundStyle(.secondary)
                        ScrollView {
                            ForEach(checkpoint.design.boards) { page in
                                Text(page.name).font(.headline)
                                Menu("Restore layer…") {
                                    ForEach(page.scene.ordered) { item in
                                        Button(String(repeating: "  ", count: item.depth) + item.layer.name) {
                                            perform {
                                                var updated = design
                                                try updated.restoreLayer(item.id, from: page)
                                                try archive.save(design, name: "Before restoring " + item.layer.name)
                                                design = updated
                                            }
                                        }
                                    }
                                }.disabled(page.layers.isEmpty)
                                HStack(alignment:.top) {
                                    VersionPagePreview(page:page,label:"Saved")
                                    if let current = design.boards.first(where:{ $0.id == page.id }) { VersionPagePreview(page:current,label:"Current") }
                                }
                            }
                        }
                        Button("Restore this version") { perform {
                            try archive.save(design,name:"Before restore")
                            design = checkpoint.design
                        } }.buttonStyle(.borderedProminent)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                } else { ContentUnavailableView("Choose a version",systemImage:"clock",description:Text("Named and automatic snapshots are kept locally on this Mac.")) }
            }
        }.padding(22).frame(width:860,height:560).onAppear { perform {} }
    }
}

private struct VersionPagePreview: View {
    let page: Artboard
    let label: String
    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            if let art = try? page.exportArea(selection:[]) {
                PrototypeSurface(art:art,playMovies:false,activate:{ _ in })
                    .aspectRatio(art.width/art.height,contentMode:.fit).frame(maxHeight:200).allowsHitTesting(false)
            } else { Text("Empty page").foregroundStyle(.secondary) }
        }.frame(maxWidth:.infinity)
    }
}
