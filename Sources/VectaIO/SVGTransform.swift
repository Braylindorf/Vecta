// SVG transforms, CSS length/unit conversion, viewBox and preserveAspectRatio mapping.
import CoreGraphics
import Foundation
import VectaCore

/// Viewport and font metrics used to resolve relative SVG lengths (`%`, `em`, `ex`, `rem`).
struct SVGUnitContext: Sendable {
    var viewportWidth: Double
    var viewportHeight: Double
    var fontSize: Double
    var rootFontSize: Double = 16

    var diagonalReference: Double {
        hypot(viewportWidth, viewportHeight) / sqrt(2.0)
    }
}

enum SVGLengthAxis: Sendable {
    case x
    case y
    case other
}

enum SVGUnits {
    /// Parses an SVG/CSS length into SVG user units (CSS px, where 1 CSS px = 1 Vecta document pt).
    ///
    /// Supported CSS units: unitless, `px`, `pt`, `pc`, `in`, `cm`, `mm`, `q`, `em`, `rem`, `ex`, `ch`, `%`.
    static func parseLength(_ raw: String?, axis: SVGLengthAxis = .other, context: SVGUnitContext) -> Double? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }

        let bytes = Array(s.utf8)
        var i = 0
        if i < bytes.count && (bytes[i] == 43 || bytes[i] == 45) { i += 1 }
        var hasDigit = false
        while i < bytes.count && bytes[i] >= 48 && bytes[i] <= 57 { i += 1; hasDigit = true }
        if i < bytes.count && bytes[i] == 46 {
            i += 1
            while i < bytes.count && bytes[i] >= 48 && bytes[i] <= 57 { i += 1; hasDigit = true }
        }
        guard hasDigit else { return nil }
        if i < bytes.count && (bytes[i] == 101 || bytes[i] == 69) {
            let save = i
            i += 1
            if i < bytes.count && (bytes[i] == 43 || bytes[i] == 45) { i += 1 }
            var expDigit = false
            while i < bytes.count && bytes[i] >= 48 && bytes[i] <= 57 { i += 1; expDigit = true }
            if !expDigit { i = save }
        }

        let numStr = String(decoding: bytes[0..<i], as: UTF8.self)
        guard let value = Double(numStr), value.isFinite else { return nil }
        let unit = String(decoding: bytes[i...], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        switch unit {
        case "", "px": return value
        case "pt": return value * (96.0 / 72.0)
        case "pc": return value * 16.0
        case "in": return value * 96.0
        case "cm": return value * (96.0 / 2.54)
        case "mm": return value * (96.0 / 25.4)
        case "q": return value * (96.0 / 101.6)
        case "em": return value * context.fontSize
        case "rem": return value * context.rootFontSize
        case "ex", "ch": return value * context.fontSize * 0.5
        case "%":
            let ref: Double = switch axis {
            case .x: context.viewportWidth
            case .y: context.viewportHeight
            case .other: context.diagonalReference
            }
            return value * 0.01 * ref
        default:
            return nil
        }
    }

    /// Parses a number or percentage into `0...1` (or raw value if unitless; e.g. gradient coordinates/offsets).
    static func parseFractionOrNumber(_ raw: String?, reference: Double = 1.0) -> Double? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasSuffix("%") {
            guard let v = Double(s.dropLast().trimmingCharacters(in: .whitespacesAndNewlines)), v.isFinite else { return nil }
            return v * 0.01 * reference
        }
        guard let v = Double(s), v.isFinite else { return nil }
        return v
    }

    /// Parses a list of whitespace- and/or comma-separated numbers.
    static func parseNumberList(_ raw: String) -> [Double] {
        var result: [Double] = []
        var scanner = SVGNumberScanner(raw)
        while let n = scanner.nextNumber() {
            result.append(n)
        }
        return result
    }
}

/// Fast, allocation-light scanner for SVG numeric lists, transforms, and path data.
struct SVGNumberScanner {
    let bytes: [UInt8]
    var index: Int = 0

