// Everything one canvas keeps on the GPU side: scene caches per scale bucket, pooled targets, per-frame arenas
// and the colour state of the document it shows. Confined to the main actor (background builds only touch the
// geometry store and the scene cache they were handed, both of which lock).
import CoreGraphics
import Foundation
import Metal
import VectaCore

final class CanvasGPUState {
    let context: MetalContext
    let store = GeometryStore()
    let pool: TexturePool
    let images: ImageTextureCache
    let encoder: SceneEncoder
    let labels: LabelCache
    let arenas: [TransientArena]
    var arenaIndex = 0
    let inFlight = DispatchSemaphore(value: 3)
    let buildQueue = DispatchQueue(label: "Vecta scene build", qos: .userInitiated)
    /// Replaced scenes are released here: dropping the last reference to a large document's node arrays
    /// costs milliseconds that the frame should not pay.
    private let retireQueue = DispatchQueue(label: "Vecta scene release", qos: .utility)

    var scene: Scene? {
        willSet {
            guard let old = scene, old !== newValue else { return }
            let retired = RetiredScene(old)
            retireQueue.async { retired.release() }
        }
    }
    var pendingBuild: SceneRequest?
    var wantedBuild: SceneRequest?
    var finishedScene: Scene?
    /// What the last builds at each scale bucket made, so the next build there redoes only what changed.
    var caches: [Int: SceneCache] = [:]

    var sample: (any MTLTexture)?
    var presented: (any MTLTexture)?
    var accumulation: (any MTLTexture)?

    init(context: MetalContext) {
        self.context = context
        pool = TexturePool(device: context.device)
        images = ImageTextureCache(device: context.device)
        encoder = SceneEncoder(context: context, pool: pool, images: images)
        encoder.cachesLayers = true
        labels = LabelCache(device: context.device)
        arenas = (0..<3).map { _ in TransientArena(device: context.device) }
    }

    func cache(_ bucket: Int) -> SceneCache {
        if let c = caches[bucket] { return c }
        let c = SceneCache()
        caches[bucket] = c
        return c
    }

    /// Drops the caches of buckets that are neither drawn nor being built (their chunks are GPU memory).
    func dropUnusedCaches() {
        guard caches.count > 1 else { return }
        let keep = Set([scene?.bucket, pendingBuild?.bucket, wantedBuild?.bucket].compactMap { $0 })
        let before = caches.count
        caches = caches.filter { keep.contains($0.key) }
        if caches.count < before { store.requestEviction() }
    }

    /// Builds that flatten at least this many shapes leave enough freed memory behind to return.
    static let largeBuild = 20_000

    private var relieved: ObjectIdentifier?

    /// Returns free pages left by a large main-thread build to the system, once, on the release queue.
    func relieveMemory(after scene: Scene) {
        guard scene.counts.flattened >= Self.largeBuild, relieved != ObjectIdentifier(scene) else { return }
        relieved = ObjectIdentifier(scene)
        retireQueue.async { malloc_zone_pressure_relief(nil, 0) }
    }

    func purge() {
        pool.recycle(encoder.dropLayerCache())
        scene = nil
        finishedScene = nil
        caches = [:]
        store.removeAll()
        pool.purge()
        images.removeAll()
        labels.removeAll()
        sample = nil
        presented = nil
        accumulation = nil
        paintProof = nil
        context.geometryHeap.trim()
    }

