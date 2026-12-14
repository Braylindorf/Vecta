import Testing
import VectaCore
@testable import VectaUI

@MainActor @Suite struct ComponentNumericTests {
    @Test func evaluatesExpressionsInDisplayUnits() {
        #expect(FieldExpression.parse("120+8") == 128)
        #expect(FieldExpression.parse("120 - 8 × (2 + 3)") == 80)
        #expect(FieldExpression.parse("−1,5 + +0.5") == -1)
        #expect(FieldExpression.parse("2 in + 6 pc", unit: .length(.points)) == 216)
        #expect(FieldExpression.parse("12mm + 1 cm", unit: .length(.points)) == 22 * MeasurementUnit.millimeters.pointsPerUnit)
        #expect(FieldExpression.parse("32px + 1 pt", unit: .length(.inches)) == 33)
        #expect(FieldExpression.parse("50%", unit: .length(.inches, reference: 240)) == 120)
        #expect(FieldExpression.parse("50% / 2", unit: .percent) == 0.25)
        #expect(FieldExpression.parse("45deg + 90°", unit: .degrees) == 135)
    }

    @Test func rejectsInvalidExpressions() {
        for input in ["", "2 / 0", "10 % words", "1 .. 3", "(10", "8+", "12 kg", "1 2"] {
            #expect(FieldExpression.parse(input, unit: .length(.points)) == nil)
        }
        #expect(FieldExpression.parse("50%", unit: .length(.points)) == nil)
        #expect(FieldExpression.parse("90°", unit: .length(.points)) == nil)
    }

    @Test func reversesGradientStopBiasAlongWithColor() {
        var gradient = VectaCore.Gradient(stops: [
            GradientStop(offset: 0, color: .black, midpoint: 0.2),
            GradientStop(offset: 0.5, color: .white, midpoint: 0.7),
            GradientStop(offset: 1, color: .clear),
        ], start: .zero, end: CGPoint(x: 10, y: 0))
        gradient.reverseStops()
        #expect(gradient.stops.map(\.color) == [.clear, .white, .black])
        #expect(abs(gradient.stops[0].midpoint - 0.3) < 1e-10)
        #expect(gradient.stops[1].midpoint == 0.8)
    }

    @Test func hexSupportsOptionalAlpha() throws {
        let a = try #require(RGBAColor(hexText: "#33669980", alpha: 1))
        #expect(a == RGBAColor(hex: 0x336699, a: 128.0 / 255))
        #expect(RGBAColor(hexText: "336699", alpha: 0.4) == RGBAColor(hex: 0x336699, a: 0.4))
        #expect(RGBAColor(hexText: "33669Z", alpha: 1) == nil)
    }
}
