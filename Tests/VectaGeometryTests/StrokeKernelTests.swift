import CoreGraphics
import Foundation
import Testing
@testable import VectaGeometry

@Suite struct StrokeKernelTests {
    @Test func strokesAndDashesMatchQuartzRasterCoverage() throws {
        var random = GeometryRandom()
        var paths = [
            VectorPath.rect(CGRect(x: -21, y: -19, width: 51, height: 39)),
            VectorPath.ellipse(in: CGRect(x: -30, y: -16, width: 60, height: 32)),
            VectorPath.polygon([CGPoint(x: -28, y: 18), CGPoint(x: 5, y: -20), CGPoint(x: -1, y: 18)], closed: false),
            path(for: CubicSegment(p0: .zero, c1: CGPoint(x: 35, y: 40), c2: CGPoint(x: -35, y: 40), p3: .zero)),
            path(for: CubicSegment(p0: .zero, c1: CGPoint(x: 4, y: 1e-6),
                                   c2: CGPoint(x: 33, y: -1e-6), p3: CGPoint(x: 40, y: 0)))
        ]
        for _ in 0..<10 {
            paths.append(path(for: CubicSegment(p0: random.point(size: 60), c1: random.point(size: 90),
                                               c2: random.point(size: 90), p3: random.point(size: 60))))
        }
        let styles = [
            StrokeGeometry(width: 5, cap: .butt, join: .miter, miterLimit: 2),
            StrokeGeometry(width: 7, cap: .square, join: .bevel),
            StrokeGeometry(width: 11, cap: .round, join: .round),
            StrokeGeometry(width: 4, cap: .round, join: .round, dashes: [8, 4, 3], dashPhase: 4),
            StrokeGeometry(width: 4, cap: .butt, join: .miter, dashes: [6, 0, 4, 8], dashPhase: 2)
        ]
        for (i, path) in paths.enumerated() {
            for (j, style) in styles.enumerated() {
                let actual = path.stroked(style)
                #expect(actual.subpaths.allSatisfy { $0.isClosed })
                let quartz = quartzOutline(path.cgPath, style)
                let actualPixels = try #require(mask(actual.cgPath))
                let expectedPixels = try #require(mask(quartz))
                var difference = 0, covered = 0
                for (a, b) in zip(actualPixels, expectedPixels) {
                    difference += abs(Int(a) - Int(b))
                    covered += max(Int(a), Int(b))
                }
                let error = Double(difference) / Double(max(1, covered))
                #expect(error < 0.045, "fixture \(i), style \(j), coverage difference \(error)")
            }
        }
    }

    @Test func strokeDistinguishesTrueReversalsFromTightSmoothTurns() {
        let exact = CubicSegment(p0: .zero, c1: CGPoint(x: 24, y: 0), c2: CGPoint(x: -24, y: 0), p3: .zero)
        let onAxis = path(for: exact)
        let extent = 4 * sqrt(3.0)
        let radius = 5.5
        #expect(abs(onAxis.length - 4 * extent) < 1e-7)
        let bevel = onAxis.stroked(StrokeGeometry(width: 2 * radius, join: .bevel))
        #expect(abs(bevel.bounds.maxX - extent) < 1e-8)
        #expect(abs(bevel.bounds.minX + extent) < 1e-8)
        let round = onAxis.stroked(StrokeGeometry(width: 2 * radius, join: .round))
        #expect(abs(round.bounds.maxX - extent - radius) < 1e-8)
        #expect(abs(round.bounds.minX + extent + radius) < 1e-8)
        #expect(round.contains(CGPoint(x: -extent - radius * 0.9, y: 0)))

        // A nonzero transverse derivative sweeps the entire normal fan at each reversal.
        // Quartz snaps this fixture to a collinear reversal without the fan.
        let near = path(for: CubicSegment(p0: .zero, c1: CGPoint(x: 100, y: 1e-6),
                                         c2: CGPoint(x: -100, y: -1e-6), p3: CGPoint(x: 20, y: 0)))
        for scale in [1e-3, 1, 1e6] {
            let curve = near.applying(CGAffineTransform(scaleX: scale, y: scale))
            let style = StrokeGeometry(width: 2 * radius * scale, join: .miter)
            let outline = curve.stroked(style)
            #expect(abs(outline.bounds.maxX - curve.bounds.maxX - radius * scale) < 1e-4 * scale, "scale \(scale)")
            #expect(abs(outline.bounds.minX - curve.bounds.minX + radius * scale) < 1e-4 * scale, "scale \(scale)")
            let right = CGPoint(x: curve.bounds.maxX + radius * scale * 0.8, y: 0.1 * scale)
            #expect(outline.contains(right), "scale \(scale)")
        }
    }

