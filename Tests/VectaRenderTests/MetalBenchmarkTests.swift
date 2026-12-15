import CoreGraphics
import Darwin
import Foundation
import Testing
import VectaCore
@testable import VectaRender

/// Canvas performance on large documents. Run in release:
/// `VECTA_BENCHMARK=1 swift test -c release --filter MetalBenchmarkTests`
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["VECTA_BENCHMARK"] != nil && MetalTestSupport.context != nil,
                            "set VECTA_BENCHMARK=1 (release build)"))
@MainActor
struct MetalBenchmarkTests {
    func log(_ line: String) { print(line); fflush(stdout) }

    /// A deterministic document of `count` paths (rectangles, ellipses, stars; fill and 1 pt stroke).
    nonisolated static func document(count: Int) -> Document {
        let side = (Double(count) * 1200).squareRoot()   // about 1200 pt² per object
        var doc = Document(size: CGSize(width: side, height: side * 0.75))
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> Double {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Double(seed % 1_000_000) / 1_000_000
        }
        var nodes: [Node] = []
        nodes.reserveCapacity(count)
        for i in 0..<count {
            let x = next() * side, y = next() * side * 0.75, s = 8 + next() * 40
            let fill = RGBAColor(r: next(), g: next(), b: next())
            let appearance = Appearance(fill: .solid(fill), stroke: Stroke(.solid(.black), width: 1))
            let path: VectorPath
            switch i % 3 {
            case 0: path = .rect(CGRect(x: x, y: y, width: s, height: s * 0.7))
            case 1: path = .ellipse(in: CGRect(x: x, y: y, width: s, height: s))
            default: path = .star(center: CGPoint(x: x, y: y), outerRadius: s / 2, innerRadius: s / 4, points: 5)
            }
            nodes.append(.path(path, appearance: appearance))
        }
        doc.layers[0].children = nodes
        return doc
    }

    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    struct Summary {
        var cpu: [Double] = []
        var gpu: [Double] = []
        var draws = 0, triangles = 0, visible = 0
        func line(_ label: String) -> String {
            func p(_ v: [Double], _ q: Double) -> Double { v.isEmpty ? 0 : v.sorted()[min(v.count - 1, Int(Double(v.count) * q))] }
            return String(format: "%@: CPU median %.2f ms (p95 %.2f), GPU median %.2f ms (p95 %.2f), draws %d, triangles %d, visible %d",
                          label, p(cpu, 0.5), p(cpu, 0.95), p(gpu, 0.5), p(gpu, 0.95), draws, triangles, visible)
        }
    }

    func memory(_ count: Int, _ phase: String, _ renderer: CanvasRenderer, baseline: Double) {
        log(String(format: "[%dk] memory after %@: footprint +%.0f MB; Metal allocated %.0f MB (geometry heaps %.0f MB, pooled textures %.0f MB); CPU geometry cache %.0f MB; %d scene caches",
                     count / 1000, phase, Self.footprintMB() - baseline, Double(renderer.metalAllocatedBytes) / 1_048_576,
                     Double(renderer.geometryHeapBytes) / 1_048_576, Double(renderer.pooledTextureBytes) / 1_048_576,
                     Double(renderer.cpuGeometryBytes) / 1_048_576, renderer.cachedBuckets) + " (" + renderer.bucketState + ")")
    }

