import AppKit
import VectaCore
import VectaRender

final class LayerThumbnails {
    private let cache = NSCache<NSString, CGImage>()
    private let queue = OperationQueue()
    private var inFlight: [String: @MainActor @Sendable (CGImage?) -> Void] = [:]
    private var empty: Set<String> = []

    init() {
        cache.countLimit = 256
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
    }

    isolated deinit { queue.cancelAllOperations() }

    /// The node drawn in the document's RGB working space (screen colours depend on nothing else). A working
    /// space the system cannot draw from its own tag is converted for display by the colour engine here, on the
    /// thumbnail queue, as the canvas presents it.
    func image(for node: Node, assets: [AssetID: ImageAsset], workingSpace: ColorProfile, pixels: Double,
               ready: @escaping @MainActor @Sendable (CGImage?) -> Void) {
        let key = "\(node.id):\(node.revision):\(pixels):\(workingSpace.hashValue)"
        if let image = cache.object(forKey: key as NSString) { ready(image); return }
        guard !empty.contains(key) else { return }
        if inFlight[key] != nil {
            inFlight[key] = ready
            return
        }
        guard inFlight.count < 64 else { return }
        inFlight[key] = ready
        queue.addOperation { [weak self] in
            let image = Self.render(node, assets: assets, workingSpace: workingSpace, pixels: pixels)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let completion = inFlight.removeValue(forKey: key)
                if let image { cache.setObject(image, forKey: key as NSString) }
                else {
                    if empty.count >= 256 { empty.removeAll(keepingCapacity: true) }
                    empty.insert(key)
                }
                completion?(image)
            }
        }
    }

    private nonisolated static func render(_ node: Node, assets: [AssetID: ImageAsset], workingSpace: ColorProfile,
                                           pixels: Double) -> CGImage? {
        let bounds = node.visualBounds
        let extent = max(bounds.width, bounds.height)
        guard !bounds.isNull, extent.isFinite, extent > 0 else { return nil }
        let side = extent * 1.125
        guard side.isFinite else { return nil }
        let region = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        var artwork = node
        artwork.isVisible = true
        let document = VectaCore.Document(artboards: [], layers: [VectaCore.Layer(name: "", children: [artwork])], assets: assets,
                                          colorSettings: ColorSettings(rgbProfile: workingSpace))
        guard let image = QuartzRenderer.image(of: document, options: ArtworkRenderOptions(region: region, scale: pixels / side))
        else { return nil }
        guard let display = try? workingSpace.resolved(as: .rgb).managedDisplay else { return image }
        return display.image(image) ?? image
    }
}
