import CoreGraphics
import Foundation

struct StrokeProfile {
    struct Sample {
        var radius: CurveVector
        var slope: CurveVector = .zero
    }

    private let stops: [WidthStop]
    let halfWidth: Double

    init(_ stroke: StrokeGeometry) {
        halfWidth = stroke.width / 2
        var stops: [WidthStop] = []
        for stop in stroke.widthProfile.filter({
            $0.position.isFinite && $0.left.isFinite && $0.right.isFinite
        }).sorted(by: { $0.position < $1.position }) {
            let position = min(1, max(0, stop.position))
            let value = WidthStop(position: position, left: max(0, stop.left), right: max(0, stop.right))
            if stops.last?.position == position { stops[stops.count - 1] = value } else { stops.append(value) }
        }
        self.stops = stops
    }

    var hasWidth: Bool {
        halfWidth > 0 && (stops.isEmpty || stops.contains { $0.left > 0 || $0.right > 0 })
    }

    var varies: Bool { stops.count > 1 }

    func sample(at distance: Double, length: Double) -> Sample {
        guard let first = stops.first, let last = stops.last else {
            return Sample(radius: CurveVector(repeating: halfWidth))
        }
        func radius(_ stop: WidthStop) -> CurveVector {
            halfWidth * CurveVector(stop.left, stop.right)
        }
        let position = length > 0 ? min(1, max(0, distance / length)) : 0
        if position <= first.position { return Sample(radius: radius(first)) }
        if position >= last.position { return Sample(radius: radius(last)) }
        var lower = 0, upper = stops.count - 1
        while upper - lower > 1 {
            let mid = (lower + upper) / 2
            if stops[mid].position <= position { lower = mid } else { upper = mid }
        }
        let a = stops[lower], b = stops[upper]
        let span = b.position - a.position
        let t = (position - a.position) / span
        let start = radius(a), delta = radius(b) - start
        return Sample(radius: start + (t * t * (3 - 2 * t)) * delta, slope: (6 * t * (1 - t) / span / length) * delta)
    }

    func breakpoints(length: Double) -> [Double] {
        stops.map { $0.position * length }.filter { $0 > 0 && $0 < length }
    }
}
