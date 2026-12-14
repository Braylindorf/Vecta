@preconcurrency import ColorSync
import CoreGraphics
import PrismColorApple
import PrismColorCore
import Synchronization

/// Equivalence is measured against the actual layer tag, which may differ for named and embedded ICC bytes.
package struct TaggedProfileProbe: Sendable {
    package let equivalent: Bool
    package let shadowError: Double
    package let fullRangeError: Double
}

extension ResolvedProfile {
    private static let probes = Mutex<[ObjectIdentifier: (ResolvedProfile, TaggedProfileProbe)]>([:])

    package var taggedPresentation: TaggedProfileProbe {
        Self.probes.withLock { cache in
            let key = ObjectIdentifier(self)
            if let hit = cache[key] { return hit.1 }
            let result = probeLayerTag()
            if cache.count >= 24 { cache.removeAll() }
            cache[key] = (self, result)
            return result
        }
    }

    package func displayConversion() throws -> ColorConversion {
        let p3 = try AppleProfile.colorSyncNamed(kColorSyncDisplayP3Profile.takeUnretainedValue())
        return try ColorConversion.make(from: apple, to: p3, options: .init(intent: .relativeColorimetric,
                                            blackPoint: .iso18619, policy: .prismV1))
    }

    private func probeLayerTag() -> TaggedProfileProbe {
        let rejected = TaggedProfileProbe(equivalent: false, shadowError: .infinity, fullRangeError: .infinity)
        let icc = apple.profile
        guard icc.colorModel == .rgb, icc.deviceClass == .display, icc.pcs == "XYZ ",
              icc.issues.isEmpty, icc.colorants.count == 3,
              let curve = icc.toneCurves["rTRC"], icc.toneCurves["gTRC"] == curve, icc.toneCurves["bTRC"] == curve
        else { return rejected }
        if source.standard == nil {
            let allowed: Set<String> = ["rTRC", "gTRC", "bTRC", "rXYZ", "gXYZ", "bXYZ", "wtpt", "desc", "cprt", "chad"]
            guard icc.tagSignatures.isSubset(of: allowed) else { return rejected }
            let srgb = [2.4, 1 / 1.055, 0.055 / 1.055, 1 / 12.92, 0.04045].map { ($0 * 65536).rounded() / 65536 }
            switch curve {
            case .gamma(563.0 / 256): break
            case .parametric(let p) where p.type == 3 && p.parameters == srgb: break
            default: return rejected
            }
        } else if icc.tagSignatures.contains(where: { ["A2B", "B2A", "D2B", "B2D"].contains(String($0.prefix(3))) }) {
            return rejected
        }
        guard let p3 = try? AppleProfile.named(CGColorSpace.displayP3),
              let reference = try? ICCConversion(from: icc, to: p3.profile, intent: .relativeColorimetric,
                                                  policy: .prismV1, compensateBlack: true),
              let linear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) else { return rejected }
        var shadow = 0.0, full = 0.0
        for level in [1.0/4096, 1.0/255, 0.015625, 0.03125, 0.04045, 0.125, 0.25, 0.5, 0.75, 1] {
            for mask in 1...7 {
                let r = mask & 1 == 0 ? 0 : level, g = mask & 2 == 0 ? 0 : level, b = mask & 4 == 0 ? 0 : level
                guard let color = CGColor(colorSpace: colorSpace, components: [r, g, b, 1]),
                      let rgb = color.converted(to: linear, intent: .relativeColorimetric, options: nil)?.components,
                      let expected = try? reference.linearRGB([r, g, b, 0]) else { return rejected }
                for c in 0..<3 {
                    let delta = abs(rgb[c] - expected[c])
                    guard delta.isFinite else { return rejected }
                    if level <= 0.03125 { shadow = max(shadow, delta) }
                    full = max(full, delta)
                }
            }
        }
        return TaggedProfileProbe(equivalent: shadow <= 0.000025 && full <= 0.00025, shadowError: shadow, fullRangeError: full)
    }
}
