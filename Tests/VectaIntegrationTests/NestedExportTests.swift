import CoreGraphics
import Foundation
import ImageIO
import Testing
import VectaCore
import VectaIO
@testable import VectaUI

@MainActor @Suite struct NestedExportTests {
    @Test(arguments: [DocumentFormat.png, .pdf, .svg])
    func exportOnWorker(_ format: DocumentFormat) async throws {
        var (doc, node, _) = ShellTestSupport.document()
        node.appearance = Appearance(fill: .solid(.black))
        for _ in 0..<128 { node = Node.group([node]) }
        doc.layers[0].children = [node]
        let session = ShellTestSupport.session(doc)
        let dir = try ShellTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Nested." + format.fileExtension)
        let result = await DocumentActions.exportNow(session, format: format, options: ExportOptions(scope: .artboards([0])), to: url, alerts: false)
        #expect(try result.get().count == 1)
        switch format {
        case .pdf:
            #expect(CGPDFDocument(url as CFURL)?.numberOfPages == 1)
        case .png:
            let image = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            #expect(CGImageSourceCreateImageAtIndex(image, 0, nil) != nil)
        case .svg:
            #expect(try String(contentsOf: url, encoding: .utf8).contains("<svg"))
        default:
            Issue.record("Unexpected format")
        }
    }
}
