import CoreGraphics
import Foundation
import Metal
import Testing
import VectaCore
@testable import VectaRender

/// Incremental scene updates: an edit rebuilds only the segments that hold what changed, and the result
/// draws exactly what a fresh build draws.
@Suite(.enabled(if: MetalTestSupport.context != nil, "needs a Metal device"))
@MainActor
struct MetalSceneUpdateTests {
    typealias S = MetalTestSupport

    /// `count` small filled and stroked shapes on a grid, deterministic.
    static func nodes(_ count: Int, seed: UInt64 = 7) -> [Node] {
        var state = seed
        func next() -> Double {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Double(state % 10_000) / 10_000
        }
        return (0..<count).map { i in
            let x = Double(i % 100) * 12, y = Double(i / 100) * 12
            let appearance = Appearance(fill: .solid(RGBAColor(r: next(), g: next(), b: next())), stroke: Stroke(.solid(.black), width: 1))
            let rect = CGRect(x: x + 1, y: y + 1, width: 6 + next() * 8, height: 6 + next() * 8)
            return .path(i % 2 == 0 ? .rect(rect) : .ellipse(in: rect), appearance: appearance)
        }
    }

    static func document(_ nodes: [Node]) -> Document {
        var doc = Document(size: CGSize(width: 1200, height: 1200))
        doc.layers[0].children = nodes
        return doc
    }

    struct Builder {
        let context: MetalContext
        let store = GeometryStore()
        let cache = SceneCache()
        func build(_ doc: Document, live: [NodeID: CGAffineTransform] = [:], hidden: Set<NodeID> = []) -> Scene {
            SceneBuilder.build(SceneRequest(document: doc, bucket: 0, hidden: hidden, live: live, skipSubpixel: true),
                               context: context, store: store, cache: cache)
        }
    }