    init(_ string: String) {
        self.bytes = Array(string.utf8)
    }

    var isAtEnd: Bool { index >= bytes.count }

    mutating func skipWhitespace() {
        while index < bytes.count, isWhitespace(bytes[index]) { index += 1 }
    }

    mutating func skipWhitespaceAndComma() {
        skipWhitespace()
        if index < bytes.count, bytes[index] == 44 { // ','
            index += 1
            skipWhitespace()
        }
    }

    mutating func peekByte() -> UInt8? {
        index < bytes.count ? bytes[index] : nil
    }

    /// Reads an SVG path arc flag (`0` or `1`) which requires no separator from adjacent tokens.
    mutating func nextFlag() -> Bool? {
        skipWhitespaceAndComma()
        guard index < bytes.count else { return nil }
        let b = bytes[index]
        if b == 48 { index += 1; return false } // '0'
        if b == 49 { index += 1; return true }  // '1'
        return nil
    }

    /// Reads the next floating-point number per SVG grammar (handles `10-20`, `.5.5`, `1e-5-2`).
    mutating func nextNumber() -> Double? {
        skipWhitespaceAndComma()
        guard index < bytes.count else { return nil }
        let start = index
        var i = index

        if i < bytes.count && (bytes[i] == 43 || bytes[i] == 45) { i += 1 }
        var hasDigits = false
        while i < bytes.count && bytes[i] >= 48 && bytes[i] <= 57 { i += 1; hasDigits = true }
        if i < bytes.count && bytes[i] == 46 {
            i += 1
            while i < bytes.count && bytes[i] >= 48 && bytes[i] <= 57 { i += 1; hasDigits = true }
        }
        guard hasDigits else { return nil }

        if i < bytes.count && (bytes[i] == 101 || bytes[i] == 69) {
            let expStart = i
            i += 1
            if i < bytes.count && (bytes[i] == 43 || bytes[i] == 45) { i += 1 }
            var expDigits = false
            while i < bytes.count && bytes[i] >= 48 && bytes[i] <= 57 { i += 1; expDigits = true }
            if !expDigits { i = expStart }
        }

        let slice = String(decoding: bytes[start..<i], as: UTF8.self)
        guard let value = Double(slice), value.isFinite else { return nil }
        index = i
        return value
    }

    private func isWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0C
    }
}

enum SVGTransform {
    /// Parses an SVG `transform` attribute (`matrix`, `translate`, `scale`, `rotate`, `skewX`, `skewY`).
    ///
    /// SVG applies transform lists right-to-left (`T1 T2` applies `T2` first, then `T1`).
    /// CoreGraphics `a.concatenating(b)` applies `a` first, then `b`, so `T1 T2` becomes `T2.concatenating(T1)`.
    static func parse(_ raw: String?) -> CGAffineTransform {
        guard let raw, !raw.isEmpty else { return .identity }
        var result = CGAffineTransform.identity
        let chars = Array(raw)
        var i = 0

        while i < chars.count {
            while i < chars.count && (chars[i].isWhitespace || chars[i] == ",") { i += 1 }
            if i >= chars.count { break }

            let nameStart = i
            while i < chars.count && chars[i].isLetter { i += 1 }
            let name = String(chars[nameStart..<i]).lowercased()

            while i < chars.count && chars[i].isWhitespace { i += 1 }
            guard i < chars.count && chars[i] == "(" else { break }
            i += 1
            let argsStart = i
            while i < chars.count && chars[i] != ")" { i += 1 }
            let argsStr = String(chars[argsStart..<i])
            if i < chars.count && chars[i] == ")" { i += 1 }

            let args = SVGUnits.parseNumberList(argsStr)
            let t: CGAffineTransform
            switch name {
            case "matrix":
                guard args.count >= 6 else { continue }
                t = CGAffineTransform(a: args[0], b: args[1], c: args[2], d: args[3], tx: args[4], ty: args[5])
            case "translate":
                guard args.count >= 1 else { continue }
                t = CGAffineTransform(translationX: args[0], y: args.count >= 2 ? args[1] : 0)
            case "scale":
                guard args.count >= 1 else { continue }
                let sx = args[0]
                let sy = args.count >= 2 ? args[1] : sx
                t = CGAffineTransform(scaleX: sx, y: sy)
            case "rotate":
                guard args.count >= 1 else { continue }
                let rad = args[0] * .pi / 180.0
                if args.count >= 3 {
                    t = CGAffineTransform(rotationAngle: rad).around(CGPoint(x: args[1], y: args[2]))
                } else {
                    t = CGAffineTransform(rotationAngle: rad)
                }
            case "skewx":
                guard args.count >= 1 else { continue }
                t = CGAffineTransform(a: 1, b: 0, c: tan(args[0] * .pi / 180.0), d: 1, tx: 0, ty: 0)
            case "skewy":
                guard args.count >= 1 else { continue }
                t = CGAffineTransform(a: 1, b: tan(args[0] * .pi / 180.0), c: 0, d: 1, tx: 0, ty: 0)
            default:
                continue
            }
            // Right-to-left SVG order: each subsequent transform `t` applies BEFORE `result`.
            result = t.concatenating(result)
        }
        return result
    }

