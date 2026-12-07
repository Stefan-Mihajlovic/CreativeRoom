import AppKit

struct CanvasShader {
    let layerID, effectID: UUID
    let transform: CGAffineTransform
    let rect: CGRect
    let center: CGPoint

    init?(_ effectID: UUID?, selection: Set<UUID>, scene: PageScene) {
        guard let effectID, selection.count == 1, let id = selection.first,
              let placed = scene.byID[id], placed.visible, !placed.locked, !placed.rect.isEmpty,
              let effect = placed.layer.effects?.first(where: { $0.id == effectID && $0.enabled }),
              let shader = effect.shader, shader.preset.centerControl else { return nil }
        layerID = id
        self.effectID = effectID
        rect = placed.layer.rect
        transform = placed.toPage
        center = CGPoint(x: rect.minX + rect.width * shader.centerX,
                         y: rect.minY + rect.height * shader.centerY).applying(transform)
    }

    func hit(_ point: CGPoint, scale: CGFloat) -> Bool {
        hypot(point.x - center.x, point.y - center.y) * scale <= 9
    }

    func draw(scale: CGFloat) {
        let dot = NSBezierPath(ovalIn: CGRect(x: center.x - 5/scale, y: center.y - 5/scale,
                                             width: 10/scale, height: 10/scale))
        NSColor.controlAccentColor.setFill()
        dot.fill()
        dot.lineWidth = 1.5/scale
        NSColor.white.setStroke()
        dot.stroke()
    }

    func applying(dx: CGFloat, dy: CGFloat, to board: inout Artboard) {
        guard let i = board.layers.firstIndex(where: { $0.id == layerID }),
              let j = board.layers[i].effects?.firstIndex(where: { $0.id == effectID }) else { return }
        let point = CGPoint(x: center.x + dx, y: center.y + dy).applying(transform.inverted())
        board.layers[i].effects?[j].shader?.centerX = min(1, max(0, (point.x - rect.minX) / rect.width))
        board.layers[i].effects?[j].shader?.centerY = min(1, max(0, (point.y - rect.minY) / rect.height))
    }
}
