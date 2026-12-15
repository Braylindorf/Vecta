// Encodes a built scene for one target: isolated layers first (deepest first, each into a pooled texture with
// its effects), then the target's own multisampled pass. Only per-chunk transforms are computed per frame.
import CoreGraphics
import Foundation
import Metal
import VectaCore

/// Per-frame resources and counts handed back to the caller.
struct EncodeResult {
    var stats = RenderStats()
    /// Pooled textures to recycle once the command buffer completes.
    var textures: [any MTLTexture] = []
}

final class SceneEncoder {
    let context: MetalContext
    let pool: TexturePool
    let images: ImageTextureCache
    /// Keep finished layer textures between frames while their node, transform and position are unchanged.
    var imageProofReady: (@Sendable () -> Void)?
    var cachesLayers = false
    /// Colour and width (device pixels) of outline-mode hairlines.
    var hairlineColor = SIMD4<Float>(0, 0, 0, 1)
    var hairlineWidth: Float = 1

    private struct LayerKey: Equatable {
        var revision: UInt64
        var stamp: Int
        var matrix: [Double]
        var rect: PixelRect
        var samples: [Float]
    }
    private var layerCache: [NodeID: (key: LayerKey, texture: any MTLTexture)] = [:]
    private var layerCacheUsed: Set<NodeID> = []

    init(context: MetalContext, pool: TexturePool, images: ImageTextureCache) {
        self.context = context
        self.pool = pool
        self.images = images
    }

    /// Where and how a scene is drawn.
    struct Target {
        /// Document space → target pixels (jitter included).
        var device: CGAffineTransform
        var width: Int
        var height: Int
        var clear: MTLClearColor
        /// Identifies everything besides node revisions that changes layer contents (scene build options).
        var stamp: Int = 0
        /// Programmable MSAA sample positions for this frame (progressive and export anti-aliasing).
        var samplePositions: [MTLSamplePosition]? = nil
        /// The document's RGB working space: images are decoded into it.
        var space: CGColorSpace
        /// Exact paint variants for this press condition.
        var proof: PaintProof? = nil
    }

    // Frame state
    private var slotDevice: [CGAffineTransform] = []
    private var results: [ObjectIdentifier: (texture: any MTLTexture, rect: PixelRect)] = [:]
    private var output = EncodeResult()
    private var document: Document?
    private var blit: (any MTLBlitCommandEncoder)?
    private var commands: (any MTLCommandBuffer)?
    private var stamp = 0
    private var samplePositions: [MTLSamplePosition]?
    private var space: CGColorSpace?
    private var proof: PaintProof?

    /// Encodes `scene` into `resolve` (single-sampled, `.bgra8Unorm`). `background` draws first in the main
    /// pass (pasteboard and artboards on the canvas).
    func encode(_ scene: Scene, document: Document, slots: [CGAffineTransform], target: Target, resolve: any MTLTexture,
                commands: any MTLCommandBuffer, background: ((any MTLRenderCommandEncoder, inout RenderStats) throws -> Void)? = nil) throws -> EncodeResult {
        slotDevice = slots.map { $0.concatenating(target.device) }
        results.removeAll(keepingCapacity: true)
        output = EncodeResult()
        self.document = document
        self.commands = commands
        stamp = target.stamp
        samplePositions = target.samplePositions
        space = target.space
        proof = target.proof
        layerCacheUsed.removeAll(keepingCapacity: true)
        defer { self.document = nil; self.commands = nil; blit = nil; proof = nil }

        let full = PixelRect(x: 0, y: 0, width: target.width, height: target.height)
        proof?.images.beginFrame()
        defer { proof?.images.endFrame() }
        if !document.assets.isEmpty || (proof != nil && !cachesLayers) {
            var colors = [RGBAColor]()
            let visit = VisiblePaint(matrices: slotDevice)
            visit.visit(scene.root, in: full.cgRect, path: { _ in }, image: { item in
                _ = images.texture(for: item.asset, in: document, space: target.space) {
                    if blit == nil { blit = commands.makeBlitCommandEncoder(); blit?.label = "image mipmaps" }
                    return blit
                }
            }, effect: { colors.append($0) })
            if !colors.isEmpty { try proof?.prepareColors(colors) }
        }
        blit?.endEncoding()
        blit = nil
        try prepareLayers(scene.root.ops, visible: full)

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = try pool.multisampled(width: resolve.width, height: resolve.height, format: .bgra8Unorm)
        pass.colorAttachments[0].resolveTexture = resolve
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = target.clear
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.stencilAttachment.texture = try pool.multisampled(width: resolve.width, height: resolve.height, format: .stencil8)
        pass.stencilAttachment.loadAction = .clear
        pass.stencilAttachment.clearStencil = 0
        pass.stencilAttachment.storeAction = .dontCare
        applySamplePositions(pass)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { throw RenderError.commandFailure("no render encoder") }
        defer { encoder.endEncoding() }
        encoder.label = "artwork"
        bindPaint(encoder)
        if let background { try background(encoder, &output.stats) }
        try encodeOps(scene.root.ops, encoder: encoder, offset: .zero, size: (resolve.width, resolve.height), visible: full.cgRect)

        if cachesLayers {
            for id in layerCache.keys where !layerCacheUsed.contains(id) {
                if let t = layerCache.removeValue(forKey: id)?.texture { output.textures.append(t) }
            }
        }
        commands.addCompletedHandler { [scene] _ in withExtendedLifetime(scene) {} }
        return output
    }