    /// Parses an SVG `viewBox="minX minY width height"` rectangle.
    static func parseViewBox(_ raw: String?) -> CGRect? {
        guard let raw else { return nil }
        let nums = SVGUnits.parseNumberList(raw)
        guard nums.count == 4, nums[2] >= 0, nums[3] >= 0 else { return nil }
        return CGRect(x: nums[0], y: nums[1], width: nums[2], height: nums[3])
    }

    /// Computes the affine transform mapping `viewBox` into `viewport` per SVG `preserveAspectRatio`.
    static func viewBoxTransform(viewBox: CGRect, viewport: CGRect, preserveAspectRatio: String?) -> CGAffineTransform {
        guard viewBox.width > 0, viewBox.height > 0, viewport.width > 0, viewport.height > 0 else {
            return .identity
        }

        let tokens = (preserveAspectRatio ?? "xMidYMid meet")
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        var idx = 0
        if idx < tokens.count && tokens[idx] == "defer" { idx += 1 }
        let align = idx < tokens.count ? tokens[idx] : "xMidYMid"
        let meetOrSlice = (idx + 1) < tokens.count ? tokens[idx + 1] : "meet"

        var sx = viewport.width / viewBox.width
        var sy = viewport.height / viewBox.height

        if align != "none" {
            let s = meetOrSlice == "slice" ? max(sx, sy) : min(sx, sy)
            sx = s
            sy = s
        }

        var tx = viewport.minX - viewBox.minX * sx
        var ty = viewport.minY - viewBox.minY * sy

        if align != "none" {
            let extraX = viewport.width - viewBox.width * sx
            let extraY = viewport.height - viewBox.height * sy
            if align.hasPrefix("xMid") { tx += extraX * 0.5 }
            else if align.hasPrefix("xMax") { tx += extraX }
            if align.hasSuffix("YMid") { ty += extraY * 0.5 }
            else if align.hasSuffix("YMax") { ty += extraY }
        }

        return CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: tx, ty: ty)
    }

    /// True when `t` has non-uniform scale or shear (cannot scale a stroke uniformly without distortion).
    static func isNonUniformOrSheared(_ t: CGAffineTransform) -> Bool {
        let sx = hypot(t.a, t.b)
        let sy = hypot(t.c, t.d)
        guard sx > 1e-9, sy > 1e-9 else { return true }
        let scaleDiff = abs(sx - sy) / max(sx, sy)
        let dot = abs(t.a * t.c + t.b * t.d) / (sx * sy)
        return scaleDiff > 1e-3 || dot > 1e-3
    }
}
