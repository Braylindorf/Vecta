// Public boolean operations beyond the pairwise ones in PathOperations.swift: n-ary combinations from one
// arrangement of all inputs (Pathfinder), cutting (Knife) and erasing (Eraser).
import CoreGraphics
import Foundation

public extension VectorPath {
    /// The union of many filled paths, computed from one arrangement of all of them.
    ///
    /// Equivalent to folding `combined(with:_:)` over the paths, but each intersection is found once and the
    /// cost grows with the number of crossings rather than with repeated passes. `rules[i]` is the fill rule of
    /// `paths[i]` (missing entries mean `.nonZero`). The result is closed contours to fill with the non-zero
    /// rule; curves stay curves and untouched anchors are kept exactly.
    static func union(of paths: [VectorPath], rules: [FillRule] = []) -> VectorPath {
        BooleanEngine.keyedReporting(paths, rules: rules) { $0.isEmpty ? nil : 0 }.paths[0] ?? VectorPath()
    }

    /// Combines many filled paths by coverage: keeps every area where `isKept` returns true for the ascending
    /// indices of the paths covering it.
    ///
    /// Any boolean of any number of operands can be written this way; for example
    /// `{ $0.count == 1 }` keeps the areas covered by exactly one path, and `{ $0.contains(0) && $0.count > 1 }`
    /// keeps where the first path is overlapped. `isKept([])` is never asked. The result is closed contours to
    /// fill with the non-zero rule.
    static func combining(_ paths: [VectorPath], rules: [FillRule] = [],
                          keeping isKept: ([Int]) -> Bool) -> VectorPath {
        BooleanEngine.keyedReporting(paths, rules: rules) { !$0.isEmpty && isKept($0) ? 0 : nil }.paths[0]
            ?? VectorPath()
    }

    /// Pathfinder Trim: the visible part of every path, with paths stacked back (index 0) to front.
    ///
    /// Returns one path per input, in input order; a path hidden entirely by those in front of it comes back
    /// empty. Touching visible parts of one input stay one path; separate parts become further subpaths.
    static func trimmed(_ paths: [VectorPath], rules: [FillRule] = []) -> [VectorPath] {
        let parts = BooleanEngine.keyedReporting(paths, rules: rules) { $0.last }.paths
        return paths.indices.map { parts[$0] ?? VectorPath() }
    }

    /// Pathfinder Merge: trims the paths (index 0 at the back) and unites the visible parts of paths that share
    /// a group (typically paths with the same fill).
    ///
    /// `groups[i]` is the group of `paths[i]`. Returns the merged area of every group that has any visible part.
    static func merged(_ paths: [VectorPath], rules: [FillRule] = [], groups: [Int]) -> [Int: VectorPath] {
        BooleanEngine.keyedReporting(paths, rules: rules) { covered in
            covered.last.map { $0 < groups.count ? groups[$0] : $0 }
        }.paths
    }

    /// Pathfinder Crop: the frontmost path (the last) crops everything behind it, which is trimmed first.
    ///
    /// Returns one path per input except the frontmost, in input order: the part of that path that is visible
    /// and inside the frontmost path. Paths cropped away entirely come back empty.
    static func cropped(_ paths: [VectorPath], rules: [FillRule] = []) -> [VectorPath] {
        guard paths.count > 1 else { return [] }
        let front = paths.count - 1
        let parts = BooleanEngine.keyedReporting(paths, rules: rules) { covered in
            covered.last == front && covered.count > 1 ? covered[covered.count - 2] : nil
        }.paths
        return (0..<front).map { parts[$0] ?? VectorPath() }
    }

    /// Pathfinder Minus Back: the frontmost path (the last) minus every path behind it.
    static func minusBack(_ paths: [VectorPath], rules: [FillRule] = []) -> VectorPath {
        guard let front = paths.indices.last else { return VectorPath() }
        return BooleanEngine.keyedReporting(paths, rules: rules) { $0 == [front] ? 0 : nil }.paths[0] ?? VectorPath()
    }

    /// Knife: splits this filled path along `cut` into separate pieces.
    ///
    /// `cut` is a cutting line, not an area: open subpaths stay open, closed ones cut along their whole loop.
    /// A cut divides the shape only where it crosses it from edge to edge (or closes a loop inside it); a cut
    /// that stops inside the shape leaves it whole there. Each piece is closed contours to fill with the
    /// non-zero rule, holes included. Pieces are ordered top to bottom, then left to right. A path the cut does
    /// not divide comes back as one piece.
    func sliced(by cut: VectorPath, rule: FillRule = .nonZero) -> [VectorPath] {
        BooleanEngine.sliceReporting(self, rule: rule, by: cut).pieces
    }

    /// Eraser: removes the area a round brush of diameter `width` sweeps along `path` from this filled path.
    func erased(along path: VectorPath, width: Double, rule: FillRule = .nonZero) -> VectorPath {
        guard width > 0, !path.isEmpty else { return normalized(rule: rule) }
        let brush = path.stroked(StrokeGeometry(width: width, cap: .round, join: .round))
        return BooleanEngine.combine(self, rule, brush, .nonZero, .difference)
    }
}

extension BooleanEngine {
    /// The area of every key, falling back to CoreGraphics when the engine's result fails its self-check.
    static func keyedReporting(_ paths: [VectorPath], rules: [FillRule],
                               key: ([Int]) -> Int?) -> (paths: [Int: VectorPath], report: Report) {
        let inputs = paths.enumerated().map { Input(path: $1, operand: $0) }
        switch keyed(inputs, rules: rules, key: key) {
        case .success(let out): return (out, Report())
        case .failure(let failure):
            return (Fallback.keyed(paths, rules: rules, key: key), Report(usedFallback: true, reason: failure.reason))
        }
    }

    static func sliceReporting(_ path: VectorPath, rule: FillRule,
                               by cut: VectorPath) -> (pieces: [VectorPath], report: Report) {
        let inputs = [Input(path: path, operand: 0), Input(path: cut, operand: nil)]
        switch connected(inputs, rules: [rule], keep: { $0 == [0] }) {
        case .success(let regions): return (regions.map(\.path), Report())
        case .failure(let failure):
            let width = max(path.controlBounds.width, path.controlBounds.height) * 1e-5
            return (Fallback.slice(path, rule: rule, by: cut, width: width),
                    Report(usedFallback: true, reason: failure.reason))
        }
    }
}