    func run(count: Int) async throws {
        let doc = Self.document(count: count)
        let view = CGSize(width: 1440, height: 900)
        let renderer = try CanvasRenderer()
        let fit = Viewport.fit(doc.artboardBounds, in: view, padding: 20)
        var frame = CanvasFrame(document: doc, viewport: fit, viewSize: view, backingScale: 2)
        let baseline = Self.footprintMB()

        var t0 = CFAbsoluteTimeGetCurrent()
        _ = try renderer.renderOffscreen(frame, readBack: false)
        let firstFrame = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        let counts = renderer.sceneCounts
        log(String(format: "[%dk] first frame (build + flatten %d shapes) %.0f ms; scene build %.0f ms, %d chunks, %d points, %.1f MB GPU geometry",
                     count / 1000, counts?.flattened ?? 0, firstFrame, counts?.buildMilliseconds ?? 0, counts?.chunks ?? 0,
                     counts?.points ?? 0, Double(counts?.gpuBytes ?? 0) / 1_048_576))
        memory(count, "first frame", renderer, baseline: baseline)

        if ProcessInfo.processInfo.environment["VECTA_BENCHMARK_PROOF"] == "1" {
            let scene = renderer.sceneIdentity
            frame.proofColors = true
            let start = CFAbsoluteTimeGetCurrent()
            _ = try renderer.renderOffscreen(frame, readBack: false)
            log(String(format: "[%dk] cold proof toggle %.2f ms", count/1000, (CFAbsoluteTimeGetCurrent()-start)*1000))
            #expect(scene == renderer.sceneIdentity)
        }

        // Pan: the whole document stays in view (the worst case for drawing).
        var pan = Summary()
        for i in 0..<120 {
            frame.viewport.pan(by: CGPoint(x: i % 40 < 20 ? 6 : -6, y: 3))
            let (_, s) = try renderer.renderOffscreen(frame, readBack: false)
            pan.cpu.append(s.cpuMilliseconds); pan.gpu.append(renderer.lastGPUMilliseconds)
            pan.draws = s.drawCalls; pan.triangles = s.triangles; pan.visible = s.visibleNodes
        }
        log("[\(count / 1000)k] " + pan.line("pan, all visible"))

        // Zoom within one scale bucket around the fit zoom.
        var zoom = Summary()
        let anchor = CGPoint(x: view.width / 2, y: view.height / 2)
        for i in 0..<120 {
            frame.viewport.zoom(to: fit.zoom * (1 + 0.3 * sin(Double(i) / 10)), anchor: anchor, viewSize: view)
            let (_, s) = try renderer.renderOffscreen(frame, readBack: false)
            zoom.cpu.append(s.cpuMilliseconds); zoom.gpu.append(renderer.lastGPUMilliseconds)
            zoom.draws = max(zoom.draws, s.drawCalls); zoom.triangles = max(zoom.triangles, s.triangles); zoom.visible = s.visibleNodes
        }
        log("[\(count / 1000)k] " + zoom.line("zoom within a bucket"))

        // Zoomed in 8×: culling keeps the cost to what is on screen; the deeper bucket re-flattens in the background.
        frame.viewport = Viewport(zoom: fit.zoom * 8, center: fit.center)
        t0 = CFAbsoluteTimeGetCurrent()
        _ = try renderer.renderOffscreen(frame, readBack: false)
        let switchFrame = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        t0 = CFAbsoluteTimeGetCurrent()
        while renderer.isBuildingInBackground || renderer.needsAnotherFrame {
            try await Task.sleep(for: .milliseconds(2))
            _ = try renderer.renderOffscreen(frame, readBack: false)
        }
        let refine = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        log(String(format: "[%dk] zoom 8× frame %.1f ms while re-flattening in the background (ready after %.0f ms)", count / 1000, switchFrame, refine))
        var deep = Summary()
        for i in 0..<60 {
            frame.viewport.pan(by: CGPoint(x: i % 20 < 10 ? 25 : -25, y: 10))
            let (_, s) = try renderer.renderOffscreen(frame, readBack: false)
            deep.cpu.append(s.cpuMilliseconds); deep.gpu.append(renderer.lastGPUMilliseconds)
            deep.draws = s.drawCalls; deep.triangles = s.triangles; deep.visible = s.visibleNodes
        }
        log("[\(count / 1000)k] " + deep.line("pan at 8×"))
        memory(count, "zoom 8×", renderer, baseline: baseline)

        // Drag a selection of 500 objects with a live transform.
        frame.viewport = fit
        let indices = Array(stride(from: 0, to: count, by: count / 500))
        let selection = indices.map { doc.layers[0].children[$0].id }
        var drag = Summary()
        for i in 0..<60 {
            let t = CGAffineTransform(translationX: Double(i) * 2, y: Double(i))
            frame.liveTransforms = Dictionary(uniqueKeysWithValues: selection.map { ($0, t) })
            let (_, s) = try renderer.renderOffscreen(frame, readBack: false)
            drag.cpu.append(s.cpuMilliseconds); drag.gpu.append(renderer.lastGPUMilliseconds)
            drag.draws = s.drawCalls; drag.triangles = s.triangles; drag.visible = s.visibleNodes
        }
        log("[\(count / 1000)k] " + drag.line("drag 500 objects (live transform)"))
        // Escape can reinstate the original buffers. Measure a committed drag separately below.
        frame.liveTransforms = [:]
        t0 = CFAbsoluteTimeGetCurrent()
        _ = try renderer.renderOffscreen(frame, readBack: false)
        let cancelled = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        let cancellation = try #require(renderer.sceneCounts)
        log(String(format: "[%dk] cancel drag of 500 scattered objects %.1f ms, %.1f ms scene update, %d nodes visited",
                   count / 1000, cancelled, cancellation.buildMilliseconds, cancellation.visitedNodes))
        memory(count, "drag", renderer, baseline: baseline)

        // Edit one object's colour: rebuild from cached geometry, reusing unchanged chunks.
        var edit = Summary()
        var builds: [Double] = [], sceneTimes: [Double] = []
        var edited = doc
        let target = doc.layers[0].children[count / 2].id
        for i in 0..<20 {
            edited.updateNode(target) { $0.appearance.fills = [Fill(.solid(RGBAColor(r: Double(i) / 20, g: 0.5, b: 0.5)))] }
            frame.document = edited
            let (_, s) = try renderer.renderOffscreen(frame, readBack: false)
            edit.cpu.append(s.cpuMilliseconds); edit.gpu.append(renderer.lastGPUMilliseconds)
            edit.draws = s.drawCalls
            builds.append(renderer.sceneCounts?.buildMilliseconds ?? 0)
            sceneTimes.append(renderer.lastSceneMilliseconds)
        }
        let reused = renderer.sceneCounts.map {
            String(format: "%d of %d chunks reused; last build %.2f ms (walk %.2f, geometry %.2f, assemble %.2f), %d of %d segments rebuilt, %d nodes visited",
                   $0.reusedChunks, $0.chunks, $0.buildMilliseconds, $0.traverseMilliseconds, $0.flattenMilliseconds, $0.assembleMilliseconds,
                   $0.rebuiltSegments, $0.segments, $0.visitedNodes)
        } ?? ""
        log("[\(count / 1000)k] " + edit.line("edit one object") + "; " + reused
            + String(format: "; scene update median %.2f ms (%.2f ms with checks)", builds.sorted()[builds.count / 2],
                     sceneTimes.sorted()[sceneTimes.count / 2]))

        // Structural edits: insert an object, delete it again, group ten objects, ungroup them.
        var structural = Summary()
        let layer = edited.layers[0].id
        for i in 0..<20 {
            let index = (i * 7919) % (count - 20)
            switch i % 4 {
            case 0:
                edited.insert([.path(.rect(CGRect(x: Double(i) * 10, y: 10, width: 20, height: 20)), appearance: .standard)], at: .layer(layer, index: index))
            case 1:
                edited.layers[0].children.remove(at: ((i - 1) * 7919) % (count - 20))
            case 2:
                var children = edited.layers[0].children
                children.replaceSubrange(index..<(index + 10), with: [.group(Array(children[index..<(index + 10)]))])
                edited.layers[0].children = children
            default:
                let at = ((i - 1) * 7919) % (count - 20)
                var children = edited.layers[0].children
                children.replaceSubrange(at...at, with: children[at].group?.children ?? [children[at]])
                edited.layers[0].children = children
            }
            frame.document = edited
            let (_, s) = try renderer.renderOffscreen(frame, readBack: false)
            structural.cpu.append(s.cpuMilliseconds); structural.gpu.append(renderer.lastGPUMilliseconds)
            structural.draws = s.drawCalls
        }
        log("[\(count / 1000)k] " + structural.line("structural edit (insert, delete, group, ungroup)"))
        memory(count, "edits", renderer, baseline: baseline)

        // Converge, then measure an unchanged frame.
        while renderer.needsAnotherFrame || renderer.isBuildingInBackground {
            _ = try renderer.renderOffscreen(frame, readBack: false)
            // Background builds report back on the main queue.
            if renderer.isBuildingInBackground { try await Task.sleep(for: .milliseconds(2)) }
        }
        var idle = Summary()
        for _ in 0..<20 {
            let (_, s) = try renderer.renderOffscreen(frame, readBack: false)
            idle.cpu.append(s.cpuMilliseconds); idle.draws = max(idle.draws, s.drawCalls)
        }
        log("[\(count / 1000)k] " + idle.line("unchanged frame"))

        // The loops above never yield to the main queue, so the fit-zoom scene built in the background is only
        // adopted while converging: until then drags and edits ran on the 8× geometry. Edit again now that the
        // canvas draws the view's own scale bucket, as it does in the app.
        var settled = Summary()
        var settledBuilds: [Double] = []
        for i in 0..<20 {
            edited.updateNode(target) { $0.appearance.fills = [Fill(.solid(RGBAColor(r: 0.5, g: Double(i) / 20, b: 0.5)))] }
            frame.document = edited
            let (_, s) = try renderer.renderOffscreen(frame, readBack: false)
            settled.cpu.append(s.cpuMilliseconds); settled.gpu.append(renderer.lastGPUMilliseconds)
            settled.draws = s.drawCalls
            settledBuilds.append(renderer.sceneCounts?.buildMilliseconds ?? 0)
        }
        log("[\(count / 1000)k] " + settled.line("edit one object at the view's bucket")
            + String(format: "; scene update median %.2f ms (%@)", settledBuilds.sorted()[settledBuilds.count / 2], renderer.bucketState))
        log(String(format: "[%dk] memory: footprint +%.0f MB over the document, Metal allocated %.0f MB, CPU geometry cache %.0f MB",
                     count / 1000, Self.footprintMB() - baseline, Double(renderer.gpuBytes) / 1_048_576,
                     Double(renderer.cpuGeometryBytes) / 1_048_576))
        #expect(idle.draws == 0)

        // With fit-zoom geometry warm, measure the first frame containing the baked positions.
        // Compute document edits before the timer so this tracks the renderer through GPU completion.
        frame.document = doc
        _ = try renderer.renderOffscreen(frame, readBack: false)
        let move = CGAffineTransform(translationX: 118, y: 59)
        var moved = doc
        var movedLayer = moved.layers[0]
        for i in indices { movedLayer.children[i].apply(move) }
        moved.layers[0] = movedLayer
        frame.liveTransforms = Dictionary(uniqueKeysWithValues: selection.map { ($0, move) })
        _ = try renderer.renderOffscreen(frame, readBack: false)
        frame.document = moved
        frame.liveTransforms = [:]
        t0 = CFAbsoluteTimeGetCurrent()
        let drop = try renderer.renderOffscreen(frame, readBack: false)
        let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        let visits = try #require(renderer.sceneCounts?.visitedNodes)
        log(String(format: "[%dk] commit drag of 500 scattered objects %.1f ms, %d nodes visited, %d draws",
                   count / 1000, elapsed, visits, drop.stats.drawCalls))
        if count == 100_000 { #expect(visits == selection.count) }
    }

    @Test func tenThousandPaths() async throws { try await run(count: 10_000) }
    @Test func hundredThousandPaths() async throws { try await run(count: 100_000) }
}
