import CoreGraphics
import Foundation
import VectaCore

enum PDFObject {
    static func object(_ dictionary: CGPDFDictionaryRef, _ key: String) -> CGPDFObjectRef? {
        var value: CGPDFObjectRef?
        return CGPDFDictionaryGetObject(dictionary, key, &value) ? value : nil
    }

    static func dictionary(_ object: CGPDFObjectRef?) -> CGPDFDictionaryRef? {
        guard let object else { return nil }
        var value: CGPDFDictionaryRef?
        return CGPDFObjectGetValue(object, .dictionary, &value) ? value : nil
    }

    static func stream(_ object: CGPDFObjectRef?) -> CGPDFStreamRef? {
        guard let object else { return nil }
        var value: CGPDFStreamRef?
        return CGPDFObjectGetValue(object, .stream, &value) ? value : nil
    }

    static func array(_ object: CGPDFObjectRef?) -> CGPDFArrayRef? {
        guard let object else { return nil }
        var value: CGPDFArrayRef?
        return CGPDFObjectGetValue(object, .array, &value) ? value : nil
    }

    static func name(_ object: CGPDFObjectRef?) -> String? {
        guard let object else { return nil }
        var value: UnsafePointer<CChar>?
        guard CGPDFObjectGetValue(object, .name, &value), let value else { return nil }
        return String(cString: value)
    }

    static func number(_ object: CGPDFObjectRef?) -> CGFloat? {
        guard let object else { return nil }
        var value: CGPDFReal = 0
        if CGPDFObjectGetValue(object, .real, &value), value.isFinite { return value }
        var integer: CGPDFInteger = 0
        return CGPDFObjectGetValue(object, .integer, &integer) ? CGFloat(integer) : nil
    }

    static func bool(_ object: CGPDFObjectRef?) -> Bool? {
        guard let object else { return nil }
        var value: CGPDFBoolean = 0
        return CGPDFObjectGetValue(object, .boolean, &value) ? value != 0 : nil
    }

    static func string(_ object: CGPDFObjectRef?) -> CGPDFStringRef? {
        guard let object else { return nil }
        var value: CGPDFStringRef?
        return CGPDFObjectGetValue(object, .string, &value) ? value : nil
    }

    static func item(_ array: CGPDFArrayRef, _ index: Int) -> CGPDFObjectRef? {
        guard index >= 0, index < CGPDFArrayGetCount(array) else { return nil }
        var value: CGPDFObjectRef?
        return CGPDFArrayGetObject(array, index, &value) ? value : nil
    }

    static func numbers(_ object: CGPDFObjectRef?, limit: Int = 4096) -> [CGFloat]? {
        guard let array = array(object) else { return nil }
        return numbers(array, limit: limit)
    }

    static func numbers(_ array: CGPDFArrayRef, limit: Int = 4096) -> [CGFloat]? {
        let count = CGPDFArrayGetCount(array)
        guard count <= limit else { return nil }
        var result: [CGFloat] = []
        for index in 0..<count {
            var value: CGPDFReal = 0
            guard CGPDFArrayGetNumber(array, index, &value), value.isFinite else { return nil }
            result.append(value)
        }
        return result
    }

    static func transform(_ values: [CGFloat]) -> CGAffineTransform {
        CGAffineTransform(a: values[0], b: values[1], c: values[2], d: values[3], tx: values[4], ty: values[5])
    }
}

struct PDFColorSpace {
    let space: CGColorSpace
    let profile: ColorProfile?
    private let spot: Spot?
    private let grayInk: Bool
    var count: Int { spot == nil ? space.numberOfComponents : 1 }

    private struct Spot {
        let name: String
        let recipe: [Double]
        let function: PDFFunction
    }

    private static let graySpace = CGColorSpaceCreateDeviceGray()
    private static let rgbSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private static let cmykSpace = CGColorSpace(name: CGColorSpace.genericCMYK) ?? CGColorSpaceCreateDeviceCMYK()
    static var gray: PDFColorSpace { PDFColorSpace(space: graySpace, grayInk: true) }
    static var rgb: PDFColorSpace { PDFColorSpace(space: rgbSpace) }
    static var cmyk: PDFColorSpace { PDFColorSpace(space: cmykSpace) }

    init(space: CGColorSpace, profile: ColorProfile? = nil, grayInk: Bool = false) {
        self.space = space
        self.profile = profile
        self.grayInk = grayInk
        spot = nil
    }

    private init(alternate: PDFColorSpace, spot: Spot) {
        space = alternate.space
        profile = alternate.profile
        grayInk = false
        self.spot = spot
    }

    static func cmykProfile(in stream: CGPDFStreamRef) -> ColorProfile? {
        var format = CGPDFDataFormat.raw
        guard let data = CGPDFStreamCopyData(stream, &format) as Data?, format == .raw,
              let profile = try? ColorProfile.validated(iccData: data, as: .cmyk) else { return nil }
        return (try? ColorProfile.genericCMYK.resolved().data) == data ? .genericCMYK : profile
    }

    init?(name: String) {
        switch name {
        case "DeviceGray", "G": self = .gray
        case "DeviceRGB", "RGB": self = .rgb
        case "DeviceCMYK", "CMYK": self = .cmyk
        default: return nil
        }
    }

