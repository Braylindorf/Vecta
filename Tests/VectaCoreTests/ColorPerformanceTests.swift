import Foundation
import Testing
import VectaCore

/// Times one-million-colour batches. Meaningful numbers come from a release build:
/// `swift test -c release --filter ColorPerformanceTests`.
@Suite struct ColorPerformanceTests {
    @Test func convertsOneMillionColoursInABatch() throws {
        let engine = try ColorFixtures.engine()
        let count = 1_000_000
        var rgb = [Float](repeating: 0, count: count * 3)
        for i in 0..<count {
            rgb[i * 3] = Float(i % 256) / 255; rgb[i * 3 + 1] = Float((i / 256) % 256) / 255; rgb[i * 3 + 2] = Float(i / 65536) / 15
        }
        let clock = ContinuousClock()
        var inks: [Float] = []
        let separate = try clock.measure { inks = try engine.separationConversion.convert(rgb) }
        var back: [Float] = []
        let preview = try clock.measure { back = try engine.previewConversion.convert(inks) }
        #expect(inks.count == count * 4 && back.count == count * 3)

        let colors = (0..<count).map { RGBAColor(r: Double(rgb[$0 * 3]), g: Double(rgb[$0 * 3 + 1]), b: Double(rgb[$0 * 3 + 2])) }
        var separated: [RGBAColor] = []
        let endToEnd = try clock.measure { separated = try engine.separated(colors) }
        #expect(separated.count == count && separated.allSatisfy { $0.inks != nil })
        // Spot check that the batch agrees with single conversions.
        for i in stride(from: 0, to: count, by: 99_991) { #expect(try engine.separated(colors[i]) == separated[i]) }

        print("""
        One million colours, Generic CMYK, relative colorimetric with BPC:
          RGB → CMYK floats: \(separate)
          CMYK → RGB floats: \(preview)
          RGBAColor separate + preview (engine.separated): \(endToEnd)
        """)
        #if !DEBUG
        #expect(separate < .seconds(5) && preview < .seconds(5))
        #endif
    }
}
