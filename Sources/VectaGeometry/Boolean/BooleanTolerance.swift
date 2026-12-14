// The tolerance model of the boolean engine: every "close enough" decision it makes, in one place.
import Foundation

extension BooleanEngine {
    /// The engine's precision as a fraction of the inputs' extent. Geometry closer than this is one feature.
    static let relativeTolerance = 1e-6

    /// Distances below which the engine treats geometry as touching, derived from the inputs.
    ///
    /// There is one tolerance, `snap`: one millionth of `extent`, the larger side of the box around every
    /// input control point (0.001 pt across a 1000 pt artwork, 28 times finer than Illustrator's default
    /// Pathfinder precision), so a 0.001 pt icon and a 1,000,000 pt poster resolve alike. It never drops below a
    /// few hundred ulps of the largest coordinate, where floating-point error lives. Within `snap`:
    ///
    /// - points are one vertex: intersections, T-junctions, anchors and the ends of overlaps merge, and an
    ///   input anchor always wins the vertex position, so untouched anchors come out bit-identical;
    /// - an edge that passes a vertex is routed through it (the snap-rounding rule), so moving a point onto
    ///   a vertex can never make two edges cross without meeting;
    /// - two curves that stay together along a stretch are one edge, carrying the windings of both inputs
    ///   (two rectangles with a common side, identical or re-parameterised circles);
    /// - an intersection is accepted only where both curves pass within it.
    ///
    /// Derived values: `flat` (snap / 16) is how close to its chord a Bézier piece must be before it is
    /// intersected as a line (Newton iteration on the original curves then restores full precision), and
    /// `validation` (1e-5 of the extent) is how near a boundary the self-check tolerates a disagreement.
    struct Tolerance: Sendable {
        let extent: Double
        let snap: Double
        let flat: Double
        let validation: Double

        init(extent rawExtent: Double, maxMagnitude: Double) {
            let magnitude = maxMagnitude.isFinite ? maxMagnitude : 0
            let extent = rawExtent.isFinite && rawExtent > 0 ? rawExtent : max(magnitude, 1)
            self.extent = extent
            snap = max(extent * BooleanEngine.relativeTolerance, magnitude * 1e-13, 1e-300)
            flat = snap / 16
            validation = max(extent * 1e-5, snap * 10)
        }

        /// The tolerance for a set of curves.
        init(curves: [Curve]) {
            var box = Box.empty
            var magnitude = 0.0
            for c in curves {
                for p in [c.p0, c.p1, c.p2, c.p3] {
                    box.add(p)
                    magnitude = max(magnitude, abs(p.x), abs(p.y))
                }
            }
            self.init(extent: box.isEmpty ? 0 : max(box.width, box.height), maxMagnitude: magnitude)
        }
    }
}
