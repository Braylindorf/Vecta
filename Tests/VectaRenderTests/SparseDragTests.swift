import CoreGraphics
import Foundation
import Testing
import VectaCore
@testable import VectaRender

@MainActor @Suite(.enabled(if: MetalTestSupport.context != nil, "needs a Metal device"))
struct SparseDragTests {
    private let translation = CGAffineTransform(translationX: 13, y: 8)

    @Test func sparseChangesOnlyRebuildEditedPaths() throws {
        let builder = MetalSceneUpdateTests.Builder(context: try #require(MetalTestSupport.context))
        var doc = MetalBenchmarkTests.document(count: 10_000)
        let initial = builder.build(doc).counts
        let indices = Array(stride(from: 0, to: 10_000, by: 200))
        let live = Dictionary(uniqueKeysWithValues: indices.map { (doc.layers[0].children[$0].id, translation) })
        let start = builder.build(doc, live: live).counts
        #expect(start.patchedSegments == initial.segments)
        #expect(start.visitedNodes == live.count)
        #expect(start.flattened == 0)
        #expect(start.points == initial.points)
        let cancel = builder.build(doc).counts
        #expect(cancel.visitedNodes == 0)
        #expect(cancel.chunks == initial.chunks && cancel.builtChunks == 0)
        #expect(cancel.points == initial.points)
        _ = builder.build(doc, live: live)
        var layer = doc.layers[0]
        for i in indices { layer.children[i].apply(translation) }
        doc.layers[0] = layer
        let end = builder.build(doc).counts
        #expect(end.patchedSegments == initial.segments)
        #expect(end.visitedNodes == live.count)
        #expect(end.flattened <= 2 * live.count)
        #expect(end.reusedChunks > end.builtChunks)
        #expect(end.items == initial.items)
        #expect(builder.build(doc).counts.visitedNodes == 0)
        // A second gesture on a disjoint set must retain the first gesture's baked edits.
        let others = Dictionary(uniqueKeysWithValues: indices.map { (doc.layers[0].children[$0 + 1].id, translation) })
        let next = builder.build(doc, live: others).counts
        #expect(next.visitedNodes == 2 * live.count && next.flattened == 0)
        let cancelled = builder.build(doc).counts
        #expect(cancelled.visitedNodes == live.count && cancelled.points == end.points)
    }

    @Test func compactionRestoresBatchingWithoutWakingAnIdleCanvas() async throws {
        let renderer = try CanvasRenderer()
        var doc = MetalBenchmarkTests.document(count: 12_000)
        let size = CGSize(width: 480, height: 320)
        let view = Viewport.fit(doc.artboardBounds, in: size, padding: 10)
        var frame = CanvasFrame(document: doc, viewport: view, viewSize: size, backingScale: 1)
        _ = try renderer.renderOffscreen(frame, readBack: false)
        let initial = try #require(renderer.sceneCounts?.chunks)
        let indices = Array(stride(from: 0, to: 12_000, by: 150))
        frame.liveTransforms = Dictionary(uniqueKeysWithValues: indices.map { (doc.layers[0].children[$0].id, translation) })
        _ = try renderer.renderOffscreen(frame, readBack: false)
        var layer = doc.layers[0]
        for i in indices { layer.children[i].apply(translation) }
        doc.layers[0] = layer
        frame.liveTransforms = [:]
        frame.document = doc
        _ = try renderer.renderOffscreen(frame, readBack: false)
        let fragmented = try #require(renderer.sceneCounts?.chunks)
        try #require(fragmented >= 256)
        for _ in 0..<12 where renderer.needsAnotherFrame {
            _ = try renderer.renderOffscreen(frame, readBack: false)
        }
        for _ in 0..<500 where renderer.sceneCounts?.chunks == fragmented {
            try await Task.sleep(for: .milliseconds(10))
        }
        let compacted = try #require(renderer.sceneCounts?.chunks)
        #expect(compacted <= initial * 2)
        #expect(try renderer.renderOffscreen(frame, readBack: false).stats.drawCalls == 0)
    }

    @Test(arguments: [false, true])
    func overlappingPathsMatchFreshMetalAndQuartz(proof: Bool) async throws {
        let renderer = try CanvasRenderer()
        let helper = MetalCanvasTests()
        // Initially separated. Each translated path crosses siblings before and after it in paint order.
        let paths = (0..<4096).map { i -> Node in
            let bounds = CGRect(x: (i % 64) * 18, y: (i / 64) * 18, width: 14, height: 14)
            let color = RGBAColor(r: Double(i % 11) / 10, g: Double(i % 7) / 6, b: 0.2)
            return Node.path(.rect(bounds), appearance: Appearance(fill: .solid(color), stroke: Stroke(.solid(.black), width: 1)))
        }
        var doc = MetalSceneUpdateTests.document(paths)
        let size = CGSize(width: 600, height: 320)
        let view = Viewport(zoom: 1, center: CGPoint(x: 350, y: 200))
        var frame = CanvasFrame(document: doc, viewport: view, viewSize: size, backingScale: 1,
                                showsGuides: false, showsArtboardLabels: false)
        frame.proofColors = proof
        func compare(_ phase: String) async throws {
            let actual = try await helper.converged(renderer, frame)
            let fresh = try await helper.converged(try CanvasRenderer(), frame)
            let diff = MetalTestSupport.diff(actual, fresh)
            #expect(diff.max <= 2, "\(phase) \(diff)")
            let reference = MetalTestSupport.diff(actual, helper.quartzCanvas(frame))
            #expect(reference.flatMax <= 3, "\(phase) \(reference)")
        }
        try await compare("before")
        let indices = Array(stride(from: 17, to: 4096, by: 100))
        frame.liveTransforms = Dictionary(uniqueKeysWithValues: indices.map { (doc.layers[0].children[$0].id, translation) })
        try await compare("drag")
        #expect((renderer.sceneCounts?.patchedSegments ?? 0) > 0)
        for i in indices { doc.layers[0].children[i].apply(translation) }
        frame.liveTransforms = [:]
        frame.document = doc
        try await compare("baked")
        #expect((renderer.sceneCounts?.patchedSegments ?? 0) > 0)
    }
}
