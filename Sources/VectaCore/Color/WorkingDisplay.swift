import CoreGraphics
import PrismColorApple
import PrismColorCore
import Synchronization

/// How interface code paints a working-space RGB colour or image so that it agrees with the canvas.
///
/// A profile whose own CoreGraphics tag draws as the engine does (`taggedPresentation`) has no managed display:
/// its colours are tagged with the working space. Any other profile goes through the engine's working RGB →
/// Display P3 conversion and comes back as extended linear Display P3, as the canvas presents it, so values
/// outside Display P3 survive.
package final class WorkingDisplay: Sendable {
    package let conversion: ColorConversion
    private let reference: ICCConversion?
    private let linear: CGColorSpace
    private let colors = Mutex<[SIMD3<Double>: SIMD3<Double>]>([:])
    private static let colorLimit = 4096
    private static let built = Atomic<Int>(0), converted = Atomic<Int>(0)
    /// Displays built and single colours converted since launch, for tests that check the common case is free.
    package static var builds: Int { built.load(ordering: .relaxed) }
    package static var conversions: Int { converted.load(ordering: .relaxed) }

    init(profile: ResolvedProfile) throws {
        guard let linear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) else {
            throw ColorEngineError.invalidProfile(reason: "extended linear Display P3 is unavailable.")
        }
        self.linear = linear
        conversion = try profile.displayConversion()
        if case .owned(let policy) = conversion.route {
            reference = try ICCConversion(from: conversion.source.profile, to: conversion.destination.profile,
                                          intent: .relativeColorimetric, policy: policy, compensateBlack: true)
        } else {
            reference = nil
        }
        Self.built.add(1, ordering: .relaxed)
    }

    /// The colour in extended linear Display P3, cached per colour.
    package func color(_ color: RGBAColor) -> CGColor? {
        let key = SIMD3(color.r, color.g, color.b)
        let rgb: SIMD3<Double>
        if let hit = colors.withLock({ $0[key] }) {
            rgb = hit
        } else {
            guard let made = try? linearRGB(key) else { return nil }
            Self.converted.add(1, ordering: .relaxed)
            colors.withLock { cache in
                if cache.count >= Self.colorLimit { cache.removeAll(keepingCapacity: true) }
                cache[key] = made
            }
            rgb = made
        }
        return CGColor(colorSpace: linear, components: [rgb.x, rgb.y, rgb.z, color.a])
    }

    /// One encoded working RGB value in extended linear Display P3, evaluated as the canvas evaluates it.
    package func linearRGB(_ rgb: SIMD3<Double>) throws -> SIMD3<Double> {
        if let reference { return try reference.linearRGB(SIMD4(rgb, 0)) }
        let encoded = try conversion.convert([Float(rgb.x), Float(rgb.y), Float(rgb.z)])
        return SIMD3(encoded.map { Self.decode(Double($0)) })
    }

    /// A premultiplied working RGB image (tagged with the working space) redrawn in extended linear Display P3.
    /// Costs one conversion per pixel: call it off the main thread for anything larger than a thumbnail.
    package func image(_ image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        guard width > 0, height > 0, width <= 4096, height <= 4096,
              let source = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                     space: image.colorSpace ?? linear,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let output = CGContext(data: nil, width: width, height: height, bitsPerComponent: 32, bytesPerRow: width * 16,
                                     space: linear, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                        | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let input = source.data, let pixels = output.data else { return nil }
        source.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = input.bindMemory(to: UInt8.self, capacity: width * height * 4)
        let floats = pixels.bindMemory(to: Float.self, capacity: width * height * 4)
        var straight = [Float](repeating: 0, count: width * height * 3)
        for i in 0..<width * height {
            let a = Float(bytes[i * 4 + 3])
            guard a > 0 else { continue }
            for c in 0..<3 { straight[i * 3 + c] = min(Float(bytes[i * 4 + c]) / a, 1) }
        }
        do {
            if let reference {
                for i in 0..<width * height where bytes[i * 4 + 3] > 0 {
                    let rgb = try reference.linearRGB(SIMD4(Double(straight[i * 3]), Double(straight[i * 3 + 1]),
                                                            Double(straight[i * 3 + 2]), 0))
                    let a = Float(bytes[i * 4 + 3]) / 255
                    floats[i * 4] = Float(rgb.x) * a; floats[i * 4 + 1] = Float(rgb.y) * a
                    floats[i * 4 + 2] = Float(rgb.z) * a; floats[i * 4 + 3] = a
                }
            } else {
                let encoded = try conversion.convert(straight)
                for i in 0..<width * height where bytes[i * 4 + 3] > 0 {
                    let a = Float(bytes[i * 4 + 3]) / 255
                    for c in 0..<3 { floats[i * 4 + c] = Float(Self.decode(Double(encoded[i * 3 + c]))) * a }
                    floats[i * 4 + 3] = a
                }
            }
        } catch {
            return nil
        }
        return output.makeImage()
    }

    /// Display P3 shares the sRGB transfer curve; the sign carries values outside the gamut.
    private static func decode(_ v: Double) -> Double {
        let u = abs(v)
        return copysign(u <= 0.04045 ? u / 12.92 : pow((u + 0.055) / 1.055, 2.4), v)
    }
}

extension ResolvedProfile {
    private static let displays = Mutex<[ObjectIdentifier: (ResolvedProfile, WorkingDisplay?)]>([:])

    /// The engine display for a working space the system cannot draw from its own tag, or nil when the tag is
    /// equivalent (or the conversion cannot be built, which leaves the tagged colour as the best available).
    package var managedDisplay: WorkingDisplay? {
        guard !taggedPresentation.equivalent else { return nil }
        let key = ObjectIdentifier(self)
        if let hit = Self.displays.withLock({ $0[key] }) { return hit.1 }
        let made = try? WorkingDisplay(profile: self)
        return Self.displays.withLock { cache in
            if let raced = cache[key] { return raced.1 }
            if cache.count >= 24 { cache.removeAll() }
            cache[key] = (self, made)
            return made
        }
    }

    /// What the interface paints for a working-space colour: the colour tagged with this profile when the tag is
    /// equivalent, otherwise the engine's extended linear Display P3 rendition. Numbers stay in the working space.
    package func displayColor(_ color: RGBAColor) -> CGColor? {
        if let managed = managedDisplay, let converted = managed.color(color) { return converted }
        return CGColor(colorSpace: colorSpace, components: [color.r, color.g, color.b, color.a])
    }
}
