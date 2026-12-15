import AppKit
import Testing
import VectaCore
import VectaIO
import VectaTools
@testable import VectaUI

@MainActor @Suite(.serialized)
struct SVGExportSafetyTests {
    private func fixture() -> (Document, Node, Node) {
        var doc = Document(size: CGSize(width: 200, height: 150))
        let art = Node.path(.rect(CGRect(x: 0, y: 0, width: 120, height: 100)),
                            appearance: Appearance(fill: .solid(.black)), name: "Art")
        let mask = Node.path(.rect(CGRect(x: 15, y: 15, width: 65, height: 65)),
                             appearance: Appearance(fill: .solid(.white)), name: "Mask")
        doc.layers[0].children = [Node.group([art, mask], name: "Clip", isClipGroup: true)]
        return (doc, art, mask)
    }

    @Test func scopedSVG() throws {
        var doc = Document(size: CGSize(width: 120, height: 100))
        let first = Node.path(.rect(CGRect(x: 10, y: 10, width: 50, height: 50)), name: "Public")
        let other = Node(content: .text(TextContent("OTHERBOARD", style: CharacterStyle(size: 12), at: CGPoint(x: 410, y: 50))),
                         appearance: Appearance(fill: .solid(.black)))
        doc.artboards.append(Artboard(name: "Work", frame: CGRect(x: 400, y: 0, width: 140, height: 100)))
        doc.layers[0].children = [.group([first, other])]
        doc.layers.append(Layer(name: "Private notes", children: [.group([.path(.rect(CGRect(x: 415, y: 5, width: 10, height: 10)))])]))
        let data = try DocumentIO.data(for: doc, format: .svg, options: ExportOptions(scope: .artboards([0])))[0]
        let svg = String(decoding: data, as: UTF8.self)
        let back = try DocumentIO.read(data, format: .svg).document
        #expect(back.layers[0].children.count == 1)
        #expect(svg.contains("Public"))
        #expect(!svg.contains("OTHERBOARD"))
        #expect(!svg.contains("Private notes"))
        let second = try DocumentIO.data(for: doc, format: .svg, options: ExportOptions(scope: .artboards([1])))[0]
        let secondSVG = String(decoding: second, as: UTF8.self)
        #expect(secondSVG.contains("OTHERBOARD") && !secondSVG.contains("Public"))
        let selected = try DocumentIO.data(for: doc, format: .svg, options: ExportOptions(scope: .selection([first.id])))[0]
        #expect(!String(decoding: selected, as: UTF8.self).contains("OTHERBOARD"))
    }

    @Test func selectionSVG() throws {
        let (initial, art, _) = fixture()
        var doc = initial
        doc.layers[0].children[0].opacity = 0.4
        doc.layers[0].children[0].withChildren {
            $0.insert(.path(.rect(CGRect(x: 5, y: 5, width: 50, height: 50)), name: "Unselected"), at: 1)
        }
        var settings = ExportDialogSettings()
        settings.scope = .selection
        let opts = try #require(settings.options(in: doc, selection: Selection(nodes: [art.id]), format: .svg))
        let svg = String(decoding: try DocumentIO.data(for: doc, format: .svg, options: opts)[0], as: UTF8.self)
        let control = String(decoding: try DocumentIO.data(for: doc, format: .svg)[0], as: UTF8.self)
        #expect(control.contains("clip-path=") && control.contains("opacity=\"0.4\""))
        #expect(svg.contains("clip-path="))
        #expect(!svg.contains("Unselected") && svg.contains("Art"))
        #expect(svg.contains("opacity=\"0.4\""))
    }

