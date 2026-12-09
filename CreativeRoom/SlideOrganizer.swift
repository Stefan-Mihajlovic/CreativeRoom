import SwiftUI

extension Design {
    @discardableResult mutating func insertSlideNumbers(on slides: Set<UUID>) -> [UUID] {
        var ids: [UUID] = []
        for p in boards.indices {
            let graph = boards[p].scene
            let numbered = Set(boards[p].layers.filter { $0.isSlideNumber == true }.flatMap { graph.ancestors(of: $0.id) })
            for slide in boards[p].slides where slides.contains(slide.id) && !numbered.contains(slide.id) && !slide.locked {
                let label = Layer(kind: .text, name: "Slide number", x: max(0, slide.width - 124), y: max(0, slide.height - 42),
                                  width: 104, height: 28, fill: "737373", text: "01 / 01", fontSize: 18,
                                  parentID: slide.id, isSlideNumber: true, absolutePosition: true)
                boards[p].layers.append(label)
                ids.append(label.id)
            }
        }
        refreshSlideNumbers()
        return ids
    }

    mutating func refreshSlideNumbers() {
        guard workspace == .slides, boards.contains(where: { $0.layers.contains { $0.isSlideNumber == true } }) else { return }
        let visible = boards.flatMap { $0.slides.filter(\.visible) }
        let digits = max(2, String(visible.count).count)
        var offset = 0
        for p in boards.indices {
            let page = boards[p]
            var labels: [UUID: String] = [:]
            for slide in page.slides where slide.visible {
                offset += 1
                labels[slide.id] = String(format: "%0*d / %0*d", digits, offset, digits, visible.count)
            }
            let numbered = page.layers.indices.filter { page.layers[$0].isSlideNumber == true }
            guard !numbered.isEmpty else { continue }
            // Numbering depends on ancestry alone. Rebuilding the drawing scene here makes
            // every local movement and remote echo lay out all of the slide artwork again.
            let parents = Dictionary(uniqueKeysWithValues: page.layers.compactMap { layer in
                layer.parentID.map { (layer.id, $0) }
            })
            for i in numbered {
                var ancestor = page.layers[i].parentID
                var seen = Set<UUID>()
                while let id = ancestor, labels[id] == nil, seen.insert(id).inserted { ancestor = parents[id] }
                guard let label = ancestor.flatMap({ labels[$0] }), page.layers[i].text != label else { continue }
                boards[p].layers[i].text = label
                boards[p].layers[i].textRuns = nil
                boards[p].layers[i].sizeToText()
            }
        }
    }

    func exportingSlides(_ selected: Set<UUID>) -> Design {
        var result = self
        for p in result.boards.indices {
            let remove = Set(boards[p].slides.map(\.id)).subtracting(selected)
            let ids = Set(boards[p].scene.subtree(remove).map(\.id))
            result.boards[p].layers.removeAll { ids.contains($0.id) }
        }
        result.refreshSlideNumbers()
        return result
    }

    mutating func moveSlides(_ selected: Set<UUID>, before target: UUID?, on pageID: UUID) {
        guard let dest = boards.firstIndex(where: { $0.id == pageID }), !selected.isEmpty,
              target.map({ id in boards[dest].slides.contains { $0.id == id } && !selected.contains(id) }) ?? true else { return }
        var originals = boards
        var moved: [Layer] = []
        for p in originals.indices {
            let ids = Set(originals[p].slides.map(\.id)).intersection(selected)
            guard !ids.isEmpty else { continue }
            let graph = originals[p].scene
            let branch = Set(graph.subtree(ids).map(\.id))
            guard p == dest || Set(boards[dest].layers.map(\.id)).isDisjoint(with: branch) else { return }
            if p != dest {
                let anchored = (originals[p].comments ?? []).filter { $0.anchor.map(branch.contains) == true }
                if !anchored.isEmpty {
                    originals[p].comments?.removeAll { $0.anchor.map(branch.contains) == true }
                    originals[dest].comments = (originals[dest].comments ?? []) + anchored
                }
                if originals[p].startingFrame.map(branch.contains) == true { originals[p].startingFrame = nil }
            }
            moved += originals[p].layers.filter { branch.contains($0.id) }
            originals[p].layers.removeAll { branch.contains($0.id) }
        }
        guard !moved.isEmpty, Set(moved.map(\.id)).count == moved.count else { return }
        let insert = target.flatMap { id in originals[dest].layers.firstIndex { $0.id == id } } ?? originals[dest].layers.endIndex
        originals[dest].layers.insert(contentsOf: moved, at: insert)
        // Keep each page's existing canvas slots. Extra incoming slides extend the stack.
        for p in originals.indices {
            let slots = boards[p].slides.map(\.rect.origin)
            let slides = originals[p].slides
            var bottom = boards[p].slides.map { $0.rect.maxY }.max() ?? -96
            for (n, slide) in slides.enumerated() {
                guard let i = originals[p].layers.firstIndex(where: { $0.id == slide.id }) else { continue }
                let origin = n < slots.count ? slots[n] : CGPoint(x: slots.last?.x ?? 0, y: bottom + 96)
                originals[p].layers[i].x = origin.x; originals[p].layers[i].y = origin.y
                bottom = max(bottom, origin.y + slide.height)
            }
        }
        boards = originals
        refreshSlideNumbers()
    }
}

