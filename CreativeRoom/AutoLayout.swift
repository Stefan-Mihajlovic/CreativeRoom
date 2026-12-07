import Foundation

private extension LayoutAlign {
    func inset(_ space: Double) -> Double {
        switch self { case .start: 0; case .center: space/2; case .end: space }
    }
}

private extension Layer {
    func bounded(_ size: Double, horizontal: Bool) -> Double {
        let lower = max(1,(horizontal ? minWidth : minHeight) ?? 1)
        return max(lower,min((horizontal ? maxWidth : maxHeight) ?? .greatestFiniteMagnitude,size))
    }
}

extension Artboard {
    mutating func reflow() {
        let tree = scene
        let indices = Dictionary(uniqueKeysWithValues:layers.indices.map { (layers[$0].id,$0) })
        let frames = tree.ordered.compactMap { $0.layer.stack != nil ? indices[$0.id] : nil }
        if frames.isEmpty && layout == nil { fitGroups(); return }
        for i in layers.indices {
            layers[i].width = layers[i].bounded(layers[i].width,horizontal:true)
            layers[i].height = layers[i].bounded(layers[i].height,horizontal:false)
        }
        let siblings = Dictionary(grouping:layers.indices,by:{ layers[$0].parentID })
        // Measure contents from the leaves, then distribute the size allocated by parents.
        // A wrapped child can change its intrinsic height after its parent assigns a width.
        for _ in 0..<max(2,min(130,tree.ordered.map(\.depth).max() ?? 0)+2) {
            let before = layers.map(\.rect)
            fitGroups()
            for i in frames.reversed() { arrange(frame:i, children:siblings[layers[i].id] ?? []) }
            if let layout { apply(layout,to:siblings[nil] ?? [],size:CGSize(width:width,height:height),hugX:false,hugY:false) }
            for i in frames { arrange(frame:i,children:siblings[layers[i].id] ?? []) }
            if zip(before,layers).allSatisfy({ $0 == $1.rect }) { break }
        }
    }

    private mutating func arrange(frame i: Int,children: [Int]) {
        guard let flow = layers[i].stack else { return }
        let hugX = layers[i].widthMode == .hug, hugY = layers[i].heightMode == .hug
        let size = apply(flow,to:children,size:layers[i].rect.size,hugX:hugX,hugY:hugY)
        if hugX { layers[i].width = layers[i].bounded(size.width,horizontal:true) }
        if hugY { layers[i].height = layers[i].bounded(size.height,horizontal:false) }
    }

    @discardableResult
    private mutating func apply(_ flow: StackLayout,to children: [Int],size: CGSize,hugX: Bool,hugY: Bool) -> CGSize {
        let ids = children.filter { layers[$0].visible && layers[$0].absolutePosition != true }
        let left = flow.left ?? flow.padding, right = flow.right ?? flow.padding
        let top = flow.top ?? flow.padding, bottom = flow.bottom ?? flow.padding
        let inner = CGSize(width:max(0,size.width-left-right),height:max(0,size.height-top-bottom))
        let content: CGSize
        if flow.axis == .grid {
            content = grid(flow,ids:ids,inner:inner,origin:CGPoint(x:left,y:top),hugX:hugX,hugY:hugY)
        } else {
            let h = flow.axis == .horizontal
            let main = h ? inner.width : inner.height, cross = h ? inner.height : inner.width
            let hugMain = h ? hugX : hugY, hugCross = h ? hugY : hugX
            let primary = (h ? flow.horizontalAlign : flow.verticalAlign) ?? .start
            let secondary = (h ? flow.verticalAlign : flow.horizontalAlign) ?? .start
            let gap = flow.gap, crossGap = flow.crossGap ?? gap
            var lines: [[Int]] = [], current: [Int] = [], used = 0.0
            func length(_ l: Layer) -> Double { h ? l.width : l.height }
            func breadth(_ l: Layer) -> Double { h ? l.height : l.width }
            func fills(_ l: Layer) -> Bool { (h ? l.widthMode : l.heightMode) == .fill && !hugMain }
            for i in ids {
                let item = fills(layers[i]) ? 1 : length(layers[i])
                if flow.wrap == true && !hugMain && !current.isEmpty && used+gap+item > main {
                    lines.append(current); current = []; used = 0
                }
                used += (current.isEmpty ? 0 : gap) + item
                current.append(i)
            }
            if !current.isEmpty { lines.append(current) }
            let extents = lines.map { line in line.map { i in
                let fillCross = (h ? layers[i].heightMode : layers[i].widthMode) == .fill
                return fillCross && !hugCross && lines.count == 1 ? cross : breadth(layers[i])
            }.max() ?? 0 }
            let totalCross = extents.reduce(0,+)+Double(max(0,lines.count-1))*crossGap
            var v = hugCross || lines.count <= 1 ? 0 : secondary.inset(max(0,cross-totalCross))
            var maxMain = 0.0
            for (lineIndex,line) in lines.enumerated() {
                let availableCross = lines.count == 1 && !hugCross ? cross : extents[lineIndex]
                let countFill = line.filter { fills(layers[$0]) }.count
                let fixed = line.filter { !fills(layers[$0]) }.reduce(0.0) { $0 + length(layers[$1]) }
                let gapCount = Double(max(0,line.count-1))
                var sizes: [Int:Double] = [:]
                var remaining = line.filter { fills(layers[$0]) }
                var budget = main-fixed-gapCount*gap
                while !remaining.isEmpty {
                    let share = max(1,budget/Double(remaining.count))
                    let limited = remaining.filter { layers[$0].bounded(share,horizontal:h) != share }
                    if limited.isEmpty { for i in remaining { sizes[i] = share }; break }
                    for i in limited {
                        let size = layers[i].bounded(share,horizontal:h)
                        sizes[i] = size
                        budget -= size
                    }
                    remaining.removeAll { sizes[$0] != nil }
                }
                let occupied = fixed + sizes.values.reduce(0,+)
                let spacing = flow.spaceBetween == true && !hugMain && gapCount > 0 && countFill == 0 ? max(0,(main-occupied)/gapCount) : gap
                let extent = occupied+gapCount*spacing
                var u = hugMain ? 0 : primary.inset(max(0,main-extent))
                for i in line {
                    let m = sizes[i] ?? length(layers[i])
                    let fillCross = (h ? layers[i].heightMode : layers[i].widthMode) == .fill && !hugCross
                    let c = fillCross ? layers[i].bounded(availableCross,horizontal:!h) : breadth(layers[i])
                    let aligned = v + secondary.inset(max(0,availableCross-c))
                    layers[i].x = left + (h ? u : aligned)
                    layers[i].y = top + (h ? aligned : u)
                    layers[i].width = h ? m : c
                    layers[i].height = h ? c : m
                    u += m+spacing
                }
                maxMain = max(maxMain,extent)
                v += extents[lineIndex]+crossGap
            }
            content = CGSize(width:h ? maxMain : totalCross,height:h ? totalCross : maxMain)
        }
        return CGSize(width:content.width+left+right,height:content.height+top+bottom)
    }

