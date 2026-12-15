import Foundation
import Testing
import VectaCore
import VectaIO

@Suite struct SVGNumberTests {
    @Test func largeFiniteValueAtZeroPlaces() throws {
        let doc = Document(size: CGSize(width: 1e20, height: 100))
        let svg = try DocumentIO.data(for: doc, format: .svg, options: ExportOptions(precision: 0))
        #expect(String(decoding: svg[0], as: UTF8.self).contains("100000000000000000000"))
    }
}