    func targets(width: Int, height: Int, managed: Bool) throws -> (sample: any MTLTexture, accumulation: any MTLTexture) {
        if let sample, let accumulation, sample.width == width, sample.height == height,
           accumulation.usage.contains(.pixelFormatView) == managed { return (sample, accumulation) }
        func make(_ format: MTLPixelFormat) throws -> any MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            if managed && format == .rgba16Float { d.usage.insert(.pixelFormatView) }
            d.storageMode = .private
            guard let t = context.device.makeTexture(descriptor: d) else { throw RenderError.allocation("a \(width)×\(height) canvas target") }
            return t
        }
        presented = nil
        let s = try make(.bgra8Unorm), a = try make(.rgba16Float)
        s.label = "Vecta canvas sample"; a.label = "Vecta canvas accumulation"
        sample = s; accumulation = a
        return (s, a)
    }

    func displayTarget(width: Int, height: Int) throws -> any MTLTexture {
        if let presented, presented.width == width, presented.height == height { return presented }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .shared
        guard let texture = context.device.makeTexture(descriptor: d) else { throw RenderError.allocation("presentation texture") }
        presented = texture
        return texture
    }

    // MARK: Colour

    /// The document's colour engine; nil when its profiles do not resolve (the canvas then shows sRGB).
    private(set) var engine: ColorEngine?
    /// The space canvas pixels are in: the document's RGB working space.
    private(set) var space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private var paintProof: PaintProof?
    private var reportedColorFailure: String?

    func install(engine result: Result<ColorEngine, Error>, space: CGColorSpace) {
        paintProof = nil
        tints.removeAll()
        background = nil
        self.space = space
        switch result {
        case .success(let engine):
            self.engine = engine
            reportedColorFailure = nil
        case .failure(let error):
            engine = nil
            reportedColorFailure = String(describing: error)
        }
    }

    func trimInactiveProofImages() {
        paintProof?.images.beginFrame()
        paintProof?.images.endFrame()
    }

    func proof() throws -> PaintProof {
        if let paintProof { return paintProof }
        guard let engine else { throw RenderError.commandFailure(reportedColorFailure ?? "unresolved proof profile") }
        let made = PaintProof(engine)
        paintProof = made
        return made
    }

    private struct TintKey: Hashable {
        let color: RGBAColor
        let working: Bool
    }
    private var tints: [TintKey: RGBAColor] = [:]

    func tint(_ color: RGBAColor, working: Bool, display: CanvasPresentation) throws -> RGBAColor {
        let key = TintKey(color: color, working: working)
        if let hit = tints[key] { return hit }
        let made = working ? try display.workingTint(color) : ChromeColors.convert(color, to: display.colorSpace)
        if tints.count >= 256 { tints.removeAll(keepingCapacity: true) }
        tints[key] = made
        return made
    }

    private var background: (input: CanvasAppearance, working: CanvasAppearance)?

    func workingAppearance(_ appearance: CanvasAppearance, display: CanvasPresentation) throws -> CanvasAppearance {
        guard let transform = display.backgroundConversion else { return chromeAppearance(appearance, in: space) }
        if let background, background.input == appearance { return background.working }
        let rgb = try transform.convert([appearance.pasteboard, appearance.grid].flatMap { [Float($0.r), Float($0.g), Float($0.b)] })
        var result = appearance
        result.pasteboard = RGBAColor(r: Double(rgb[0]), g: Double(rgb[1]), b: Double(rgb[2]), a: appearance.pasteboard.a)
        result.grid = RGBAColor(r: Double(rgb[3]), g: Double(rgb[4]), b: Double(rgb[5]), a: appearance.grid.a)
        background = (appearance, result)
        return result
    }

    private var chromeColors: [(key: CanvasAppearance, space: CGColorSpace, value: CanvasAppearance)] = []

    /// The chrome colours (sRGB theme values) in the canvas space.
    func chromeAppearance(_ appearance: CanvasAppearance, in space: CGColorSpace) -> CanvasAppearance {
        if let c = chromeColors.first(where: { $0.key == appearance && $0.space == space }) { return c.value }
        let value = ChromeColors.converted(appearance, to: space)
        if chromeColors.count == 2 { chromeColors.removeFirst() }
        chromeColors.append((appearance, space, value))
        return value
    }
}

/// Carries a replaced scene to the release queue.
private final class RetiredScene: @unchecked Sendable {
    private var scene: Scene?
    init(_ scene: Scene) { self.scene = scene }
    func release() { scene = nil }
}

/// Converts theme colours, which are sRGB, into the canvas's colour space.
enum ChromeColors {
    static func convert(_ color: RGBAColor, to space: CGColorSpace) -> RGBAColor {
        guard let source = CGColorSpace(name: CGColorSpace.sRGB), space != source,
              let cg = CGColor(colorSpace: source, components: [color.r, color.g, color.b, color.a]),
              let result = cg.converted(to: space, intent: .relativeColorimetric, options: nil)?.components,
              result.count >= 4 else { return color }
        return RGBAColor(r: result[0], g: result[1], b: result[2], a: color.a)
    }

    static func converted(_ appearance: CanvasAppearance, to space: CGColorSpace) -> CanvasAppearance {
        func convert(_ c: RGBAColor) -> RGBAColor { Self.convert(c, to: space) }
        var a = appearance
        a.pasteboard = convert(a.pasteboard); a.artboardBorder = convert(a.artboardBorder); a.artboardLabel = convert(a.artboardLabel)
        a.accent = convert(a.accent); a.guide = convert(a.guide); a.smartGuide = convert(a.smartGuide); a.grid = convert(a.grid)
        return a
    }
}
