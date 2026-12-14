import Foundation
import Testing
import VectaCore
@testable import VectaTools

/// Commands that now go through the geometry engine's public API: Offset Path, Pathfinder and Outline Stroke.
@Suite struct CommandGeometryRoundTwoTests {
    static let red = RGBAColor(hex: 0xE5342B), green = RGBAColor(hex: 0x2FA84F), blue = RGBAColor(hex: 0x2F63C7)

    static func disc(_ center: CGPoint, radius: Double, fill: RGBAColor) -> Node {
        Node.path(.ellipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
                  appearance: Appearance(fills: [Fill(.solid(fill))]))
    }

    @Test func offsetPathOfACircleIsAFourAnchorCircle() throws {
        var doc = Document(size: CGSize(width: 400, height: 400))
        let circle = Self.disc(CGPoint(x: 150, y: 150), radius: 50, fill: Self.red)
        doc.layers[0].children = [circle]
        var selection = Selection(nodes: [circle.id])
        let command = EditCommand.offsetPath(distance: 6, join: .miter, miterLimit: 4)
        #expect(DocumentCommands.perform(command, document: &doc, selection: &selection) == "Offset Path")
        let offset = try #require(doc.node(selection.nodes[0])?.path)
        #expect(offset.anchorCount == 4)
        let bounds = offset.bounds
        #expect(abs(bounds.width - 112) < 0.01 && abs(bounds.height - 112) < 0.01)
    }

    /// Three overlapping circles (a Venn diagram) cross each other at six points; each circle's outline is cut
    /// into four arcs, giving twelve curved edges, each in its circle's colour.
    @Test func pathfinderOutlineOfThreeCirclesGivesTwelveCurvedEdges() throws {
        var doc = Document(size: CGSize(width: 400, height: 400))
        let circles = [Self.disc(CGPoint(x: 150, y: 150), radius: 60, fill: Self.red),
                       Self.disc(CGPoint(x: 220, y: 150), radius: 60, fill: Self.green),
                       Self.disc(CGPoint(x: 185, y: 210), radius: 60, fill: Self.blue)]
        doc.layers[0].children = circles
        var selection = Selection(nodes: circles.map(\.id))
        #expect(DocumentCommands.perform(.pathfinder(.outline), document: &doc, selection: &selection) == "Outline")
        let group = try #require(doc.node(selection.nodes[0]))
        #expect(group.children.count == 12)
        for edge in group.children {
            let path = try #require(edge.path)
            #expect(path.subpaths.count == 1 && !path.subpaths[0].isClosed)
            #expect(path.subpaths[0].segments.allSatisfy { !$0.isLine })
            #expect(edge.appearance.fills.isEmpty && edge.appearance.strokes.count == 1)
        }
        // Every arc lies on its own circle and carries that circle's colour.
        for edge in group.children {
            let mid = try #require(edge.path?.location(atDistance: (edge.path?.length ?? 0) / 2)?.point)
            let owner = try #require(circles.firstIndex { abs(($0.path?.nearestLocation(to: mid)?.distance ?? 1) ) < 1e-6 })
            #expect(edge.appearance.strokes[0].paint == circles[owner].appearance.fills[0].paint)
        }
        let colours = group.children.map { $0.appearance.strokes[0].paint }
        for circle in circles { #expect(colours.filter { $0 == circle.appearance.fills[0].paint }.count == 4) }
    }

    @Test func outlineStrokeKeepsArrowheads() throws {
        var doc = Document(size: CGSize(width: 400, height: 400))
        var stroke = Stroke(.solid(Self.blue), width: 2)
        stroke.endArrow = .triangle
        stroke.startArrow = .circle
        let line = Node.path(.line(from: CGPoint(x: 50, y: 100), to: CGPoint(x: 250, y: 100)),
                             appearance: Appearance(fills: [], strokes: [stroke]))
        doc.layers[0].children = [line]
        var selection = Selection(nodes: [line.id])
        #expect(DocumentCommands.perform(.outlineStroke, document: &doc, selection: &selection) == "Outline Stroke")
        let outlined = try #require(doc.node(selection.nodes[0]))
        let path = try #require(outlined.path)
        #expect(outlined.appearance.fills.first?.paint == .solid(Self.blue))
        // The triangle reaches past the line's end and widens beyond the stroke; the circle covers the start.
        let heads = Arrowheads.paths(for: line.path!, stroke: stroke)
        #expect(heads.count == 2)
        let expected = heads.reduce(line.path!.stroked(stroke.geometry).bounds) { $0.union($1.bounds) }
        #expect(abs(path.bounds.minX - expected.minX) < 1e-6 && abs(path.bounds.maxX - expected.maxX) < 1e-6)
        #expect(abs(path.bounds.height - expected.height) < 1e-6)
        #expect(path.contains(CGPoint(x: 252, y: 100)))
        #expect(path.contains(CGPoint(x: 244, y: 103)))
        // One area, no overlapping contours left from the union.
        #expect(path.subpaths.allSatisfy { $0.isClosed })
    }
}