struct SlideOverview: View {
    @Binding var design: Design
    let export: (Set<UUID>, SlideFormat) -> Void
    let reveal: (UUID, UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var marked: Set<UUID> = []
    @State private var anchor: UUID?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Slide overview").font(.title2.bold()); Spacer()
                Menu("Export selected") {
                    ForEach(SlideFormat.allCases, id: \.self) { f in Button(f.title) { dismiss(); export(marked, f) } }
                }.disabled(!design.boards.contains { page in page.slides.contains { $0.visible && marked.contains($0.id) } })
                Button("Done") { dismiss() }
            }
            ScrollView {
                ForEach(design.boards) { page in
                    VStack(alignment: .leading) {
                        Text(page.name).font(.headline)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150))], spacing: 12) {
                            ForEach(page.slides) { slide in
                                VStack(alignment: .leading) {
                                    if let art = page.previewPage(slide.id) {
                                        PrototypeSurface(art: art, playMovies: false, activate: { _ in })
                                            .aspectRatio(art.width / art.height, contentMode: .fit).frame(height: 92)
                                            .allowsHitTesting(false)
                                    }
                                    HStack { if !slide.visible { Image(systemName: "eye.slash") }; Text(slide.name).lineLimit(1) }
                                }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(marked.contains(slide.id) ? Color.accentColor : .clear, lineWidth: 2) }
                                    .contentShape(Rectangle())
                                    .onTapGesture(count: 2) { dismiss(); reveal(page.id,slide.id) }
                                    .onTapGesture { select(slide.id) }
                                    .draggable(slide.id.uuidString)
                                    .dropDestination(for: String.self) { strings, _ in drop(strings, before: slide.id, page: page.id) }
                            }
                        }
                        Text("Drop at end of page").font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(6).contentShape(Rectangle())
                            .dropDestination(for: String.self) { strings, _ in drop(strings, before: nil, page: page.id) }
                    }.padding(.bottom, 10)
                }
            }
            Text("⌘-click to select several slides. Shift-click for a range. Drag to reorder.").font(.caption)
        }.padding(20).frame(width: 760, height: 520)
    }
    private func select(_ id: UUID) {
        let ids = design.boards.flatMap { $0.slides.map(\.id) }
        if NSEvent.modifierFlags.contains(.shift), let anchor, let a = ids.firstIndex(of: anchor), let b = ids.firstIndex(of: id) {
            marked = Set(ids[min(a,b)...max(a,b)])
        } else if NSEvent.modifierFlags.contains(.command) {
            if !marked.insert(id).inserted { marked.remove(id) }
            anchor = id
        } else { marked = [id]; anchor = id }
    }
    private func drop(_ strings: [String], before target: UUID?, page: UUID) -> Bool {
        guard let first = strings.first, let id = UUID(uuidString: first), design.boards.contains(where: { $0.slides.contains { $0.id == id } }) else { return false }
        let group: Set<UUID> = marked.contains(id) ? marked : [id]
        var next = design
        next.moveSlides(group, before: target, on: page)
        guard next != design else { return false }
        design = next; marked = group; return true
    }
}
