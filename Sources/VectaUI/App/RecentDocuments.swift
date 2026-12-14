// File ▸ Open Recent and the Start window's list. Mirrors into NSDocumentController so the Dock menu shows the
// same files. Thumbnails: Vecta documents are drawn by our own renderer off the main thread; other formats use
// Quick Look.
import AppKit
import Observation
import QuickLookThumbnailing
import VectaCore
import VectaIO
import VectaRender

@Observable
@MainActor
public final class RecentDocuments {
    /// The app's list. Tests install an instance on their own defaults so they never touch the user's.
    public internal(set) static var shared = RecentDocuments()
    public private(set) var urls: [URL]
    static let key = "vecta.recentDocuments"
    static let limit = 12
    @ObservationIgnored private let defaults: any ShellSettingsStore
    @ObservationIgnored let mirrorsToSystem: Bool

    init(defaults: any ShellSettingsStore = ShellDefaults.store, mirrorsToSystem: Bool = true) {
        self.defaults = defaults
        self.mirrorsToSystem = mirrorsToSystem
        urls = (defaults.stringArray(forKey: Self.key) ?? []).map { URL(fileURLWithPath: $0) }
    }

    public func add(_ url: URL) {
        urls.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
        urls.insert(url, at: 0)
        if urls.count > Self.limit { urls.removeLast(urls.count - Self.limit) }
        save()
        if mirrorsToSystem { NSDocumentController.shared.noteNewRecentDocumentURL(url) }
    }

    /// Drops a file that no longer exists (an open that failed because it moved).
    public func removeIfMissing(_ url: URL) {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        remove(url)
    }

    /// Start window ▸ Remove from Recents. The file itself is untouched.
    public func remove(_ url: URL) {
        urls.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
        save()
        guard mirrorsToSystem else { return }
        let controller = NSDocumentController.shared
        controller.clearRecentDocuments(nil)
        for u in urls.reversed() { controller.noteNewRecentDocumentURL(u) }
    }

    public func clear() {
        urls.removeAll()
        save()
        if mirrorsToSystem { NSDocumentController.shared.clearRecentDocuments(nil) }
    }

    /// Undo for `clear()`: puts `cleared` back after anything opened since, newest first.
    public func restore(_ cleared: [URL]) {
        var merged = urls
        for u in cleared where !merged.contains(where: { $0.standardizedFileURL == u.standardizedFileURL }) {
            merged.append(u)
        }
        urls = Array(merged.prefix(Self.limit))
        save()
        guard mirrorsToSystem else { return }
        let controller = NSDocumentController.shared
        controller.clearRecentDocuments(nil)
        for u in urls.reversed() { controller.noteNewRecentDocumentURL(u) }
    }

    private func save() { defaults.set(urls.map(\.path), forKey: Self.key) }
}

/// Thumbnails for the Start window, cached by file and modification date.
@MainActor
enum DocumentThumbnails {
    private static var cache: [String: NSImage] = [:]

    static func cached(_ url: URL) -> NSImage? { cache[key(url)] }

    static func thumbnail(for url: URL, size: CGSize, scale: CGFloat) async -> NSImage? {
        let k = key(url)
        if let hit = cache[k] { return hit }
        let image: NSImage?
        if DocumentFormat(url: url) == .vecta {
            image = await Task.detached(priority: .utility) { renderVecta(url, size: size, scale: scale) }.value
                .map { NSImage(cgImage: $0, size: .zero) }
        } else {
            let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: scale, representationTypes: .thumbnail)
            image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
        }
        if let image {
            if cache.count > 64 { cache.removeAll() }
            cache[k] = image
        }
        return image
    }

    private static func key(_ url: URL) -> String {
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return url.path + "|" + String(date?.timeIntervalSinceReferenceDate ?? 0)
    }

    /// The first artboard (or all artwork) of a Vecta document, on a white board.
    nonisolated static func renderVecta(_ url: URL, size: CGSize, scale: CGFloat) -> CGImage? {
        guard let document = try? DocumentIO.read(from: url).document else { return nil }
        let region = document.artboards.first?.frame ?? document.artworkBounds
        guard !region.isNull, region.width > 0, region.height > 0 else { return nil }
        let fit = min(size.width / region.width, size.height / region.height) * scale
        let options = ArtworkRenderOptions(region: region, scale: Double(fit),
                                           background: document.artboards.first?.background ?? .white)
        return try? ArtworkRasterizer.image(of: document, options: options)
    }
}