    private func applySamplePositions(_ pass: MTLRenderPassDescriptor) {
        guard let positions = samplePositions else { return }
        pass.setSamplePositions(positions)
    }

    /// Returns cached layer textures to the pool.
    func dropLayerCache() -> [any MTLTexture] {
        let textures = layerCache.values.map(\.texture)
        layerCache.removeAll()
        return textures
    }

    // MARK: Layers

    private func bounds(of op: SceneOp) -> CGRect? {
        switch op {
        case .paths(let chunk, let slot, _): return chunk.bounds.applying(slotDevice[slot])
        case .image(let item, let slot, _): return item.bounds.applying(slotDevice[slot])
        case .hairlines(let chunk, let slot): return chunk.bounds.applying(slotDevice[slot]).insetBy(dx: -CGFloat(hairlineWidth), dy: -CGFloat(hairlineWidth))
        case .layer(let item, let slot, _): return deviceBounds(of: item, slot: slot)
        case .clipPush, .clipPop: return nil
        }
    }

    private func scale(_ slot: Int) -> Double { Double(slotDevice[slot].meanScale) }

    private func deviceBounds(of item: LayerItem, slot: Int) -> CGRect {
        if let b = item.bounds { return b.applying(slotDevice[slot]) }
        var union = CGRect.null
        for op in item.scene.ops { if let b = bounds(of: op) { union = union.unionIgnoringNull(b) } }
        let reach = item.reach * scale(slot)
        return union.isNull ? union : union.insetBy(dx: -reach, dy: -reach)
    }

