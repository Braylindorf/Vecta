// The safety net: CoreGraphics' boolean kernel, used only when the engine's own result fails its self-check.
// Everything that touches CGPath's boolean functions lives in this file.
import CoreGraphics
import Foundation

extension BooleanEngine {
    enum Fallback {
        static func combine(_ a: VectorPath, _ ruleA: FillRule, _ b: VectorPath, _ ruleB: FillRule,
                            _ operation: BooleanOperation) -> VectorPath {
            let x = a.cgPath.normalized(using: ruleA.cgFillRule), y = b.cgPath.normalized(using: ruleB.cgFillRule)
            let out: CGPath = switch operation {
            case .union: x.union(y)
            case .intersection: x.intersection(y)
            case .difference: x.subtracting(y)
            case .exclusion: x.symmetricDifference(y)
            }
            return VectorPath(cgPath: out)
        }

        static func normalize(_ path: VectorPath, rule: FillRule) -> VectorPath {
            VectorPath(cgPath: path.cgPath.normalized(using: rule.cgFillRule))
        }

        /// The area of each key: every cell of the subdivision goes to the key its covering inputs map to.
        static func keyed(_ paths: [VectorPath], rules: [FillRule], key: ([Int]) -> Int?) -> [Int: VectorPath] {
            var out: [Int: VectorPath] = [:]
            for region in regions(of: paths, rules: rules) {
                guard let k = key(region.sources) else { continue }
                out[k] = out[k].map { combine($0, .nonZero, region.path, .nonZero, .union) } ?? region.path
            }
            return out
        }

        /// The planar subdivision by refining a running list of disjoint regions with each input in turn.
        static func regions(of paths: [VectorPath], rules: [FillRule]) -> [PlanarRegion] {
            var regions: [PlanarRegion] = []
            for (index, path) in paths.enumerated() {
                let shape = normalize(path, rule: index < rules.count ? rules[index] : .nonZero)
                guard !shape.isEmpty else { continue }
                var next: [PlanarRegion] = []
                var remainder = shape
                for region in regions {
                    let inside = combine(region.path, .nonZero, shape, .nonZero, .intersection)
                    let outside = combine(region.path, .nonZero, shape, .nonZero, .difference)
                    if !inside.isEmpty { next.append(PlanarRegion(path: inside, sources: region.sources + [index])) }
                    if !outside.isEmpty { next.append(PlanarRegion(path: outside, sources: region.sources)) }
                    remainder = combine(remainder, .nonZero, region.path, .nonZero, .difference)
                }
                if !remainder.isEmpty { next.append(PlanarRegion(path: remainder, sources: [index])) }
                regions = next
            }
            return regions.flatMap { region in
                region.path.cgPath.componentsSeparated(using: .winding).map {
                    PlanarRegion(path: VectorPath(cgPath: $0), sources: region.sources)
                }
            }
        }

        /// Cuts a filled path along `cut` by removing a hairline band around the cut and separating what is left.
        static func slice(_ path: VectorPath, rule: FillRule, by cut: VectorPath, width: Double) -> [VectorPath] {
            let band = cut.cgPath.copy(strokingWithWidth: width, lineCap: .butt, lineJoin: .miter, miterLimit: 10)
            let rest = path.cgPath.normalized(using: rule.cgFillRule).subtracting(band)
            return rest.componentsSeparated(using: .winding).map { VectorPath(cgPath: $0) }
        }
    }
}
