/// SVG import and export codec.
///
/// ## Coordinate and unit mapping
/// SVG user units are CSS pixels (`1 px = 1/96 in`). Following Illustrator's SVG mapping (and
/// `MeasurementUnit.pixels.pointsPerUnit == 1` in Vecta), **1 SVG user unit (1 CSS px) maps to
/// 1 Vecta document point**, so an SVG with `width="100" height="100"` or `viewBox="0 0 100 100"`
/// opens as a `100 × 100 pt` artboard. Physical CSS units (`in`, `cm`, `mm`, `pt`, `pc`, `q`)
/// convert to CSS pixels per CSS Values & Units (`1 in = 96 px`, `1 pt = 4/3 px`, etc.) and then
/// map 1:1 into document points.
import Foundation
import VectaCore

enum SVGCodec {
    static func read(_ data: Data, name: String) throws -> ImportResult {
        try SVGImporter.read(data, name: name)
    }

    /// One SVG file per export region.
    static func write(_ document: Document, options: ExportOptions) throws -> [Data] {
        try SVGExporter.write(document, options: options)
    }
}
