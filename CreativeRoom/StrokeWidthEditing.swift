import AppKit

struct StrokeWidthPoint: Codable, Equatable, Identifiable {
    var id = UUID()
    var position: Double
    var width: Double
}

/// Arc-length coordinates for the two handles of a variable-width stroke.
struct StrokeAxis {
    struct Sample {
        let point: CGPoint
        let distance: CGFloat
    }
    let samples: [Sample]
    let length: CGFloat

    init?(_ path: CGPath) {
        var points: [Sample] = [], total: CGFloat = 0, started = false, compound = false
        path.flattened(threshold: 0.2).applyWithBlock { ptr in
            let e = ptr.pointee
            if e.type == .closeSubpath { compound = true; return }
            guard e.type == .moveToPoint || e.type == .addLineToPoint else { return }
            let p = e.points[0]
            if e.type == .moveToPoint {
                if started { compound = true }
                started = true
            }
            if let last = points.last {
                let d = hypot(p.x-last.point.x,p.y-last.point.y)
                if d < 0.00001 { return }
                total += d
            }
            points.append(.init(point: p, distance: total))
        }
        guard !compound, points.count > 1, total > 0 else { return nil }
        samples = points
        length = total
    }

    func frame(at t: CGFloat) -> (point: CGPoint, normal: CGPoint) {
        let d = max(0,min(1,t))*length
        var lo = 0, hi = samples.count-1
        while hi-lo > 1 {
            let mid = (lo+hi)/2
            if samples[mid].distance <= d { lo = mid } else { hi = mid }
        }
        let a = samples[lo], b = samples[hi], span = b.distance-a.distance
        let dx = (b.point.x-a.point.x)/span, dy = (b.point.y-a.point.y)/span
        return (CGPoint(x:a.point.x+dx*(d-a.distance),y:a.point.y+dy*(d-a.distance)), CGPoint(x:-dy,y:dx))
    }

    func closest(to point: CGPoint) -> (t: CGFloat, distance: CGFloat) {
        var best = (t: CGFloat.zero, distance: CGFloat.infinity)
        for i in 1..<samples.count {
            let a = samples[i-1], b = samples[i], span = b.distance-a.distance
            let dx = (b.point.x-a.point.x)/span, dy = (b.point.y-a.point.y)/span
            let along = max(0,min(span,(point.x-a.point.x)*dx+(point.y-a.point.y)*dy))
            let distance = hypot(a.point.x+along*dx-point.x,a.point.y+along*dy-point.y)
            if distance < best.distance { best = ((a.distance+along)/length, distance) }
        }
        return best
    }

    func outline(_ stroke: LayerStroke) -> CGPath {
        var positions = Set(samples.map { $0.distance/length })
        positions.formUnion((stroke.widthPoints ?? []).map { CGFloat($0.position) })
        let path = CGMutablePath()
        var right: [CGPoint] = []
        for t in positions.sorted() {
            let (p,normal) = frame(at:t), radius = stroke.width(at:t)/2
            let left = CGPoint(x:p.x+normal.x*radius,y:p.y+normal.y*radius)
            if right.isEmpty { path.move(to:left) } else { path.addLine(to:left) }
            right.append(CGPoint(x:p.x-normal.x*radius,y:p.y-normal.y*radius))
        }
        for p in right.reversed() { path.addLine(to:p) }
        path.closeSubpath()
        var result: CGPath = path
        for t: CGFloat in [0,1] {
            let (p,n) = frame(at:t), r = CGFloat(stroke.width(at:t))/2
            guard r > 0 else { continue }
            if stroke.cap == .round {
                result = result.union(CGPath(ellipseIn:CGRect(x:p.x-r,y:p.y-r,width:2*r,height:2*r),transform:nil))
            } else if stroke.cap == .square {
                let sign: CGFloat = t == 0 ? -1 : 1
                let cap = CGMutablePath()
                cap.move(to:CGPoint(x:p.x+n.x*r,y:p.y+n.y*r))
                cap.addLine(to:CGPoint(x:p.x+n.x*r+n.y*r*sign,y:p.y+n.y*r-n.x*r*sign))
                cap.addLine(to:CGPoint(x:p.x-n.x*r+n.y*r*sign,y:p.y-n.y*r-n.x*r*sign))
                cap.addLine(to:CGPoint(x:p.x-n.x*r,y:p.y-n.y*r))
                cap.closeSubpath(); result = result.union(cap)
            }
        }
        return result
    }
}

extension LayerStroke {
    func width(at position: Double) -> Double {
        let stops = widthPoints ?? []
        var left = (t:0.0, w:width), right = (t:1.0, w:width)
        for stop in stops {
            if abs(stop.position-position) < 0.000001 { return stop.width }
            if stop.position < position && stop.position >= left.t { left = (stop.position,stop.width) }
            if stop.position > position && stop.position <= right.t { right = (stop.position,stop.width) }
        }
        return left.w + (right.w-left.w)*(position-left.t)/max(0.000001,right.t-left.t)
    }
}