    @Test func anEditToOneNodeRebuildsOnlyItsSegment() throws {
        let builder = Builder(context: try #require(S.context))
        var doc = Self.document(Self.nodes(10_000))
        let first = builder.build(doc).counts
        #expect(first.segments >= 20_000 / SceneBuilder.segmentItems, "20 000 items in segments of about \(SceneBuilder.segmentItems): \(first)")
        #expect(first.visitedNodes == 10_000)

        // Recolour one object: one segment is rebuilt from cached geometry; its other chunks are reused.
        let target = doc.layers[0].children[5_000].id
        doc.updateNode(target) { $0.appearance.fills = [Fill(.solid(.white))] }
        let recolour = builder.build(doc).counts
        #expect(recolour.rebuiltSegments == 1, "\(recolour)")
        #expect(recolour.visitedNodes <= SceneBuilder.segmentItems, "\(recolour)")
        // Geometry is cached by revision: only the edited object's fill and stroke are flattened again.
        #expect(recolour.flattened <= 2, "\(recolour)")
        #expect(recolour.builtChunks <= 2, "\(recolour)")
        #expect(recolour.segments == first.segments)

        // Move it: its geometry is flattened again, nothing else.
        doc.updateNode(target) { $0.apply(CGAffineTransform(translationX: 3, y: 2)) }
        let move = builder.build(doc).counts
        #expect(move.rebuiltSegments == 1 && move.flattened == 2, "\(move)")

        // An unchanged document rebuilds nothing.
        let same = builder.build(doc).counts
        #expect(same.rebuiltSegments == 0 && same.visitedNodes == 0 && same.builtChunks == 0, "\(same)")
    }

    @Test func structuralEditsStayProportionalToWhatChanged() throws {
        let builder = Builder(context: try #require(S.context))
        var doc = Self.document(Self.nodes(10_000))
        let first = builder.build(doc).counts
        let limit = 2 * SceneBuilder.segmentItems

        // Insert one object in the middle.
        doc.insert([.path(.rect(CGRect(x: 600, y: 600, width: 30, height: 30)), appearance: .standard)], at: .layer(doc.layers[0].id, index: 4_321))
        let insert = builder.build(doc).counts
        #expect(insert.rebuiltSegments <= 2 && insert.visitedNodes <= limit, "insert: \(insert)")
        #expect(insert.flattened <= 2, "insert: \(insert)")

        // Delete objects far apart.
        let doomed = [10, 3_000, 9_000].map { doc.layers[0].children[$0].id }
        doc.removeNodes(doomed)
        let delete = builder.build(doc).counts
        #expect(delete.rebuiltSegments <= 3 && delete.visitedNodes <= 3 * limit / 2, "delete: \(delete)")
        #expect(delete.flattened == 0)

        // Bring one object from the back to the front.
        var children = doc.layers[0].children
        children.append(children.removeFirst())
        doc.layers[0].children = children
        let reorder = builder.build(doc).counts
        #expect(reorder.rebuiltSegments <= 3 && reorder.visitedNodes <= limit, "reorder: \(reorder)")

        // Group a run of objects.
        let run = Array(doc.layers[0].children[6_000..<6_010])
        children = doc.layers[0].children
        children.replaceSubrange(6_000..<6_010, with: [.group(run)])
        doc.layers[0].children = children
        let group = builder.build(doc).counts
        #expect(group.rebuiltSegments <= 2 && group.visitedNodes <= limit, "group: \(group)")
        #expect(group.flattened == 0, "grouping reuses every object's geometry")
        #expect(abs(group.segments - first.segments) <= 2, "no fragmentation: \(first.segments) → \(group.segments)")
    }

    @Test func editsInsideALargeGroupRebuildPartOfIt() throws {
        let builder = Builder(context: try #require(S.context))
        var doc = Self.document([.group(Self.nodes(6_000))])
        let first = builder.build(doc).counts
        #expect(first.segments >= 12_000 / SceneBuilder.segmentItems, "\(first)")
        let group = doc.layers[0].children[0].id
        let target = doc.layers[0].children[0].group!.children[4_000].id
        doc.updateNode(target) { $0.appearance.fills = [Fill(.solid(.black))] }
        let edit = builder.build(doc).counts
        #expect(edit.rebuiltSegments == 1 && edit.visitedNodes <= SceneBuilder.segmentItems + 1, "\(edit)")
        // A live transform on the whole group (a drag) rebuilds the group, nothing outside it.
        doc.layers[0].children.append(.path(.rect(CGRect(x: 0, y: 0, width: 5, height: 5)), appearance: .standard))
        _ = builder.build(doc)
        let drag = builder.build(doc, live: [group: CGAffineTransform(translationX: 4, y: 0)]).counts
        #expect(drag.flattened == 0)
        #expect(drag.rebuiltSegments == first.segments, "every segment of the group, and not the new object's: \(drag)")
    }

    /// After a sequence of edits, the incrementally updated canvas draws exactly what a fresh one does.
    @Test func incrementalScenesDrawWhatAFreshBuildDraws() async throws {
        var doc = Self.document(Self.nodes(3_000))
        var inner = Self.nodes(1_200, seed: 99).map { node -> Node in
            var n = node
            n.apply(CGAffineTransform(translationX: 3, y: 600))
            return n
        }
        inner[0].opacity = 0.5
        var clipped = Node.group(inner, isClipGroup: false)
        clipped.opacity = 0.8
        doc.layers[0].children.insert(clipped, at: 1_500)
        doc.layers.append(Layer(name: "Top", children: Self.nodes(200, seed: 3)))
        doc.layers[1].opacity = 0.6
        let viewport = Viewport.fit(doc.artboardBounds, in: CGSize(width: 600, height: 600))
        func frame(_ d: Document, live: [NodeID: CGAffineTransform] = [:], hidden: Set<NodeID> = []) -> CanvasFrame {
            CanvasFrame(document: d, viewport: viewport, viewSize: CGSize(width: 600, height: 600), backingScale: 1,
                        liveTransforms: live, hiddenNodes: hidden, showsGuides: false, showsArtboardLabels: false)
        }
        func settle(_ r: CanvasRenderer, _ f: CanvasFrame) async throws -> CGImage {
            var image: CGImage?
            for _ in 0..<200 {
                if let i = try r.renderOffscreen(f).image { image = i }
                if !r.needsAnotherFrame && !r.isBuildingInBackground { break }
                if r.isBuildingInBackground { try await Task.sleep(for: .milliseconds(5)) }
            }
            return try #require(image)
        }
        let renderer = try CanvasRenderer()
        _ = try await settle(renderer, frame(doc))
        // Recolour, move, insert, delete, regroup, recolour inside the large group, hide and drag.
        let a = doc.layers[0].children[100].id, b = doc.layers[0].children[2_900].id
        doc.updateNode(a) { $0.appearance.fills = [Fill(.solid(RGBAColor(r: 1, g: 0, b: 0)))] }
        _ = try renderer.renderOffscreen(frame(doc))
        doc.updateNode(b) { $0.apply(CGAffineTransform(translationX: -40, y: -30)) }
        _ = try renderer.renderOffscreen(frame(doc))
        doc.insert([.path(.ellipse(in: CGRect(x: 100, y: 100, width: 200, height: 120)), appearance: Appearance(fill: .solid(RGBAColor(r: 0, g: 0.5, b: 1, a: 0.7))))],
                   at: .layer(doc.layers[0].id, index: 700))
        _ = try renderer.renderOffscreen(frame(doc))
        doc.removeNodes([doc.layers[0].children[50].id, doc.layers[0].children[2_000].id])
        _ = try renderer.renderOffscreen(frame(doc))
        var children = doc.layers[0].children
        children.replaceSubrange(300..<320, with: [.group(Array(children[300..<320]))])
        doc.layers[0].children = children
        _ = try renderer.renderOffscreen(frame(doc))
        let groupIndex = doc.layers[0].children.firstIndex { $0.id == clipped.id }!
        let deep = doc.layers[0].children[groupIndex].group!.children[600].id
        doc.updateNode(deep) { $0.appearance.fills = [Fill(.solid(RGBAColor(r: 0, g: 1, b: 0)))] }
        let hidden: Set<NodeID> = [doc.layers[0].children[10].id]
        let live: [NodeID: CGAffineTransform] = [doc.layers[0].children[20].id: CGAffineTransform(translationX: 50, y: 20)]
        _ = try renderer.renderOffscreen(frame(doc, live: live, hidden: hidden))
        _ = try renderer.renderOffscreen(frame(doc, live: live.mapValues { $0.translatedBy(x: 5, y: 0) }, hidden: hidden))
        let final = frame(doc, live: live.mapValues { $0.translatedBy(x: 5, y: 0) }, hidden: hidden)
        let incremental = try await settle(renderer, final)
        let fresh = try await settle(try CanvasRenderer(), final)
        S.dump("incremental", ["incremental": incremental, "fresh": fresh])
        let d = S.diff(incremental, fresh)
        print("incremental vs fresh: \(d)")
        #expect(d.max <= 2, "\(d)")
    }

    @Test func onFrameAvailableFiresOncePerBackgroundBuildAndIdleFramesDrawNothing() async throws {
        let renderer = try CanvasRenderer()
        var calls = 0
        let (framesReady, signal) = AsyncStream<Void>.makeStream()
        renderer.onFrameAvailable = { calls += 1; signal.finish() }
        let doc = Self.document(Self.nodes(300))
        var f = CanvasFrame(document: doc, viewport: Viewport(zoom: 1, center: CGPoint(x: 300, y: 300)), viewSize: CGSize(width: 400, height: 400),
                            backingScale: 1, showsGuides: false, showsArtboardLabels: false)
        repeat { _ = try renderer.renderOffscreen(f) } while renderer.needsAnotherFrame
        #expect(calls == 0, "no background work at the first bucket")
        // Zoom into another scale bucket: the old geometry draws while finer geometry is built.
        f.viewport = Viewport(zoom: 16, center: CGPoint(x: 300, y: 300))
        _ = try renderer.renderOffscreen(f)
        #expect(renderer.isBuildingInBackground)
        // Refinement finishes without waiting on the build: no polling while it runs.
        var frames = 1
        while renderer.needsAnotherFrame { _ = try renderer.renderOffscreen(f); frames += 1 }
        #expect(frames == CanvasRenderer.refinementFrames)
        // finishBuild and the timeout must queue on the same executor. A wall-clock
        // poll can resume after a busy frame ahead of an already queued callback.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { signal.finish() }
        for await _ in framesReady {}
        #expect(calls == 1, "called once when the build finished: \(calls), \(renderer.backgroundBuildsFinished)")
        #expect(!renderer.needsAnotherFrame)
        // The host redraws: the finer scene is adopted and refined, then the canvas goes idle.
        let (_, adopted) = try renderer.renderOffscreen(f)
        #expect(adopted.drawCalls > 0)
        while renderer.needsAnotherFrame { _ = try renderer.renderOffscreen(f) }
        let (image, idle) = try renderer.renderOffscreen(f)
        #expect(image == nil && idle.drawCalls == 0, "an unchanged frame draws nothing")
        try await Task.sleep(for: .milliseconds(50))
        #expect(calls == 1, "no further builds")
        #expect(renderer.backgroundBuildsFinished == 1)
    }
}