    @Test func dashPhaseJoinsSeamsAndEmitsPointDashes() {
        let polygon = VectorPath.rect(CGRect(x: 0, y: 0, width: 10, height: 10))
        let style = StrokeGeometry(width: 2, cap: .butt, join: .miter, dashes: [8, 4], dashPhase: 1)
        let outline = polygon.stroked(style)
        #expect(outline.contains(CGPoint(x: -0.7, y: -0.7)))
        #expect(!outline.contains(CGPoint(x: 8, y: 0.4)))
        let line = VectorPath.line(from: .zero, to: CGPoint(x: 30, y: 0))
        let dots = line.stroked(StrokeGeometry(width: 2, cap: .round, dashes: [0, 5], dashPhase: -2))
        #expect(dots.contains(CGPoint(x: 2, y: 0)))
        #expect(dots.contains(CGPoint(x: 7, y: 0)))
        #expect(!dots.contains(CGPoint(x: 4.5, y: 0)))
        let noGaps = line.stroked(StrokeGeometry(width: 2, cap: .butt, dashes: [1, 0]))
        #expect(noGaps.contains(CGPoint(x: 15, y: 0.5)))
        // A very short final run still gets its round cap.
        let tail = VectorPath.line(from: .zero, to: CGPoint(x: 10.03, y: 0))
            .stroked(StrokeGeometry(width: 2, cap: .round, dashes: [5, 5]))
        #expect(tail.contains(CGPoint(x: 10.9, y: 0)))
    }

    @Test func variableWidthUsesLeftAndRightRadiiAlongArcLength() {
        let line = VectorPath.polygon([.zero, CGPoint(x: 20, y: 0), CGPoint(x: 100, y: 0)], closed: false)
        let stroke = StrokeGeometry(width: 10, cap: .round, widthProfile: [
            WidthStop(position: 0, left: 1, right: 0.5),
            WidthStop(position: 0.5, left: 2, right: 3),
            WidthStop(position: 1, left: 0.5, right: 1)
        ])
        let shape = line.stroked(stroke)
        #expect(shape.contains(CGPoint(x: 50, y: -9.9)))
        #expect(shape.contains(CGPoint(x: 50, y: 14.9)))
        #expect(!shape.contains(CGPoint(x: 50, y: -10.1)))
        #expect(!shape.contains(CGPoint(x: 50, y: 15.1)))
        #expect(shape.contains(CGPoint(x: 25, y: -7.4)))
        #expect(!shape.contains(CGPoint(x: 25, y: -7.6)))
        #expect(shape.contains(CGPoint(x: -3, y: -1.25)))
        #expect(shape.subpaths.contains { $0.segments.contains { !$0.isLine } })
        let zero = StrokeGeometry(width: 10, cap: .round, widthProfile: [WidthStop(position: 0, left: 0, right: 0)])
        #expect(line.stroked(zero).isEmpty)
    }

    @Test func dotsTightCurvesAndFilledOffsetsKeepExpectedCoverage() {
        let dot = VectorPath.line(from: .zero, to: .zero)
        #expect(dot.stroked(StrokeGeometry(width: 4)).isEmpty)
        #expect(dot.stroked(StrokeGeometry(width: 4, cap: .round)).contains(CGPoint(x: 0, y: 1.9)))
        #expect(dot.stroked(StrokeGeometry(width: 4, cap: .square)).contains(CGPoint(x: 1.9, y: 1.9)))
        for scale in [1e-3, 1.0, 1e6] {
            let circle = VectorPath.ellipse(in: CGRect(x: -scale, y: -scale, width: 2 * scale, height: 2 * scale))
            let band = circle.stroked(StrokeGeometry(width: 5 * scale, cap: .round, join: .round))
            #expect(band.contains(.zero), "scale \(scale)")
            #expect(band.contains(CGPoint(x: 0, y: 3.4 * scale)))
            #expect(!band.contains(CGPoint(x: 0, y: 3.6 * scale)))
        }

        let outer = VectorPath.rect(CGRect(x: 0, y: 0, width: 40, height: 40))
        let hole = VectorPath.rect(CGRect(x: 10, y: 10, width: 20, height: 20)).reversed()
        let donut = outer + hole
        let grown = donut.offset(by: 3)
        #expect(grown.contains(CGPoint(x: -2, y: -2)))
        #expect(grown.contains(CGPoint(x: 11, y: 11)))
        #expect(!grown.contains(CGPoint(x: 20, y: 20)))
        let shrunk = donut.offset(by: -3)
        #expect(shrunk.contains(CGPoint(x: 5, y: 5)))
        #expect(!shrunk.contains(CGPoint(x: 1, y: 1)))
        #expect(!shrunk.contains(CGPoint(x: 14, y: 9)))
        #expect(donut.offset(by: -8).isEmpty)
        #expect(donut.offset(by: 12).contains(CGPoint(x: 20, y: 20)))
    }

    private func quartzOutline(_ path: CGPath, _ style: StrokeGeometry) -> CGPath {
        let cap: CGLineCap = switch style.cap { case .butt: .butt; case .round: .round; case .square: .square }
        let join: CGLineJoin = switch style.join { case .miter: .miter; case .round: .round; case .bevel: .bevel }
        let source = style.dashes.isEmpty ? path : path.copy(dashingWithPhase: style.dashPhase, lengths: style.dashes.map { CGFloat($0) })
        return source.copy(strokingWithWidth: style.width, lineCap: cap, lineJoin: join, miterLimit: style.miterLimit)
    }

    private func mask(_ path: CGPath) -> [UInt8]? {
        let side = 224
        var pixels = [UInt8](repeating: 0, count: side * side)
        return pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.translateBy(x: Double(side) / 2, y: Double(side) / 2)
            context.scaleBy(x: 2, y: 2)
            context.setFillColor(gray: 1, alpha: 1)
            context.addPath(path)
            context.fillPath()
            return true
        } ? pixels : nil
    }
}