    private mutating func grid(_ flow: StackLayout,ids: [Int],inner: CGSize,origin: CGPoint,hugX: Bool,hugY: Bool) -> CGSize {
        let columns = min(64,max(1,flow.columns ?? 2))
        let gx = flow.gap, gy = flow.crossGap ?? gx
        struct Cell { let index: Int, row: Int, column: Int, width: Int, height: Int }
        var cells: [Cell] = [], occupied: Set<Int> = []
        var cursor = 0, rowCount = min(128,max(1,flow.rows ?? 1))

        // Reserve explicitly placed cells before auto-placement, preserving input order within each class.
        let ordered = ids.filter { layers[$0].gridColumn != nil || layers[$0].gridRow != nil }
            + ids.filter { layers[$0].gridColumn == nil && layers[$0].gridRow == nil }
        for i in ordered {
            let w = min(columns,max(1,layers[i].columnSpan ?? 1)), h = min(64,max(1,layers[i].rowSpan ?? 1))
            func fits(_ p: Int) -> Bool {
                guard p%columns+w <= columns else { return false }
                for y in 0..<h { for x in 0..<w where occupied.contains(p+y*columns+x) { return false } }
                return true
            }
            while !fits(cursor) { cursor += 1 }
            cells.append(Cell(index:i,row:cursor/columns,column:cursor%columns,width:w,height:h))
            for y in 0..<h { for x in 0..<w { occupied.insert(cursor+y*columns+x) } }
            rowCount = max(rowCount,cursor/columns+h)

            cursor += w
        }
        func tracks(count:Int,gap:Double,available:Double,hug:Bool,horizontal:Bool,settings:[Int:GridTrack]) -> [Double] {
            var natural = Array(repeating:1.0,count:count)
            for cell in cells {
                let start = horizontal ? cell.column : cell.row, span = horizontal ? cell.width : cell.height
                let measured = horizontal ? layers[cell.index].width : layers[cell.index].height
                for j in start..<start+span { natural[j] = max(natural[j],(measured-gap*Double(span-1))/Double(span)) }
            }
            var sizes = natural, free: [Int] = []
            for i in sizes.indices {
                let spec = settings[i] ?? GridTrack()
                switch spec.mode {
                case .fixed: sizes[i] = max(1,spec.size)
                case .hug: break
                case .fill: if !hug { sizes[i] = 0; free.append(i) }
                }
            }
            let leftover = max(1,(available-gap*Double(count-1)-sizes.reduce(0,+))/Double(max(1,free.count)))
            for i in free { sizes[i] = leftover }
            return sizes
        }
        let widths = tracks(count:columns,gap:gx,available:inner.width,hug:hugX,horizontal:true,settings:flow.columnTracks ?? [:])
        let heights = tracks(count:rowCount,gap:gy,available:inner.height,hug:hugY,horizontal:false,settings:flow.rowTracks ?? [:])
        func offsets(_ sizes:[Double],_ gap:Double) -> [Double] {
            var result = [0.0]
            for size in sizes { result.append(result.last!+size+gap) }
            return result
        }
        let xs = offsets(widths,gx), ys = offsets(heights,gy)
        for cell in cells {
            let i = cell.index
            let w = xs[cell.column+cell.width]-xs[cell.column]-gx, h = ys[cell.row+cell.height]-ys[cell.row]-gy
            if layers[i].widthMode == .fill { layers[i].width = layers[i].bounded(w,horizontal:true) }
            if layers[i].heightMode == .fill { layers[i].height = layers[i].bounded(h,horizontal:false) }
            layers[i].x = origin.x+xs[cell.column]+(flow.horizontalAlign ?? .start).inset(w-layers[i].width)
            layers[i].y = origin.y+ys[cell.row]+(flow.verticalAlign ?? .start).inset(h-layers[i].height)
        }
        return CGSize(width:xs.last!-gx,height:ys.last!-gy)
    }
}
