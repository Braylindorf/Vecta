// The app icon as an image for the Start window and the About panel: the default (untinted) artwork, so it
// looks the same whether or not the app runs from a bundle.
import AppKit

@MainActor
enum AppIcon {
    /// The icon artwork, or the system's application icon when the resource can't be found.
    static let image: NSImage = {
        if let url = resourceBundle?.url(forResource: "AppIcon", withExtension: "png"), let image = NSImage(contentsOf: url) {
            image.size = NSSize(width: 128, height: 128)
            image.accessibilityDescription = "Vecta"
            return image
        }
        return NSImage(named: NSImage.applicationIconName) ?? NSImage()
    }()

    /// VectaUI's resources. In the app they are in `Contents/Resources`; `swift run` and tests find them beside
    /// the build products. SwiftPM's own `Bundle.module` looks beside the `.app` instead, where a signed bundle
    /// can't hold them, and traps when it can't find them, so it is never used here.
    static let resourceBundle: Bundle? = {
        let name = "Vecta_VectaUI.bundle"
        var candidates: [URL] = []
        if let resources = Bundle.main.resourceURL { candidates.append(resources.appendingPathComponent(name)) }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent(name))
        if let executableFolder = Bundle.main.executableURL?.deletingLastPathComponent() {
            candidates.append(executableFolder.appendingPathComponent(name))
        }
        // Code linked into a test bundle: the resource bundle sits beside it in the build folder.
        candidates.append(Bundle(for: ResourceAnchor.self).bundleURL.deletingLastPathComponent().appendingPathComponent(name))
        return candidates.lazy.compactMap { Bundle(url: $0) }.first
    }()

    /// Application ▸ About Vecta with the icon artwork.
    static func showAboutPanel() {
        NSApp.orderFrontStandardAboutPanel(options: [.applicationIcon: image, .applicationName: "Vecta"])
        NSApp.activate()
    }
}

/// Finds the bundle VectaUI's code was linked into.
private final class ResourceAnchor {}
