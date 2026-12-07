import SwiftUI

extension EnvironmentValues {
    @Entry var beginImageCrop: (() -> Void)? = nil
}

extension LayerPaint {
    /// The stored image box is relative to the painted bounds, in top-left coordinates.
    func imageRect(in frame: CGRect, imageSize: CGSize) -> CGRect {
        if let r = imagePlacement {
            return CGRect(x: frame.minX + r.origin.x * frame.width, y: frame.minY + r.origin.y * frame.height,
                          width: r.width * frame.width, height: r.height * frame.height)
        }
        guard stretchImage != true, imageSize.width > 0, imageSize.height > 0 else { return frame }
        let scale = max(frame.width / imageSize.width, frame.height / imageSize.height)
        let w = imageSize.width * scale, h = imageSize.height * scale
        return CGRect(x: frame.midX - w / 2, y: frame.midY - h / 2, width: w, height: h)
    }
}

struct ImageCropSession: Equatable {
    let page: UUID
    let rows: PaintRows
    let index: Int
    let frame: CGRect
    let transform: CGAffineTransform
    let source: LayerPaint
    let initialBox: CGRect
    var imageBox: CGRect

    init?(_ rows: PaintRows?, selection: Set<UUID>, page: Artboard) {
        guard let rows, rows.indices.count == 1, let index = rows.indices.first, selection == [rows.layerID],
              let item = page.scene.byID[rows.layerID], item.visible, !item.locked else { return nil }
        transform = CGAffineTransform(translationX: item.layer.x - item.rect.minX, y: item.layer.y - item.rect.minY).concatenating(item.toPage)
        self.page = page.id
        self.rows = rows
        self.index = index
        switch rows.source {
        case .fill:
            let stack = item.layer.fillStack
            guard stack.indices.contains(index), stack[index].hidden != true else { return nil }
            source = stack[index]
            frame = item.layer.kind == .pencil ? item.rect.insetBy(dx: -item.layer.strokeWidth/2, dy: -item.layer.strokeWidth/2) : item.rect
        case .stroke:
            let stack = item.layer.strokeStack
            guard stack.indices.contains(index), stack[index].visible else { return nil }
            source = stack[index].paint
            frame = item.layer.strokeOutline(stack[index]).boundingBoxOfPath.offsetBy(dx: item.rect.minX-item.layer.x, dy: item.rect.minY-item.layer.y)
        }
        guard source.kind == .image, let image = source.renderedImage, !frame.isEmpty else { return nil }
        initialBox = source.imageRect(in: frame, imageSize: image.size)
        imageBox = initialBox
    }

    enum Target { case move, resize(ResizeHandle) }
    func hit(_ point: CGPoint, scale: CGFloat) -> Target? {
        let point = point.applying(transform.inverted())
        for handle in ResizeHandle.allCases {
            let p = handle.anchor(in: imageBox)
            if hypot(p.x-point.x, p.y-point.y) <= 8/scale { return .resize(handle) }
        }
        return imageBox.contains(point) || frame.contains(point) ? .move : nil
    }

    func applying(to original: Artboard) -> Artboard {
        var board = original
        guard imageBox != initialBox, board.id == page, let i = board.layers.firstIndex(where: { $0.id == rows.layerID }) else { return board }
        var paint = source
        paint.imagePlacement = CGRect(x: (imageBox.minX-frame.minX)/frame.width, y: (imageBox.minY-frame.minY)/frame.height,
                                      width: imageBox.width/frame.width, height: imageBox.height/frame.height)
        guard paint.isValid else { return board }
        switch rows.source {
        case .fill:
            var stack = board.layers[i].fillStack
            guard stack.indices.contains(index), stack[index] == source else { return board }
            stack[index] = paint
            board.layers[i].setFills(stack)
        case .stroke:
            var stack = board.layers[i].strokeStack
            guard stack.indices.contains(index), stack[index].paint == source else { return board }
            stack[index].paint = paint
            board.layers[i].setStrokes(stack)
        }
        return board
    }

    func draw(scale: CGFloat) {
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current?.cgContext.concatenate(transform)
        if let cg = NSGraphicsContext.current?.cgContext,
           let image = source.renderedImage(in:frame,context:cg), !frame.contains(imageBox) {
            NSGraphicsContext.saveGraphicsState()
            let outside = NSBezierPath(rect: frame.union(imageBox))
            outside.appendRect(frame)
            outside.windingRule = .evenOdd
            outside.addClip()
            image.draw(in: imageBox, from: .zero, operation: .sourceOver, fraction: 0.35, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }
        if imageBox != frame {
            let mask = NSBezierPath(rect: frame)
            mask.lineWidth = 1 / scale
            mask.setLineDash([3 / scale, 3 / scale], count: 2, phase: 0)
            NSColor.controlAccentColor.setStroke()
            mask.stroke()
        }
        let outline = NSBezierPath(rect: imageBox)
        NSColor.controlAccentColor.setStroke()
        outline.lineWidth = 1.5/scale
        outline.stroke()
        for handle in ResizeHandle.allCases {
            let point = handle.anchor(in: imageBox)
            let r = 3.5/scale
            let box = NSBezierPath(rect: CGRect(x: point.x-r, y: point.y-r, width: 2*r, height: 2*r))
            NSColor.white.setFill(); box.fill(); box.lineWidth = 1/scale; box.stroke()
        }
    }
}