    /// Renders every layer in `ops` that touches `visible` (target pixels), children before parents.
    private func prepareLayers(_ ops: [SceneOp], visible: PixelRect) throws {
        for op in ops {
            guard case .layer(let item, let slot, _) = op else { continue }
            let reach = Int((item.reach * scale(slot)).rounded(.up)) + 1
            // Effects sample content beyond the visible part, up to their reach.
            let area = PixelRect(x: visible.x - reach, y: visible.y - reach, width: visible.width + 2 * reach, height: visible.height + 2 * reach)
            var rect = PixelRect(enclosing: deviceBounds(of: item, slot: slot)).intersection(area)
            let limit = 16384
            rect.width = min(rect.width, limit); rect.height = min(rect.height, limit)
            guard !rect.isEmpty else { continue }

            let key = LayerKey(revision: item.revision, stamp: stamp, matrix: matrixKey(slotDevice[slot]), rect: rect,
                               samples: (samplePositions ?? []).flatMap { [$0.x, $0.y] })
            if cachesLayers, item.bounds != nil, let hit = layerCache[item.id], hit.key == key {
                layerCacheUsed.insert(item.id)
                results[ObjectIdentifier(item)] = (hit.texture, rect)
                output.stats.visibleNodes += item.scene.nodeCount
                continue
            }
            try prepareLayers(item.scene.ops, visible: rect)
            let texture = try pool.acquire(width: rect.width, height: rect.height, format: .bgra8Unorm, usage: [.renderTarget, .shaderRead])
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = try pool.multisampled(width: texture.width, height: texture.height, format: .bgra8Unorm)
            pass.colorAttachments[0].resolveTexture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .multisampleResolve
            pass.stencilAttachment.texture = try pool.multisampled(width: texture.width, height: texture.height, format: .stencil8)
            pass.stencilAttachment.loadAction = .clear
            pass.stencilAttachment.storeAction = .dontCare
            applySamplePositions(pass)
            guard let commands, let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
                throw RenderError.commandFailure("no render encoder")
            }
            do {
                defer { encoder.endEncoding() }
                encoder.label = "layer"
                let local = PixelRect(x: 0, y: 0, width: rect.width, height: rect.height)
                try encodeOps(item.scene.ops, encoder: encoder, offset: CGPoint(x: rect.x, y: rect.y), size: (texture.width, texture.height),
                              visible: local.cgRect)
            }
            var result = texture
            // Textures this layer used; whatever the layer cache keeps is taken out again.
            var transient: [any MTLTexture] = [texture]
            if !item.effects.isEmpty {
                result = try EffectsEncoder(context: context, pool: pool, proof: proof)
                    .apply(item.effects, to: texture, width: rect.width, height: rect.height, scale: scale(slot), commands: commands, used: &transient)
            }
            if cachesLayers, item.bounds != nil {
                if let old = layerCache[item.id]?.texture { transient.append(old) }
                layerCache[item.id] = (key, result)
                layerCacheUsed.insert(item.id)
                transient.removeAll { $0 === result }
            }
            output.textures.append(contentsOf: transient)
            results[ObjectIdentifier(item)] = (result, rect)
        }
    }

    /// Binds the ramp atlas shared by ordinary and proof paint.
    func bindPaint(_ encoder: any MTLRenderCommandEncoder) {
        encoder.setFragmentTexture(context.ramps.texture, index: 0)
    }

    private func matrixKey(_ t: CGAffineTransform) -> [Double] { [t.a, t.b, t.c, t.d, t.tx, t.ty].map { Double($0) } }

    // MARK: Ops

    private struct State {
        var pipeline: (any MTLRenderPipelineState)?
        var stencil: (any MTLDepthStencilState)?
        var reference: UInt32 = .max
    }

    private func encodeOps(_ ops: [SceneOp], encoder: any MTLRenderCommandEncoder, offset: CGPoint,
                           size: (width: Int, height: Int), visible: CGRect) throws {
        var state = State()
        let shift = CGAffineTransform(translationX: -offset.x, y: -offset.y)
        let ramp = context.ramps.texture
        bindPaint(encoder)
        let stencils = context.stencil

        func set(_ kind: PipelineKind, _ stencil: any MTLDepthStencilState, _ reference: UInt32) throws {
            let p = try context.pipeline(kind)
            if state.pipeline !== p { encoder.setRenderPipelineState(p); state.pipeline = p }
            if state.stencil !== stencil { encoder.setDepthStencilState(stencil); state.stencil = stencil }
            if state.reference != reference { encoder.setStencilReferenceValue(reference); state.reference = reference }
        }
        func onScreen(_ rect: CGRect) -> Bool { !rect.isNull && rect.applying(shift).intersects(visible) }
        func uniforms(_ local: CGAffineTransform) -> DrawUniforms { DrawUniforms(local.concatenating(shift), target: size) }
        func fan(_ chunk: PathChunk, slot: Int, depth: Int) throws {
            try set(.stencilFan, chunk.rule == .evenOdd ? stencils.fillEvenOdd : stencils.fillNonZero, StencilStates.reference(depth: depth))
            var u = uniforms(CGAffineTransform(translationX: chunk.origin.x, y: chunk.origin.y).concatenating(slotDevice[slot]))
            encoder.setVertexBuffer(chunk.buffer, offset: 0, index: 0)
            encoder.setVertexBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: chunk.firstPoint * 3, vertexCount: chunk.pointCount * 3)
            output.stats.drawCalls += 1
            output.stats.triangles += chunk.triangles
        }
        func cover(_ chunk: PathChunk, slot: Int, _ kind: PipelineKind, _ stencil: any MTLDepthStencilState, reference: UInt32) throws {
            if let error = chunk.rampFailure { throw error }
            try set(kind, stencil, reference)
            var u = uniforms(CGAffineTransform(translationX: chunk.origin.x, y: chunk.origin.y).concatenating(slotDevice[slot]))
            encoder.setVertexBuffer(chunk.buffer, offset: chunk.coverOffset, index: 0)
            encoder.setVertexBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 1)
            if kind.writesColor {
                encoder.setFragmentBuffer(chunk.buffer, offset: chunk.coverOffset, index: 0)
                if let proof {
                    encoder.setFragmentBuffer(try proof.buffer(for: chunk, heap: context.geometryHeap), offset: 0, index: 1)
                    if !chunk.leases.isEmpty { encoder.setFragmentTexture(context.ramps.texture, index: 0) }
                }
            }
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: chunk.itemCount)
            output.stats.drawCalls += 1
            output.stats.triangles += chunk.itemCount * 2
        }

        var i = 0
        while i < ops.count {
            defer { i += 1 }
            switch ops[i] {
            case .paths(let chunk, let slot, let depth):
                guard onScreen(chunk.bounds.applying(slotDevice[slot])) else { continue }
                try fan(chunk, slot: slot, depth: depth)
                let kind: PipelineKind = if chunk.programmable { proof == nil ? .coverBlend : .proofCoverBlend }
                                         else { proof == nil ? .cover : .proofCover }
                try cover(chunk, slot: slot, kind, stencils.cover, reference: 0)
                output.stats.visibleNodes += chunk.nodeCount
            case .clipPush(let chunk, let slot, let depth, let skip):
                // Nothing inside a clip that is off screen (or empty) can show: jump past its pop.
                guard let chunk, onScreen(chunk.bounds.applying(slotDevice[slot])) else { i += skip; continue }
                try fan(chunk, slot: slot, depth: depth)
                try cover(chunk, slot: slot, .stencilCover, stencils.clipPush, reference: StencilStates.reference(depth: depth + 1))
            case .clipPop(let chunk, let slot, let depth):
                guard let chunk else { continue }
                try cover(chunk, slot: slot, .stencilCover, stencils.clipPop, reference: StencilStates.reference(depth: depth + 1))
            case .image(let item, let slot, let depth):
                guard onScreen(item.bounds.applying(slotDevice[slot])), let document, let space else { continue }
                guard let image = images.texture(for: item.asset, in: document, space: space, blit: { nil }) else {
                    if proof != nil { throw RenderError.commandFailure("could not decode placed image for proof") }
                    continue
                }
                try set(.image, stencils.clipTest, StencilStates.reference(depth: depth))
                var u = uniforms(item.transform.concatenating(slotDevice[slot]))
                u.extra = SIMD2(Float(item.size.width), Float(item.size.height))
                u.opacity = Float(item.opacity)
                encoder.setVertexBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 1)
                encoder.setFragmentBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 1)
                let texture: any MTLTexture
                if let proof, !image.isPress {
                    texture = try proof.images.texture(image.texture, id: item.asset, engine: proof.engine, context: context, notify: imageProofReady)
                } else {
                    texture = image.texture
                }
                encoder.setFragmentTexture(texture, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                encoder.setFragmentTexture(ramp, index: 0)
                output.stats.drawCalls += 1
                output.stats.triangles += 2
                output.stats.visibleNodes += 1
            case .layer(let item, _, let depth):
                guard let result = results[ObjectIdentifier(item)] else { continue }
                let rect = result.rect.cgRect.applying(shift)
                guard rect.intersects(visible) else { continue }
                try set(item.blendMode == .normal ? .composite : .compositeBlend, stencils.clipTest, StencilStates.reference(depth: depth))
                var u = DrawUniforms(rect: rect, target: size)
                u.extra = SIMD2(Float(rect.minX), Float(rect.minY))
                u.opacity = Float(item.opacity)
                u.blendMode = UInt32(item.blendMode.shaderIndex)
                encoder.setVertexBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 1)
                encoder.setFragmentBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 1)
                encoder.setFragmentTexture(result.texture, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                encoder.setFragmentTexture(ramp, index: 0)
                output.stats.drawCalls += 1
                output.stats.triangles += 2
            case .hairlines(let chunk, let slot):
                guard let b = bounds(of: ops[i]), onScreen(b) else { continue }
                try set(.hairline, stencils.none, 0)
                var u = uniforms(CGAffineTransform(translationX: chunk.origin.x, y: chunk.origin.y).concatenating(slotDevice[slot]))
                u.color = hairlineColor
                u.width = hairlineWidth
                u.flags = 1
                encoder.setVertexBuffer(chunk.buffer, offset: 0, index: 0)
                encoder.setVertexBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 1)
                encoder.setFragmentBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 1)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: chunk.pointCount)
                output.stats.drawCalls += 1
                output.stats.triangles += chunk.pointCount * 2
                output.stats.visibleNodes += chunk.nodeCount
            }
        }
    }
}
