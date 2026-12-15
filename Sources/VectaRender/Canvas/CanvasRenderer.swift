// OWNER: lead (contract) for the public members; the implementation behind them belongs to the renderer.
import CoreGraphics
import Foundation
import Metal
import QuartzCore
import VectaCore

/// Draws canvas frames into a document window's Metal layer.
///
/// One renderer per canvas view. It owns every GPU resource and cache for that view; the UI hands it a
/// `CanvasFrame` whenever something visible changed and never draws artwork itself.
///
/// The artwork is a retained `Scene` of GPU-resident path batches drawn with stencil-and-cover and 4× MSAA.
/// Panning, zooming within a scale bucket and dragging with live transforms only change per-batch matrices.
/// Edits rebuild only the segments of the scene whose nodes changed; a zoom into another bucket re-flattens in
/// the background while the previous geometry keeps drawing, and `onFrameAvailable` reports when it is ready.
/// When a frame repeats, anti-aliasing is refined over a few more frames with new sample positions; after that
/// an unchanged frame draws nothing.
///
/// Artwork blends in encoded working RGB. Presentation uses a verified working-space tag or extended linear Display P3. With
/// `CanvasFrame.proofColors`, RGB-defined paint and placed images are shown through the document's press
/// profile; colours with inks always are.
@MainActor
public final class CanvasRenderer {
    public let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let gpu: CanvasGPUState?

    /// Frames accumulated after motion stops (4 samples each).
    static let refinementFrames = 8
    // Up to three frames in flight (GPUState holds the semaphore and one transient arena per frame).