    init?(_ object: CGPDFObjectRef?, depth: Int = 0) {
        guard depth < 8 else { return nil }
        if let name = PDFObject.name(object) { self.init(name: name); return }
        guard let array = PDFObject.array(object) else { return nil }
        let argument = PDFObject.item(array, 1)
        switch PDFObject.name(PDFObject.item(array, 0)) {
        case "ICCBased":
            guard let stream = PDFObject.stream(argument), let dict = CGPDFStreamGetDictionary(stream),
                  let components = PDFObject.number(PDFObject.object(dict, "N")) else { return nil }
            let fallback: PDFColorSpace
            switch components {
            case 1: fallback = .gray
            case 3: fallback = .rgb
            case 4: fallback = .cmyk
            default: return nil
            }
            if components == 4 {
                if let profile = Self.cmykProfile(in: stream), let space = profile.cgColorSpace {
                    self.init(space: space, profile: profile)
                } else {
                    self = .cmyk
                }
                return
            }
            var format = CGPDFDataFormat.raw
            if let icc = CGPDFStreamCopyData(stream, &format), let profile = CGColorSpace(iccData: icc),
               profile.numberOfComponents == fallback.count {
                self.init(space: profile)
            } else {
                self = fallback
            }
        case "Separation":
            guard let name = PDFObject.name(argument),
                  let alternate = PDFColorSpace(PDFObject.item(array, 2), depth: depth + 1),
                  alternate.count == 4, alternate.space.model == .cmyk,
                  let function = PDFFunction(PDFObject.item(array, 3), outputs: 4) else { return nil }
            let recipe = function.evaluate(1).map { min(max($0, 0), 1) }
            self.init(alternate: alternate, spot: Spot(name: name, recipe: recipe, function: function))
        case "CalRGB", "CalGray":
            guard let dictionary = PDFObject.dictionary(argument),
                  let white = PDFObject.numbers(PDFObject.object(dictionary, "WhitePoint")), white.count == 3 else { return nil }
            let black = PDFObject.numbers(PDFObject.object(dictionary, "BlackPoint")) ?? []
            let blackPoint = black.count == 3 ? black : [0, 0, 0]
            if PDFObject.name(PDFObject.item(array, 0)) == "CalRGB" {
                let gamma = PDFObject.numbers(PDFObject.object(dictionary, "Gamma")) ?? []
                let matrix = PDFObject.numbers(PDFObject.object(dictionary, "Matrix")) ?? []
                let calibrated = CGColorSpace(calibratedRGBWhitePoint: white, blackPoint: blackPoint,
                                              gamma: gamma.count == 3 ? gamma : [1, 1, 1],
                                              matrix: matrix.count == 9 ? matrix : [1, 0, 0, 0, 1, 0, 0, 0, 1])
                self.init(space: calibrated ?? Self.rgb.space)
            } else {
                let gamma = PDFObject.number(PDFObject.object(dictionary, "Gamma")) ?? 1
                self.init(space: CGColorSpace(calibratedGrayWhitePoint: white, blackPoint: blackPoint,
                                              gamma: gamma) ?? Self.gray.space)
            }
        case "Indexed", "I":
            guard let base = PDFColorSpace(argument, depth: depth + 1), let last = PDFObject.number(PDFObject.item(array, 2)),
                  (0...255).contains(last), last.rounded() == last else { return nil }
            let lookup = PDFObject.item(array, 3)
            let length = (Int(last) + 1) * base.count
            let colors: [UInt8]
            if let string = PDFObject.string(lookup), let bytes = CGPDFStringGetBytePtr(string),
               CGPDFStringGetLength(string) >= length {
                colors = Array(UnsafeBufferPointer(start: bytes, count: length))
            } else if let stream = PDFObject.stream(lookup) {
                var format = CGPDFDataFormat.raw
                guard let bytes = CGPDFStreamCopyData(stream, &format) as Data?, bytes.count >= length else { return nil }
                colors = Array(bytes.prefix(length))
            } else { return nil }
            guard let indexed = CGColorSpace(indexedBaseSpace: base.space, last: Int(last), colorTable: colors) else { return nil }
            self.init(space: indexed)
        default: return nil
        }
    }

    var initialColor: RGBAColor {
        let components: [CGFloat]
        if spot != nil { components = [1] }
        else if count == 4 { components = [0, 0, 0, 1] }
        else { components = Array(repeating: 0, count: count) }
        return color(components) ?? .black
    }

    func approximatesSpotTint(_ tint: Double) -> Bool {
        guard let spot else { return false }
        let t = min(max(tint, 0), 1)
        return zip(spot.function.evaluate(t), spot.recipe).contains { abs($0 - $1 * t) > 1e-6 }
    }

    func color(_ components: [CGFloat]) -> RGBAColor? {
        guard components.count == count else { return nil }
        let values = space.model == .indexed ? components : components.map { min(max($0, 0), 1) }
        // The importer resolves the document's press profile after reading all pages, then
        // refreshes these previews together. The original ink values never go through RGB.
        if let spot {
            if spot.name == "None" { return .clear }
            let r = spot.recipe
            let inks = InkComponents.spot(name: spot.name, tint: values[0], c: r[0], m: r[1], y: r[2], k: r[3])
            return RGBAColor(inks: inks, preview: .black)
        }
        if space.model == .cmyk { return RGBAColor(inks: .cmyk(c: values[0], m: values[1], y: values[2], k: values[3]), preview: .black) }
        if grayInk { return RGBAColor(inks: .gray(k: 1 - values[0]), preview: RGBAColor(white: values[0])) }
        guard let source = CGColor(colorSpace: space, components: values + [1]),
              let converted = source.converted(to: Self.rgb.space, intent: .relativeColorimetric, options: nil),
              let rgb = converted.components, rgb.count >= 3 else { return nil }
        return RGBAColor(r: rgb[0], g: rgb[1], b: rgb[2])
    }
}
