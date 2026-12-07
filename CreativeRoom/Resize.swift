import AppKit

enum ResizeHandle: CaseIterable {
    case topLeft, topRight, bottomRight, bottomLeft, left, right, top, bottom

    var xDirection: CGFloat {
        switch self {
        case .topLeft, .bottomLeft, .left: -1
        case .topRight, .bottomRight, .right: 1
        default: 0
        }
    }

    var yDirection: CGFloat {
        switch self {
        case .topLeft, .topRight, .top: -1
        case .bottomLeft, .bottomRight, .bottom: 1
        default: 0
        }
    }

    var cursor: NSCursor {
        let position: NSCursor.FrameResizePosition
        switch self {
        case .topLeft: position = .topLeft
        case .topRight: position = .topRight
        case .bottomLeft: position = .bottomLeft
        case .bottomRight: position = .bottomRight
        case .left: position = .left
        case .right: position = .right
        case .top: position = .top
        case .bottom: position = .bottom
        }
        return .frameResize(position: position, directions: .all)
    }

    func anchor(in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX + xDirection * rect.width / 2, y: rect.midY + yDirection * rect.height / 2)
    }

    func hitArea(in rect: CGRect, tolerance: CGFloat) -> CGRect {
        let point = anchor(in: rect)
        let radiusX = min(tolerance, max(1, rect.width / 3))
        let radiusY = min(tolerance, max(1, rect.height / 3))
        return CGRect(x: xDirection == 0 ? rect.minX + radiusX : point.x - radiusX,
                      y: yDirection == 0 ? rect.minY + radiusY : point.y - radiusY,
                      width: xDirection == 0 ? max(0, rect.width - 2 * radiusX) : 2 * radiusX,
                      height: yDirection == 0 ? max(0, rect.height - 2 * radiusY) : 2 * radiusY)
    }

    func resolve(_ rect: CGRect, delta: CGPoint, targets: [CGRect], scale: CGFloat,
                 proportional: Bool, fromCenter: Bool, wholePixels: Bool = false, canvasGuides: [CanvasGuide] = []) -> (rect: CGRect, guides: [CGRect]) {
        let anchor = anchor(in: rect)
        let end = CGPoint(x: anchor.x + delta.x, y: anchor.y + delta.y)
        let tolerance = 5 / scale
        func nearest(_ coordinate: CGFloat, horizontal: Bool) -> (value: CGFloat, rect: CGRect)? {
            var best: (value: CGFloat, rect: CGRect)?
            var distance = tolerance
            for target in targets {
                let marks = horizontal ? [target.minX, target.midX, target.maxX] : [target.minY, target.midY, target.maxY]
                for mark in marks where abs(mark - coordinate) < distance {
                    distance = abs(mark - coordinate)
                    best = (mark, target)
                }
            }
            for guide in canvasGuides where guide.horizontal != horizontal {
                if abs(guide.position-coordinate) < distance {
                    distance = abs(guide.position-coordinate)
                    best = (guide.position,rect)
                }
            }
            return best
        }
        let snapX = xDirection == 0 ? nil : nearest(end.x, horizontal: true)
        let snapY = yDirection == 0 ? nil : nearest(end.y, horizontal: false)
        let factor: CGFloat = fromCenter ? 2 : 1
        var width = max(1, rect.width + ((snapX?.value ?? end.x) - anchor.x) * xDirection * factor)
        var height = max(1, rect.height + ((snapY?.value ?? end.y) - anchor.y) * yDirection * factor)
        if proportional {
            let aspect = rect.width / rect.height
            let driveWidth = yDirection == 0 || (xDirection != 0 &&
                (snapX != nil || (snapY == nil && abs(width / rect.width - 1) >= abs(height / rect.height - 1))))
            if driveWidth { height = max(1, width / aspect) } else { width = max(1, height * aspect) }
        }
        if wholePixels {
            if width != rect.width { width.round() }
            if height != rect.height { height.round() }
        }
        let x = fromCenter || xDirection == 0 ? rect.midX - width / 2 : xDirection < 0 ? rect.maxX - width : rect.minX
        let y = fromCenter || yDirection == 0 ? rect.midY - height / 2 : yDirection < 0 ? rect.maxY - height : rect.minY
        let result = CGRect(x: x, y: y, width: width, height: height)
        let final = self.anchor(in: result)
        var guides: [CGRect] = []
        if let snapX, abs(final.x - snapX.value) < 0.001 {
            guides += SpacingAxis.horizontal.alignmentGuides(for: result, targets: targets, scale: scale)
        }
        if let snapY, abs(final.y - snapY.value) < 0.001 {
            guides += SpacingAxis.vertical.alignmentGuides(for: result, targets: targets, scale: scale)
        }
        return (result, guides)
    }
}

enum ResizeConstraint: String, Codable, CaseIterable {
    case start, center, end, stretch, scale
    func label(horizontal: Bool) -> String {
        switch self {
        case .start: horizontal ? "Left" : "Top"
        case .center: "Center"
        case .end: horizontal ? "Right" : "Bottom"
        case .stretch: horizontal ? "Left & right" : "Top & bottom"
        case .scale: "Scale"
        }
    }
    func resolve(position: Double, length: Double, from old: Double, to new: Double) -> (Double, Double) {
        let delta = new-old
        switch self {
        case .start: return (position, length)
        case .center: return (position+delta/2, length)
        case .end: return (position+delta, length)
        case .stretch: return (position, max(1, length+delta))
        case .scale:
            let ratio = new/max(1, old)
            return (position*ratio, max(1, length*ratio))
        }
    }
}

extension Artboard {
    mutating func applyConstraints(from previous: Artboard) {
        guard layers.contains(where: { $0.horizontalConstraint != nil || $0.verticalConstraint != nil }) else { return }
        let old = previous.scene.byID
        let indices = Dictionary(uniqueKeysWithValues: layers.indices.map { (layers[$0].id, $0) })
        // Parent-first traversal lets resizing an inner frame propagate to its own children.
        for item in scene.ordered {
            guard let i = indices[item.id], let parent = item.layer.parentID, let pi = indices[parent],
                  let oldParent = old[parent]?.layer, let child = old[item.id]?.layer, child.parentID == parent,
                  layers[pi].isGroup != true, layers[pi].stack == nil || item.layer.absolutePosition == true else { continue }
            let container = layers[pi]
            if let mode = item.layer.horizontalConstraint, container.width != oldParent.width,
               item.layer.x == child.x, item.layer.width == child.width {
                let (x, width) = mode.resolve(position: child.x, length: child.width, from: oldParent.width, to: container.width)
                layers[i].x = x
                layers[i].width = width

            }
            if let mode = item.layer.verticalConstraint, container.height != oldParent.height,
               item.layer.y == child.y, item.layer.height == child.height {
                let (y, height) = mode.resolve(position: child.y, length: child.height, from: oldParent.height, to: container.height)
                layers[i].y = y
                layers[i].height = height
            }
            layers[i].resizeTextBox(widthChanged: layers[i].width != item.layer.width, heightChanged: layers[i].height != item.layer.height)
        }
    }
}
