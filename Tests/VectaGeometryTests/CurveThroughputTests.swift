#if !DEBUG
import CoreGraphics
import Foundation
import Testing
@testable import VectaGeometry

@Suite struct CurveThroughputTests {
    @Test func releaseCurveThroughput() {
        let shapes = (0..<100).map { i in
            VectorPath.ellipse(in: CGRect(x: 50 * (i % 10), y: 43 * (i / 10), width: 32 + (i % 5), height: 29))
        }
        let compound = VectorPath(subpaths: shapes.flatMap(\.subpaths))
        let style = StrokeGeometry(width: 4, cap: .round, join: .round)
        let clock = ContinuousClock()
        let iterations = 100
        let segmentCount = iterations * 4 * shapes.count
        var flatPoints = 0, strokeAnchors = 0
        let flattenDuration = clock.measure {
            for _ in 0..<iterations { flatPoints += compound.flattened(tolerance: 0.15).reduce(0) { $0 + $1.points.count } }
        }
        let strokeDuration = clock.measure {
            for _ in 0..<iterations { strokeAnchors += compound.stroked(style).anchorCount }
        }
        #expect(flatPoints > 0 && strokeAnchors > 0)
        report("flatten", units: segmentCount, elapsed: flattenDuration, output: flatPoints)
        report("stroke", units: segmentCount, elapsed: strokeDuration, output: strokeAnchors)

        let samples: [CGPoint] = (0..<10_000).map { i in
            let t = Double(i) / 9_999
            return CGPoint(x: 400 * t, y: 30 * sin(t * 2 * .pi) + 15 * sin(t * 4 * .pi))
        }
        var fitted = Subpath()
        let fitDuration = clock.measure { fitted = PathFitter.fit(points: samples, tolerance: 0.1) }
        #expect(fitted.anchors.count < 30)
        report("fit", units: samples.count, elapsed: fitDuration, output: fitted.anchors.count)
    }

    private func report(_ operation: String, units: Int, elapsed: Duration, output: Int) {
        let components = elapsed.components
        let seconds = Double(components.seconds) + Double(components.attoseconds) * 1e-18
        print("Geometry \(operation) \(units) inputs, \(output) outputs, \(String(format: "%.4f", seconds)) s, \(Int(Double(units) / seconds)) inputs/s")
    }
}
#endif