    @Test(arguments: [0, 3, 8, 12]) func decimalPlaces(_ places: Int) throws {
        var doc = Document(size: CGSize(width: 100, height: 100))
        var obj = Node.path(.rect(CGRect(x: 1.123456789123, y: 10, width: 50, height: 50)), name: "Quarter")
        obj.opacity = 0.25
        doc.layers[0].children = [obj]
        do {
            var settings = ExportDialogSettings()
            settings.precision = places
            let opts = try #require(settings.options(in: doc, selection: .empty, format: .svg))
            let svg = String(decoding: try DocumentIO.data(for: doc, format: .svg, options: opts)[0], as: UTF8.self)
            #expect(svg.contains("opacity=\"0.25\""))
            if places == 12 { #expect(svg.contains("1.123456789123")) }
        }
    }

    @Test func fractionalPaintSurvivesWholePointExport() throws {
        var doc = Document(size: CGSize(width: 100, height: 100))
        let gradient = Gradient(stops: [.init(offset: 0, color: .black),
                                        .init(offset: 0.375, color: .black.withAlpha(0.25)),
                                        .init(offset: 1, color: .white)], start: .zero, end: CGPoint(x: 40, y: 0))
        let node = Node.path(.rect(CGRect(x: 10, y: 10, width: 40, height: 40)),
                             appearance: Appearance(fills: [Fill(.gradient(gradient), opacity: 0.5)],
                                                    strokes: [Stroke(.solid(.black), width: 0.25)]))
        doc.layers[0].children = [node]
        let data = try DocumentIO.data(for: doc, format: .svg, options: ExportOptions(precision: 0))[0]
        let svg = String(decoding: data, as: UTF8.self)
        #expect(svg.contains(#"offset="0.375""#))
        #expect(svg.contains(#"stop-opacity="0.25""#))
        #expect(svg.contains(#"fill-opacity="0.5""#))
        #expect(svg.contains(#"stroke-width="0.25""#))
    }

    @Test func gradientOnRotatedShape() throws {
        let gradient = Gradient(stops: [.init(offset: 0, color: .black), .init(offset: 1, color: .white)],
                                start: CGPoint(x: 50, y: 100), end: CGPoint(x: 150, y: 100))
        let frame = CGRect(x: 50, y: 70, width: 100, height: 60)
        for angle: Double in [0, 90] {
            var doc = Document(size: CGSize(width: 200, height: 200))
            let node = Node.shape(.rectangle(frame: frame, cornerRadii: [0, 0, 0, 0], rotation: 0),
                                  appearance: Appearance(fill: .gradient(gradient)))
            doc.layers[0].children = [node]
            let session = ShellTestSupport.session(doc)
            session.selection.set([node.id])
            if angle != 0 { try #require(session.run(.rotate(degrees: angle, pivot: nil, copy: false))) }
            let original = try #require(session.document.node(node.id))
            for format in [DocumentFormat.vecta, .svg] {
                let bytes = try DocumentIO.data(for: session.document, format: format)[0]
                let reopened = try DocumentIO.read(bytes, format: format).document.layers[0].children[0]
                guard case .gradient(let a) = original.appearance.fill?.paint,
                      case .gradient(let b) = reopened.appearance.fill?.paint else {
                    Issue.record("Gradient missing"); continue
                }
                #expect(hypot(a.start.x-b.start.x, a.start.y-b.start.y) < 0.001)
                #expect(hypot(a.end.x-b.end.x, a.end.y-b.end.y) < 0.001)
            }
        }
    }

    @Test func profileRoundTrip() throws {
        for profile in [ColorProfile.sRGB, .displayP3, ColorProfile(.adobeRGB)] {
            var doc = Document(size: CGSize(width: 100, height: 100))
            doc.colorSettings.rgbProfile = profile
            let color = RGBAColor(hex: 0xB27258)
            doc.layers[0].children = [Node.path(.rect(CGRect(x: 0, y: 0, width: 80, height: 80)),
                                                appearance: Appearance(fill: .solid(color)))]
            for format in [DocumentFormat.vecta, .svg] {
                let bytes = try DocumentIO.data(for: doc, format: format)[0]
                let result = try DocumentIO.read(bytes, format: format)
                let roundTrip = try result.document.convertedToRGBProfile(.sRGB)
                let source = try doc.convertedToRGBProfile(.sRGB)
                let back = try #require(roundTrip.layers[0].children[0].appearance.fill?.paint.solidColor)
                let target = try #require(source.layers[0].children[0].appearance.fill?.paint.solidColor)
                #expect(result.document.colorSettings.rgbProfile == profile)
                #expect(max(abs(target.r-back.r),abs(target.g-back.g),abs(target.b-back.b)) < 2.0/255)
            }
        }
    }
}
