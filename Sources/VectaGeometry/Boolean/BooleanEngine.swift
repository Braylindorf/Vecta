// Boolean and planar-subdivision kernels behind the public API in PathOperations.swift and BooleanAPI.swift.
//
// Every operation builds one arrangement of all its inputs (BooleanArrangement.swift), labels its faces from
// the windings of the inputs, reads the labelled areas back as closed contours made of the original curves
// (BooleanExtraction.swift), and checks the result against the inputs (BooleanValidation.swift). A result that
// fails the check is replaced by CoreGraphics' answer (BooleanFallback.swift).
import CoreGraphics
import Foundation

enum BooleanEngine {
    /// How a result was produced, for tests and diagnostics.
    struct Report: Sendable {
        var usedFallback = false
        /// Why the engine's own result was rejected.
        var reason: String?
    }

    // MARK: Entry points

    static func combine(_ a: VectorPath, _ ruleA: FillRule, _ b: VectorPath, _ ruleB: FillRule,
                        _ operation: BooleanOperation) -> VectorPath {
        combineReporting(a, ruleA, b, ruleB, operation).path
    }

    static func normalize(_ path: VectorPath, rule: FillRule) -> VectorPath {
        normalizeReporting(path, rule: rule).path
    }

    static func regions(of paths: [VectorPath], rules: [FillRule]) -> [PlanarRegion] {
        regionsReporting(of: paths, rules: rules).regions
    }

    // MARK: Reporting variants

    static func combineReporting(_ a: VectorPath, _ ruleA: FillRule, _ b: VectorPath, _ ruleB: FillRule,
                                 _ operation: BooleanOperation) -> (path: VectorPath, report: Report) {
        let keep: ([Int]) -> Int? = { covered in
            let inA = covered.contains(0), inB = covered.contains(1)
            let kept = switch operation {
            case .union: inA || inB
            case .intersection: inA && inB
            case .difference: inA && !inB
            case .exclusion: inA != inB
            }
            return kept ? 0 : nil
        }
        switch keyed([Input(path: a, operand: 0), Input(path: b, operand: 1)], rules: [ruleA, ruleB], key: keep) {
        case .success(let paths): return (paths[0] ?? VectorPath(), Report())
        case .failure(let failure):
            return (Fallback.combine(a, ruleA, b, ruleB, operation), Report(usedFallback: true, reason: failure.reason))
        }
    }

    static func normalizeReporting(_ path: VectorPath, rule: FillRule) -> (path: VectorPath, report: Report) {
        switch keyed([Input(path: path, operand: 0)], rules: [rule], key: { $0.isEmpty ? nil : 0 }) {
        case .success(let paths): return (paths[0] ?? VectorPath(), Report())
        case .failure(let failure):
            return (Fallback.normalize(path, rule: rule), Report(usedFallback: true, reason: failure.reason))
        }
    }

    static func regionsReporting(of paths: [VectorPath], rules: [FillRule]) -> (regions: [PlanarRegion], report: Report) {
        let inputs = paths.enumerated().map { Input(path: $1, operand: $0) }
        switch connected(inputs, rules: rules, keep: { !$0.isEmpty }) {
        case .success(let regions): return (regions, Report())
        case .failure(let failure):
            return (Fallback.regions(of: paths, rules: rules), Report(usedFallback: true, reason: failure.reason))
        }
    }

    // MARK: Evaluation

    struct Failure: Error {
        var reason: String
    }

    /// The area of every key: each face goes to the key its covering inputs map to (nil: no key).
    static func keyed(_ inputs: [Input], rules: [FillRule], key: ([Int]) -> Int?) -> Result<[Int: VectorPath], Failure> {
        let arrangement = Arrangement(inputs)
        if let reason = arrangement.failure { return .failure(Failure(reason: reason)) }
        let coverage = arrangement.coverage(rules: rules)
        var memo: [[Int]: Int] = [:]
        let labels = coverage.map { covered -> Int in
            if let k = memo[covered] { return k }
            let k = key(covered) ?? -1
            memo[covered] = k
            return k
        }
        guard let paths = arrangement.paths(labels: labels) else {
            return .failure(Failure(reason: "a boundary did not close"))
        }
        let outputs = paths.sorted { $0.key < $1.key }.map { (path: $0.value, key: $0.key) }
        guard validate(arrangement, rules: rules, outputs: outputs, expected: key) else {
            return .failure(Failure(reason: "result disagrees with the inputs"))
        }
        return .success(paths)
    }

    /// The connected areas kept by `keep`, each with the inputs covering it. Areas split by a cutting input or
    /// covered by different inputs are separate, as are areas that only touch at a point.
    static func connected(_ inputs: [Input], rules: [FillRule], keep: ([Int]) -> Bool) -> Result<[PlanarRegion], Failure> {
        let arrangement = Arrangement(inputs)
        if let reason = arrangement.failure { return .failure(Failure(reason: reason)) }
        let coverage = arrangement.coverage(rules: rules).map { keep($0) ? $0 : [] }
        let labels = arrangement.connectedLabels(coverage: coverage)
        guard let paths = arrangement.paths(labels: labels) else {
            return .failure(Failure(reason: "a boundary did not close"))
        }
        var sets: [[Int]: Int] = [:]
        var regions: [PlanarRegion] = []
        var outputs: [(path: VectorPath, key: Int)] = []
        for (label, path) in paths {
            let sources = coverage[label]
            let id = sets[sources] ?? sets.count
            sets[sources] = id
            regions.append(PlanarRegion(path: path, sources: sources))
            outputs.append((path, id))
        }
        let ok = validate(arrangement, rules: rules, outputs: outputs) { covered in
            guard keep(covered) else { return nil }
            return sets[covered] ?? -1
        }
        guard ok else { return .failure(Failure(reason: "result disagrees with the inputs")) }
        return .success(regions.sorted(by: regionOrder))
    }

    /// Orders regions by their sources, then top to bottom and left to right.
    private static func regionOrder(_ a: PlanarRegion, _ b: PlanarRegion) -> Bool {
        if a.sources != b.sources { return a.sources.lexicographicallyPrecedes(b.sources) }
        let pa = a.path.subpaths.first?.anchors.first?.point ?? .zero
        let pb = b.path.subpaths.first?.anchors.first?.point ?? .zero
        return (pa.y, pa.x) < (pb.y, pb.x)
    }
}