    public init() throws {
        switch MetalContext.shared {
        case .success(let context):
            device = context.device
            queue = context.queue
            gpu = CanvasGPUState(context: context)
        case .failure(.noDevice):
            // A Mac whose GPU lacks the Apple family features: draw with CoreGraphics.
            guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw RenderError.noDevice }
            self.device = device
            self.queue = queue
            gpu = nil
        case .failure(let error):
            throw error
        }
    }

    /// Prepares a layer for this renderer: device, pixel format, colour space. Call once when the view gets it.
    /// `render` installs the document’s presentation format and colour space before acquiring a drawable.
    public func configure(_ layer: CAMetalLayer) {
        layer.device = device
        // 8-bit, non-sRGB: blending happens on encoded values in the document's RGB space, as CoreGraphics
        // does. 8 bits are enough for wide-gamut working spaces too (see `MetalColorTests`).
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.framebufferOnly = gpu != nil
        layer.isOpaque = true
    }

    /// True while the last frame can still be improved by drawing it again (progressive anti-aliasing after
    /// motion stops). The host calls `render` again with the same frame on the next display refresh while
    /// this is set, and stops drawing entirely once it clears. Work that only waits on a background build
    /// does not set it: `onFrameAvailable` reports when that finishes.
    public private(set) var needsAnotherFrame = false

    /// Called on the main actor when work finished in the background makes a better frame available (finer
    /// geometry after a zoom). The host asks for a redraw; it should not poll `needsAnotherFrame` meanwhile.
    public var onFrameAvailable: (@MainActor () -> Void)?

    /// Why the last frame could not be drawn, or nil when it drew.
    public private(set) var lastFailure: String?

    /// Whether the last canvas draw used exact press colours or a decoded image awaiting its proof.
    public enum ProofState: Equatable {
        case off, preparing, preparingImages, ready, failed(String)
    }
    public private(set) var proofState = ProofState.off

    /// The prepared output contract for the document currently being presented.
    public private(set) var presentation: CanvasPresentation?
    private var preparedSettings: ColorSettings?
    private var preparingSettings = false
    private var preparationFailure: Error?
    var forceCPUPresentation = false
    private var cpuPending = false
    private var preparingPaint = false
    private var proofPipelinesReady = false
    private var cacheGeneration = 0
    private var waitingForGPU = false
    private let paintQueue = DispatchQueue(label: "Vecta visible paint", qos: .userInitiated)
    private var cpuReady = false
    private var cpuFailure: Error?
    private(set) var presentationConversions = 0

    private func install(_ result: Result<(ResolvedProfile, CanvasPresentation, Result<ColorEngine, Error>), Error>, settings: ColorSettings) {
        preparedSettings = settings
        lastArtwork = nil
        gpu?.presented = nil
        preparationFailure = nil
        switch result {
        case .success(let (profile, display, engine)):
            gpu?.install(engine: engine, space: profile.colorSpace)
            presentation = display
        case .failure(let error):
            preparationFailure = error
            presentation = nil
        }
    }

    private func preparePresentation(_ gpu: CanvasGPUState, settings: ColorSettings, synchronous: Bool) throws -> CanvasPresentation? {
        if preparedSettings == settings {
            if let preparationFailure { throw preparationFailure }
            return presentation
        }
        guard !preparingSettings else { return nil }
        let context = gpu.context, forceCPU = forceCPUPresentation
        let prepare: @Sendable () throws -> (ResolvedProfile, CanvasPresentation, Result<ColorEngine, Error>) = {
            let profile = try settings.rgbProfile.resolved(as: .rgb)
            let output = try CanvasPresentation(profile: profile, device: context.device, forceCPU: forceCPU)
            if output.pixelFormat != .bgra8Unorm {
                let format = TargetFormat(color: output.pixelFormat, sampleCount: MetalContext.sampleCount, stencil: true)
                for kind: PipelineKind in [.copy, .cover, .stencilFan, .label, .handle, .hairline] {
                    _ = try context.pipeline(kind, format)
                }
            }
            return (profile, output, Result { try ColorEngine(settings: settings) })
        }
        if synchronous {
            install(Result { try prepare() }, settings: settings)
            if let preparationFailure { throw preparationFailure }
            return presentation
        }
        preparingSettings = true
        paintQueue.async { [weak self] in
            let result = Result { try prepare() }
            Task { @MainActor in
                guard let self else { return }
                self.preparingSettings = false
                self.install(result, settings: settings)
                self.onFrameAvailable?()
            }
        }
        return nil
    }

    /// Draws one frame and presents it. The layer's `drawableSize` must already match
    /// `frame.viewSize × frame.backingScale`.
    @discardableResult
    public func render(_ frame: CanvasFrame, to layer: CAMetalLayer) -> RenderStats {
        let width = Int(layer.drawableSize.width), height = Int(layer.drawableSize.height)
        guard width > 0, height > 0 else { return RenderStats() }
        guard let gpu else { return renderWithQuartz(frame, to: layer) }
        gpu.encoder.imageProofReady = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.imageProofRevision &+= 1
                self.lastArtwork = nil
                self.onFrameAvailable?()
            }
        }
        let start = CFAbsoluteTimeGetCurrent()
        var stats = RenderStats()
        do {
            guard let display = try preparePresentation(gpu, settings: frame.document.colorSettings, synchronous: false) else {
                proofState = frame.proofColors ? .preparing : .off
                needsAnotherFrame = false
                return stats
            }
            stats = try draw(frame, gpu: gpu, display: display, width: width, height: height) {
                if layer.pixelFormat != display.pixelFormat { layer.pixelFormat = display.pixelFormat }
                if layer.colorspace != display.colorSpace { layer.colorspace = display.colorSpace }
                return layer.nextDrawable().map { ($0.texture, $0) }
            }.stats
            lastFailure = nil
        } catch {
            // A frame that cannot be drawn must not fail silently: say why, once per distinct reason.
            let reason = "\(error)"
            proofState = frame.proofColors ? .failed(reason) : .off
            lastArtwork = nil
            lastChrome = nil
            gpu.pool.recycle(gpu.encoder.dropLayerCache())
            needsAnotherFrame = false
            if reason != lastFailure {
                lastFailure = reason
                FileHandle.standardError.write(Data("Vecta canvas: frame failed: \(reason)\n".utf8))
            }
        }
        stats.cpuMilliseconds = (CFAbsoluteTimeGetCurrent() - start) * 1000
        return stats
    }

    /// Releases cached GPU geometry and textures (memory pressure, document close).
    public func purgeCaches() {
        guard let gpu else { return }
        cacheGeneration &+= 1
        gpu.purge()
        lastArtwork = nil
        lastChrome = nil
    }

    // MARK: Frame state

    private var lastArtwork: ArtworkKey?
    private weak var scheduledCompaction: Scene?
    private var lastChrome: ChromeKey?
    private var imageProofRevision = 0
    private var refine = 0
    /// Objects the artwork on screen draws (reported on frames that only redraw chrome).
    private var visibleNodes = 0

    // MARK: Scenes

    private func sceneRequest(_ frame: CanvasFrame, bucket: Int, gpu: CanvasGPUState) -> SceneRequest {
        SceneRequest(document: frame.document, bucket: bucket, hidden: frame.hiddenNodes, live: frame.liveTransforms,
                     outlineMode: frame.outlineMode, isolatedGroup: frame.isolatedGroup, skipSubpixel: true, engine: gpu.engine)
    }

    /// The scene to draw `frame` with: the current one when the artwork is unchanged, else the current one
    /// brought up to date (only what changed is rebuilt). A different scale bucket is built in the background.
    private func scene(for frame: CanvasFrame, gpu: CanvasGPUState) -> (Scene, [CGAffineTransform]) {
        let ideal = FlattenBucket.bucket(forScale: frame.viewport.zoom * frame.backingScale)
        if let finished = gpu.finishedScene {
            gpu.finishedScene = nil
            // A scene for the bucket the view wants is adopted even if the document changed meanwhile: its
            // cache brings it up to date below, incrementally. (Waiting for a background build to match a
            // document that keeps changing would never adopt it.)
            if finished.bucket == ideal || finished.request.sameArtwork(as: sceneRequest(frame, bucket: finished.bucket, gpu: gpu)) {
                gpu.scene = finished
                // The previous bucket's chunks go with its cache (or with the frames still using them), and its
                // flattened geometry with the next eviction pass (zooming back draws the finer geometry until
                // the coarser one is rebuilt in the background).
                gpu.dropUnusedCaches()
                gpu.store.requestEviction()
                gpu.context.geometryHeap.trim()
            }
        }
        if let current = gpu.scene, current.request.document.assets.keys != frame.document.assets.keys {
            gpu.images.retain(only: frame.document.assets.keys)
        }
        var scene: Scene
        if let current = gpu.scene, current.request.sameArtwork(as: sceneRequest(frame, bucket: current.bucket, gpu: gpu)) {
            scene = current
        } else {
            let bucket = gpu.scene?.bucket ?? ideal
            scene = SceneBuilder.build(sceneRequest(frame, bucket: bucket, gpu: gpu), context: gpu.context, store: gpu.store,
                                       cache: gpu.cache(bucket))
            gpu.scene = scene
            gpu.context.geometryHeap.trim()
        }
        var slots = scene.slotTransforms(live: frame.liveTransforms)
        if slots == nil {
            // Objects that were batched together no longer move together: their segments are rebuilt.
            scene = SceneBuilder.build(sceneRequest(frame, bucket: scene.bucket, gpu: gpu), context: gpu.context, store: gpu.store,
                                       cache: gpu.cache(scene.bucket))
            gpu.scene = scene
            slots = scene.slotTransforms(live: frame.liveTransforms)
        }
        if scene.bucket != ideal { buildInBackground(sceneRequest(frame, bucket: ideal, gpu: gpu), gpu: gpu) }
        if scene.counts.patchedSegments > 0, scene.counts.chunks >= 256, frame.liveTransforms.isEmpty,
           scene.bucket == ideal, scheduledCompaction !== scene {
            scheduleCompaction(scene)
        }
        gpu.dropUnusedCaches()
        gpu.relieveMemory(after: scene)
        return (scene, slots ?? Array(repeating: .identity, count: scene.slotCount))
    }

    /// Small draw ranges avoid stalling mouse-up. After a pause, coalesce them for subsequent pans
    /// without holding the active cache lock, waking an idle window or adopting a stale document.
    private func scheduleCompaction(_ scene: Scene) {
        scheduledCompaction = scene
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self, weak scene] in
            guard let self, let gpu = self.gpu, let scene, gpu.scene === scene,
                  gpu.pendingBuild == nil, let cache = gpu.caches[scene.bucket]?.compactingCopy() else { return }
            let context = gpu.context, store = gpu.store
            gpu.buildQueue.async { [weak self] in
                let compact = SceneBuilder.build(scene.request, context: context, store: store, cache: cache)
                DispatchQueue.main.async { [weak self] in
                    guard let self, let gpu = self.gpu, gpu.scene === scene, gpu.pendingBuild == nil else { return }
                    gpu.caches[scene.bucket] = cache
                    gpu.scene = compact
                    if self.lastArtwork?.scene == ObjectIdentifier(scene) {
                        self.lastArtwork?.scene = ObjectIdentifier(compact)
                    }
                }
            }
        }
    }

    private func buildInBackground(_ request: SceneRequest, gpu: CanvasGPUState) {
        if let pending = gpu.pendingBuild {
            if !pending.sameArtwork(as: request) { gpu.wantedBuild = request }
            return
        }
        gpu.pendingBuild = request
        let context = gpu.context, store = gpu.store, cache = gpu.cache(request.bucket)
        gpu.buildQueue.async { [weak self] in
            let scene = SceneBuilder.build(request, context: context, store: store, cache: cache)
            // A large build leaves many freed pages behind: hand them back to the system here, off the main thread.
            if scene.counts.flattened >= CanvasGPUState.largeBuild { malloc_zone_pressure_relief(nil, 0) }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.finishBuild(scene) } }
        }
    }

    private func finishBuild(_ scene: Scene) {
        guard let gpu else { return }
        gpu.pendingBuild = nil
        gpu.finishedScene = scene
        if let wanted = gpu.wantedBuild {
            gpu.wantedBuild = nil
            // A newer request at the same bucket is served by adopting this scene and updating it on the next
            // frame; only a request for another bucket needs another background build.
            if wanted.bucket != scene.bucket { buildInBackground(wanted, gpu: gpu) }
        }
        backgroundBuildsFinished += 1
        onFrameAvailable?()
    }

    /// Large cold batches and first image decodes run on one worker. The last frame remains visible until
    /// the callback, and its replacement is always selected against the latest viewport and scene.
    private func preparePaint(_ scene: Scene, matrices: [CGAffineTransform], visible: CGRect,
                              proof: PaintProof?, gpu: CanvasGPUState) throws -> Bool {
        let document = scene.request.document
        guard proof != nil || !document.assets.isEmpty else { return true }
        let space = gpu.space
        var chunks: [PathChunk] = [], assets = Set<AssetID>()
        var colors = proof.map { p in document.artboards.map { $0.background ?? .white }.filter(p.needsColor) } ?? []
        VisiblePaint(matrices: matrices).visit(scene.root, in: visible, path: { chunk in
            if proof?.needsBuffer(chunk) == true { chunks.append(chunk) }
        }, image: { item in
            if gpu.images.needsDecode(item.asset, space: space) { assets.insert(item.asset) }
        }, effect: { if proof?.needsColor($0) == true { colors.append($0) } })
        let needsPipelines = proof != nil && !proofPipelinesReady
        guard needsPipelines || !assets.isEmpty || chunks.contains(where: { !$0.leases.isEmpty }) ||
                chunks.reduce(colors.count, { $0 + $1.itemCount }) > 256 else {
            try proof?.prepareColors(colors)
            return true
        }
        preparingPaint = true
        let generation = cacheGeneration
        let context = gpu.context
        paintQueue.async { [weak self, assets, chunks, colors] in
            let decoded = ImageTextureCache(device: context.device)
            let result = Result {
                if let proof {
                    if needsPipelines {
                        _ = try context.pipeline(.proofCover)
                        _ = try context.pipeline(.proofCoverBlend)
                    }
                    try proof.prepareColors(colors)
                    for chunk in chunks { _ = try proof.buffer(for: chunk, heap: context.geometryHeap) }
                }
                if !assets.isEmpty {
                    guard let command = context.queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder() else {
                        throw RenderError.commandFailure("image mipmaps")
                    }
                    for id in assets { _ = decoded.texture(for: id, in: document, space: space, blit: { blit }) }
                    blit.endEncoding()
                    command.commit()
                    command.waitUntilCompleted()
                    if let error = command.error { throw error }
                }
            }
            Task { @MainActor in
                guard let self else { return }
                self.preparingPaint = false
                switch result {
                case .failure(let error): self.cpuFailure = error
                case .success:
                    if needsPipelines { self.proofPipelinesReady = true }
                    if !assets.isEmpty, generation == self.cacheGeneration { self.gpu?.images.adopt(decoded, space: space) }
                }
                self.onFrameAvailable?()
            }
        }
        return false
    }

    // MARK: Drawing

    private struct DrawResult {
        var stats: RenderStats
        var commands: (any MTLCommandBuffer)?
    }

    /// Draws `frame` into the texture `target` provides (a drawable's, or an offscreen one in tests).
    private func draw(_ frame: CanvasFrame, gpu: CanvasGPUState, display: CanvasPresentation, synchronous: Bool = false, width: Int, height: Int,
                      target: () -> ((any MTLTexture), (any MTLDrawable)?)?) throws -> DrawResult {
        var stats = RenderStats()
        if cpuPending || preparingPaint || waitingForGPU { needsAnotherFrame = false; return DrawResult(stats: stats) }
        if let error = cpuFailure { cpuFailure = nil; lastArtwork = nil; throw error }
        let sceneStart = CFAbsoluteTimeGetCurrent()
        let (scene, slots) = scene(for: frame, gpu: gpu)
        lastSceneMilliseconds = (CFAbsoluteTimeGetCurrent() - sceneStart) * 1000
        let scale = frame.backingScale
        let device = frame.viewport.transform(viewSize: frame.viewSize).concatenating(CGAffineTransform(scaleX: scale, y: scale))
        let look = try gpu.workingAppearance(frame.appearance, display: display)
        let proof = frame.proofColors ? try gpu.proof() : nil
        if proof == nil && lastArtwork?.proof == true { gpu.trimInactiveProofImages() }
        let artworkKey = ArtworkKey(scene: ObjectIdentifier(scene), slots: slots, viewport: frame.viewport, viewSize: frame.viewSize,
                                    backingScale: scale, drawable: CGSize(width: width, height: height),
                                    pasteboard: look.pasteboard, artboards: frame.document.artboards,
                                    outlineColor: false, proof: proof != nil,
                                    grid: GridKey(frame, color: look.grid))
        if !synchronous, artworkKey != lastArtwork, (proof != nil || !frame.document.assets.isEmpty),
           try !preparePaint(scene, matrices: slots.map { $0.concatenating(device) },
                         visible: CGRect(x: -1, y: -1, width: width+2, height: height+2), proof: proof, gpu: gpu) {
            proofState = proof == nil ? .off : .preparing
            needsAnotherFrame = false
            return DrawResult(stats: stats)
        }
        let drawsArtwork: Bool
        if artworkKey != lastArtwork {
            refine = 0
            drawsArtwork = true
        } else if cpuReady {
            drawsArtwork = false
        } else if refine + 1 < Self.refinementFrames {
            refine += 1
            drawsArtwork = true
        } else {
            drawsArtwork = false
        }
        cpuReady = false
        let chromeKey = ChromeKey(frame)
        let chromeChanged = chromeKey != lastChrome
        defer { needsAnotherFrame = !cpuPending && !waitingForGPU && refine + 1 < Self.refinementFrames }
        guard drawsArtwork || chromeChanged else {
            stats.visibleNodes = visibleNodes
            return DrawResult(stats: stats, commands: nil)
        }

        if synchronous {
            gpu.inFlight.wait()
        } else if gpu.inFlight.wait(timeout: .now()) != .success {
            waitingForGPU = true
            let semaphore = gpu.inFlight
            paintQueue.async { [weak self] in
                semaphore.wait()
                semaphore.signal()
                Task { @MainActor in
                    self?.waitingForGPU = false
                    self?.onFrameAvailable?()
                }
            }
            if drawsArtwork { refine = max(0, refine - 1) }
            return DrawResult(stats: stats)
        }
        var signalled = false
        defer { if !signalled { gpu.inFlight.signal() } }
        let arena = gpu.arenas[gpu.arenaIndex]
        gpu.arenaIndex = (gpu.arenaIndex + 1) % gpu.arenas.count
        arena.reset()
        guard let commands = queue.makeCommandBuffer() else { throw RenderError.commandFailure("no command buffer") }
        commands.label = "Vecta canvas frame"
        let (sample, accumulation) = try gpu.targets(width: width, height: height, managed: display.route == .ownedMetal)
        var recycle: [any MTLTexture] = []

        if drawsArtwork {
            let programmable = gpu.context.device.areProgrammableSamplePositionsSupported
            let jitter = programmable ? CGPoint.zero : Jitter.offsets(Self.refinementFrames)[refine]
            let clear = look.pasteboard.premultiplied()
            var target = SceneEncoder.Target(device: device.concatenating(CGAffineTransform(translationX: jitter.x, y: jitter.y)),
                                             width: width, height: height,
                                             clear: MTLClearColor(red: Double(clear.x), green: Double(clear.y), blue: Double(clear.z), alpha: Double(clear.w)),
                                             stamp: layerStamp(scene.request, proof: proof != nil), space: gpu.space, proof: proof)
            if programmable { target.samplePositions = SamplePattern.positions(frame: refine) }
            // Outlines sit on artboards, which are light whatever the interface theme, so they are always dark.
            let ink = RGBAColor.black.premultiplied()
            gpu.encoder.hairlineColor = ink
            gpu.encoder.hairlineWidth = Float(scale)
            let boards = try ChromeBuilder.artboardRects(frame).map { rect, color in
                CoverItem(bounds: SIMD4(Float(rect.minX), Float(rect.minY), Float(rect.maxX), Float(rect.maxY)),
                          color: (try proof?.shown(color) ?? color).premultiplied(), gradient: .zero, params: SIMD4(color.inks == nil ? 0 : CoverItem.pressFlag, 1, 0, 0))
            }
            let grid = frame.showsGrid ? ChromeBuilder.gridLines(frame, color: look.grid, deviceSize: CGSize(width: width, height: height)) : nil
            let context = gpu.context
            let result = try gpu.encoder.encode(scene, document: frame.document, slots: slots, target: target, resolve: sample,
                                                commands: commands) { encoder, stats in
                // Behind the artwork: the artboards, then the grid over artboards and pasteboard alike.
                if !boards.isEmpty, let slice = arena.push(boards) {
                    encoder.setRenderPipelineState(try context.pipeline(.cover))
                    encoder.setDepthStencilState(context.stencil.none)
                    var u = DrawUniforms(.identity, target: (width, height))
                    encoder.setVertexBuffer(slice.buffer, offset: slice.offset, index: 0)
                    encoder.setVertexBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 1)
                    encoder.setFragmentBuffer(slice.buffer, offset: slice.offset, index: 0)
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: boards.count)
                    stats.drawCalls += 1
                    stats.triangles += boards.count * 2
                }
                if let grid, !grid.points.isEmpty, let slice = arena.push(grid.points) {
                    var u = DrawUniforms(.identity, target: (width, height))
                    u.color = grid.color
                    u.width = grid.width
                    encoder.setRenderPipelineState(try context.pipeline(.hairline))
                    encoder.setDepthStencilState(context.stencil.none)
                    encoder.setVertexBuffer(slice.buffer, offset: slice.offset, index: 0)
                    encoder.setVertexBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 1)
                    encoder.setFragmentBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 1)
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: grid.points.count)
                    stats.drawCalls += 1
                    stats.triangles += grid.points.count * 2
                }
            }
            stats = result.stats
            proofState = proof == nil ? .off : proof?.images.isPreparing == true ? .preparingImages : .ready
            visibleNodes = stats.visibleNodes
            recycle = result.textures
            try OffscreenRenderer.accumulate(sample, into: accumulation, weight: 1 / Double(refine + 1), first: refine == 0,
                                             context: gpu.context, commands: commands)
            stats.drawCalls += 1
            lastArtwork = artworkKey
        } else {
            stats.visibleNodes = visibleNodes
        }

        var composite = accumulation
        if display.route != .tagged {
            composite = try gpu.displayTarget(width: width, height: height)
            if drawsArtwork {
                presentationConversions += 1
                if display.route == .ownedMetal {
                    try display.encode(accumulation, to: composite, commands: commands)
                } else {
                    // Snapshot on the same queue after refinement. No drawable is acquired while the
                    // bounded-row fallback is pending, so the previously presented frame stays visible.
                    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
                    d.storageMode = .shared
                    guard let snapshot = self.device.makeTexture(descriptor: d), let blit = commands.makeBlitCommandEncoder() else {
                        throw RenderError.allocation("CPU presentation snapshot")
                    }
                    blit.copy(from: accumulation, to: snapshot)
                    blit.endEncoding()
                    let resources = TextureList([snapshot, composite])
                    let finished = TextureList(recycle), pool = gpu.pool, semaphore = gpu.inFlight
                    commands.addCompletedHandler { _ in pool.recycle(finished.textures); semaphore.signal() }
                    signalled = true
                    lastChrome = nil
                    if synchronous {
                        commands.commit()
                        commands.waitUntilCompleted()
                        if let error = commands.error { throw error }
                        try display.convertRows(snapshot, to: composite)
                        cpuReady = true
                        return try draw(frame, gpu: gpu, display: display, synchronous: true, width: width, height: height, target: target)
                    }
                    cpuPending = true
                    commands.addCompletedHandler { [weak self] command in
                        let failure = command.error
                        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                            let result = Result {
                                if let failure { throw failure }
                                try display.convertRows(resources.textures[0], to: resources.textures[1])
                            }
                            Task { @MainActor in
                                guard let self else { return }
                                self.cpuPending = false
                                switch result {
                                case .success: self.cpuReady = true
                                case .failure(let error): self.cpuFailure = error
                                }
                                self.onFrameAvailable?()
                            }
                        }
                    }
                    commands.commit()
                    return DrawResult(stats: stats, commands: commands)
                }
            }
        }
        let drawable = target()
        if let (texture, _) = drawable {
            var chromeFrame = frame
            chromeFrame.appearance = gpu.chromeAppearance(frame.appearance, in: display.colorSpace)
            try present(chromeFrame, gpu: gpu, display: display, accumulation: composite, into: texture, arena: arena, commands: commands, stats: &stats)
            lastChrome = chromeKey
        } else {
            lastChrome = nil
        }
        let pool = gpu.pool, semaphore = gpu.inFlight, finished = TextureList(recycle)
        commands.addCompletedHandler { buffer in
            if let error = buffer.error {
                FileHandle.standardError.write(Data("Vecta canvas: GPU rejected a frame: \(error.localizedDescription)\n".utf8))
            }
            pool.recycle(finished.textures)
            semaphore.signal()
        }
        signalled = true
        if let surface = drawable?.1 { commands.present(surface) }
        commands.commit()
        return DrawResult(stats: stats, commands: commands)
    }

    private func layerStamp(_ request: SceneRequest, proof: Bool) -> Int {
        var h = Hasher()
        h.combine(request.bucket)
        h.combine(request.hidden)
        h.combine(request.isolatedGroup)
        h.combine(request.outlineMode)
        h.combine(Set(request.live.keys))
        h.combine(proof)
        h.combine(imageProofRevision)
        h.combine(request.engine?.settings)
        return h.finalize()
    }

    /// Copies the accumulated artwork into `texture` and draws the chrome over it.
    private func present(_ frame: CanvasFrame, gpu: CanvasGPUState, display: CanvasPresentation, accumulation: any MTLTexture, into texture: any MTLTexture,
                         arena: TransientArena, commands: any MTLCommandBuffer, stats: inout RenderStats) throws {
        let context = gpu.context
        let size = (texture.width, texture.height)
        let format = TargetFormat(color: texture.pixelFormat, sampleCount: MetalContext.sampleCount, stencil: true)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = try gpu.pool.multisampled(width: size.0, height: size.1, format: texture.pixelFormat)
        pass.colorAttachments[0].resolveTexture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.stencilAttachment.texture = try gpu.pool.multisampled(width: size.0, height: size.1, format: .stencil8)
        pass.stencilAttachment.loadAction = .clear
        pass.stencilAttachment.storeAction = .dontCare
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { throw RenderError.commandFailure("no render encoder") }
        defer { encoder.endEncoding() }
        encoder.label = "present"
        encoder.setRenderPipelineState(try context.pipeline(.copy, format))
        encoder.setDepthStencilState(context.stencil.none)
        encoder.setFragmentTexture(accumulation, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        stats.drawCalls += 1
        // Chrome fills use the paint pipeline; chrome is never proofed.
        encoder.setFragmentTexture(context.ramps.texture, index: 0)

        var chrome = ChromeBuilder(frame: frame, labels: gpu.labels, space: display.colorSpace, deviceSize: CGSize(width: size.0, height: size.1)) {
            try gpu.tint($0, working: $1, display: display)
        }
        try chrome.build()
        let identity = DrawUniforms(.identity, target: size)
        for command in chrome.commands {
            switch command {
            case .lines(let color, let width, let extend, let points):
                guard let slice = arena.push(points) else { continue }
                var u = identity
                u.color = color; u.width = width; u.flags = extend ? 1 : 0
                encoder.setRenderPipelineState(try context.pipeline(.hairline, format))
                encoder.setDepthStencilState(context.stencil.none)
                encoder.setVertexBuffer(slice.buffer, offset: slice.offset, index: 0)
                encoder.setVertexBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 1)
                encoder.setFragmentBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 1)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: points.count)
                stats.drawCalls += 1
                stats.triangles += points.count * 2
            case .fill(let color, let points, let bounds):
                let cover = [CoverItem(bounds: SIMD4(Float(bounds.minX), Float(bounds.minY), Float(bounds.maxX), Float(bounds.maxY)),
                                       color: color, gradient: .zero, params: SIMD4(0, 1, 0, 0))]
                guard let pts = arena.push(points), let item = arena.push(cover) else { continue }
                var u = identity
                encoder.setRenderPipelineState(try context.pipeline(.stencilFan, format))
                encoder.setDepthStencilState(context.stencil.fillNonZero)
                encoder.setStencilReferenceValue(0)
                encoder.setVertexBuffer(pts.buffer, offset: pts.offset, index: 0)
                encoder.setVertexBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 1)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: points.count * 3)
                encoder.setRenderPipelineState(try context.pipeline(.cover, format))
                encoder.setDepthStencilState(context.stencil.cover)
                encoder.setVertexBuffer(item.buffer, offset: item.offset, index: 0)
                encoder.setFragmentBuffer(item.buffer, offset: item.offset, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1)
                stats.drawCalls += 2
            case .handles(let handles):
                guard let slice = arena.push(handles) else { continue }
                var u = identity
                encoder.setRenderPipelineState(try context.pipeline(.handle, format))
                encoder.setDepthStencilState(context.stencil.none)
                encoder.setVertexBuffer(slice.buffer, offset: slice.offset, index: 0)
                encoder.setVertexBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 1)
                encoder.setFragmentBuffer(slice.buffer, offset: slice.offset, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: handles.count)
                stats.drawCalls += 1
                stats.triangles += handles.count * 2
            case .label(let entry, let origin):
                var u = DrawUniforms(rect: CGRect(x: origin.x, y: origin.y, width: Double(entry.width), height: Double(entry.height)), target: size)
                encoder.setRenderPipelineState(try context.pipeline(.label, format))
                encoder.setDepthStencilState(context.stencil.none)
                encoder.setVertexBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 1)
                encoder.setFragmentBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 1)
                encoder.setFragmentTexture(entry.texture, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                stats.drawCalls += 1
                stats.triangles += 2
            }
        }
    }

    // MARK: Offscreen (tests and benchmarks)

    private var offscreen: (any MTLTexture)?
    /// GPU time of the last `renderOffscreen` frame.
    private(set) var lastGPUMilliseconds = 0.0
    /// Time the last frame spent bringing its scene up to date (benchmarks).
    private(set) var lastSceneMilliseconds = 0.0
    /// Background builds finished so far (each one called `onFrameAvailable` once).
    private(set) var backgroundBuildsFinished = 0

    /// Renders `frame` exactly as `render(_:to:)` would, into an offscreen texture, and waits for the GPU.
    /// Returns the canvas image (nil when nothing was drawn), tagged with its presentation space,
    /// and the frame's stats.
    func renderOffscreen(_ frame: CanvasFrame, readBack: Bool = true) throws -> (image: CGImage?, stats: RenderStats) {
        guard let gpu else { throw RenderError.noDevice }
        guard let display = try preparePresentation(gpu, settings: frame.document.colorSettings, synchronous: true) else {
            throw RenderError.commandFailure("presentation preparation in progress")
        }
        gpu.encoder.imageProofReady = nil
        let width = max(1, Int((frame.viewSize.width * frame.backingScale).rounded()))
        let height = max(1, Int((frame.viewSize.height * frame.backingScale).rounded()))
        if offscreen == nil || offscreen!.width != width || offscreen!.height != height || offscreen!.pixelFormat != display.pixelFormat {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: display.pixelFormat, width: width, height: height, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .shared
            offscreen = device.makeTexture(descriptor: d)
        }
        guard let texture = offscreen else { throw RenderError.allocation("an offscreen canvas") }
        let start = CFAbsoluteTimeGetCurrent()
        let result = try draw(frame, gpu: gpu, display: display, synchronous: true, width: width, height: height) { (texture, nil) }
        var stats = result.stats
        stats.cpuMilliseconds = (CFAbsoluteTimeGetCurrent() - start) * 1000
        guard let commands = result.commands else { lastGPUMilliseconds = 0; return (nil, stats) }
        commands.waitUntilCompleted()
        if let error = commands.error { throw RenderError.commandFailure("\(error)") }
        lastGPUMilliseconds = (commands.gpuEndTime - commands.gpuStartTime) * 1000
        guard readBack else { return (nil, stats) }
        let wide = texture.pixelFormat == .rgba16Float
        let stride = width * (wide ? 8 : 4)
        var bytes = [UInt8](repeating: 0, count: stride * height)
        texture.getBytes(&bytes, bytesPerRow: stride, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let info = wide ? CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue).union([.floatComponents, .byteOrder16Little])
                        : CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue).union(.byteOrder32Little)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return (nil, stats) }
        let image = CGImage(width: width, height: height, bitsPerComponent: wide ? 16 : 8, bitsPerPixel: wide ? 64 : 32,
                            bytesPerRow: stride, space: display.colorSpace, bitmapInfo: info, provider: provider,
                            decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        return (image, stats)
    }

    /// Identifies the scene currently drawn (tests check that drags do not rebuild it).
    var sceneIdentity: ObjectIdentifier? { gpu?.scene.map(ObjectIdentifier.init) }
    /// Counts from the scene currently drawn (benchmarks).
    var sceneCounts: SceneCounts? { gpu?.scene?.counts }
    /// Whether a background re-flattening is running or waiting to be adopted.
    var isBuildingInBackground: Bool { gpu.map { $0.pendingBuild != nil || $0.finishedScene != nil } ?? false }
    /// Bytes of GPU memory the Metal device has allocated (geometry, targets, textures).
    var gpuBytes: Int { device.currentAllocatedSize }
    /// Bytes the Metal device has allocated for this process (geometry, targets, textures, heaps).
    var metalAllocatedBytes: Int { device.currentAllocatedSize }
    /// Scale buckets whose scene caches are alive.
    var cachedBuckets: Int { gpu?.caches.count ?? 0 }
    /// The drawn scene's bucket, the cached buckets and the background builds (benchmarks).
    var bucketState: String {
        guard let gpu else { return "" }
        return "drawn \(gpu.scene?.bucket ?? -99), cached \(gpu.caches.keys.sorted()), pending \(gpu.pendingBuild?.bucket ?? -99), wanted \(gpu.wantedBuild?.bucket ?? -99), finished \(gpu.finishedScene?.bucket ?? -99)"
    }
    /// Bytes reserved by geometry heaps (process-wide).
    var geometryHeapBytes: Int { gpu?.context.geometryHeap.reservedBytes ?? 0 }
    /// Bytes of pooled offscreen textures.
    var pooledTextureBytes: Int { gpu?.pool.liveBytes ?? 0 }
    /// Bytes of flattened geometry cached on the CPU.
    var cpuGeometryBytes: Int { gpu?.store.shapeBytes ?? 0 }

    // MARK: CoreGraphics fallback

    private func renderWithQuartz(_ frame: CanvasFrame, to layer: CAMetalLayer) -> RenderStats {
        var stats = RenderStats()
        let start = CFAbsoluteTimeGetCurrent()
        let width = Int(layer.drawableSize.width), height = Int(layer.drawableSize.height)
        guard let drawable = layer.nextDrawable(), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let commands = queue.makeCommandBuffer() else { return stats }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: frame.backingScale, y: -frame.backingScale)
        QuartzCanvas.draw(frame, in: context)
        if let data = context.data {
            drawable.texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data, bytesPerRow: width * 4)
        }
        commands.present(drawable)
        commands.commit()
        needsAnotherFrame = false
        stats.cpuMilliseconds = (CFAbsoluteTimeGetCurrent() - start) * 1000
        stats.visibleNodes = frame.document.nodeCount
        return stats
    }
}

/// Renders artwork to bitmaps with the display renderer's quality (raster export, clipboard, thumbnails).
public enum ArtworkRasterizer {
    /// An image of `options.region` at `options.scale` pixels per point, premultiplied RGBA, in the document's
    /// RGB working space (sRGB for an sRGB document); `options.proofColors` shows a press proof.
    ///
    /// Uses the Metal pipeline (supersampled, tiled for large outputs). Falls back to `QuartzRenderer` only
    /// when this Mac has no usable Metal device.
    public static func image(of document: Document, options: ArtworkRenderOptions) throws -> CGImage {
        switch MetalContext.shared {
        case .success(let context):
            return try OffscreenRenderer.image(of: document, options: options, context: context)
        case .failure:
            guard let image = QuartzRenderer.image(of: document, options: options) else {
                throw RenderError.allocation("a \(options.pixelSize.width)×\(options.pixelSize.height) bitmap")
            }
            return image
        }
    }
}
