// OWNER: lead (contract).
import CoreGraphics
import Foundation
import ImageIO

public struct AssetID: Sendable, Hashable, Codable, CustomStringConvertible {
    public var raw: UInt64
    public init(raw: UInt64) { self.raw = raw }
    public static func make() -> AssetID { AssetID(raw: UInt64.random(in: 1...UInt64.max)) }
    public var description: String { String(raw, radix: 36) }
    public init(from decoder: any Decoder) throws { raw = try decoder.singleValueContainer().decode(UInt64.self) }
    public func encode(to encoder: any Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(raw) }
}

/// An embedded image file: the original encoded bytes (PNG, JPEG, TIFF, HEIC…) and a lazily decoded image.
public final class ImageAsset: @unchecked Sendable {
    public let id: AssetID
    /// The file bytes exactly as imported, so saving never recompresses.
    public let data: Data
    public let pixelSize: CGSize
    private let lock = NSLock()
    private var decoded: CGImage?

    public init?(id: AssetID = .make(), data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Double, let h = props[kCGImagePropertyPixelHeight] as? Double
        else { return nil }
        self.id = id; self.data = data
        let orientation = (props[kCGImagePropertyOrientation] as? UInt32) ?? 1
        pixelSize = orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// The decoded image with EXIF orientation applied. Decoded once, on first use.
    public var cgImage: CGImage? {
        lock.lock(); defer { lock.unlock() }
        if let decoded { return decoded }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(pixelSize.width, pixelSize.height), kCGImageSourceShouldCacheImmediately: true,
        ]
        decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
        return decoded
    }
}
