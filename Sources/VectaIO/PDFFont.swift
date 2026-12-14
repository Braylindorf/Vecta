import CoreGraphics
import CoreText
import Foundation

struct PDFFont {
    let displayName: String
    let font: CTFont?
    let unicode: PDFUnicodeMap?
    let encoding: String?
    let differences: [UInt8: String]
    let widths: [CGFloat]
    let firstCode: Int
    let cidWidths: [Int: CGFloat]
    let defaultWidth: CGFloat?
    let vertical: Bool

    init(_ dictionary: CGPDFDictionaryRef) {
        func value(_ key: String) -> CGPDFObjectRef? { PDFObject.object(dictionary, key) }
        let base = PDFObject.name(value("BaseFont")) ?? "Unnamed font"
        let parts = base.split(separator: "+", maxSplits: 1)
        displayName = parts.count == 2 && parts[0].count == 6 && parts[0].allSatisfy(\.isUppercase) ? String(parts[1]) : base
        let subtype = PDFObject.name(value("Subtype"))
        let candidate = CTFontCreateWithName(displayName as CFString, 1000, nil)
        let isType3 = subtype == "Type3"
        if !isType3, (CTFontCopyPostScriptName(candidate) as String).caseInsensitiveCompare(displayName) == .orderedSame {
            font = candidate
        } else { font = nil }
        let encodingDict = PDFObject.dictionary(value("Encoding"))
        let encodingName = PDFObject.name(value("Encoding")) ?? encodingDict.flatMap { PDFObject.name(PDFObject.object($0, "BaseEncoding")) }
        vertical = encodingName?.hasSuffix("-V") ?? false
        encoding = subtype == "Type0" || displayName == "Symbol" || displayName == "ZapfDingbats"
            ? nil : (encodingName ?? "StandardEncoding")
        unicode = PDFObject.stream(value("ToUnicode")).flatMap(PDFUnicodeMap.init)
        let simple = PDFObject.numbers(value("Widths")) ?? []
        widths = simple
        let first = PDFObject.number(value("FirstChar")) ?? 0
        firstCode = (0...255).contains(first) ? Int(first) : 0

        var glyphNames: [UInt8: String] = [:]
        let names = encodingDict.flatMap { PDFObject.array(PDFObject.object($0, "Differences")) }
        if let names, CGPDFArrayGetCount(names) <= 1024 {
            var code = 256
            for index in 0..<CGPDFArrayGetCount(names) {
                let item = PDFObject.item(names, index)
                if let number = PDFObject.number(item), (0...255).contains(number) {
                    code = Int(number)
                } else if code < 256, let name = PDFObject.name(item) {
                    glyphNames[UInt8(code)] = name
                    code += 1
                }
            }
        }
        differences = glyphNames

        var advance: CGFloat?
        var compositeWidths: [Int: CGFloat] = [:]
        if let descendants = PDFObject.array(value("DescendantFonts")),
           let cid = PDFObject.dictionary(PDFObject.item(descendants, 0)) {
            advance = PDFObject.number(PDFObject.object(cid, "DW")) ?? 1000
            if let entries = PDFObject.array(PDFObject.object(cid, "W")) {
                let count = min(CGPDFArrayGetCount(entries), 8192)
                var i = 0
                while i + 1 < count {
                    guard let start = PDFObject.number(PDFObject.item(entries, i)), (0...65535).contains(start) else { break }
                    if let widths = PDFObject.numbers(PDFObject.item(entries, i + 1)) {
                        for (offset, width) in widths.enumerated() { compositeWidths[Int(start) + offset] = width }
                        i += 2
                    } else if i + 2 < count,
                              let end = PDFObject.number(PDFObject.item(entries, i + 1)), (start...65535).contains(end),
                              let width = PDFObject.number(PDFObject.item(entries, i + 2)) {
                        for code in Int(start)...Int(end) { compositeWidths[code] = width }
                        i += 3
                    } else { break }
                    if compositeWidths.count > 65536 { break }
                }
            }
        }
        cidWidths = compositeWidths
        let descriptor = PDFObject.dictionary(value("FontDescriptor"))
        defaultWidth = advance ?? descriptor.flatMap { PDFObject.number(PDFObject.object($0, "MissingWidth")) }
    }

    struct Character {
        let text: String
        let code: Int
        let isSingleByteSpace: Bool
    }

    func characters(_ value: CGPDFStringRef) -> [Character]? {
        let count = CGPDFStringGetLength(value)
        guard count <= 65_536 else { return nil }
        guard count > 0 else { return [] }
        guard let bytes = CGPDFStringGetBytePtr(value) else { return nil }
        var output: [Character] = []
        var index = 0
        while index < count {
            var matched = false
            if let unicode {
                for length in unicode.lengths where index + length <= count {
                    let code = (index..<index + length).reduce(UInt32(0)) { ($0 << 8) | UInt32(bytes[$1]) }
                    if let text = unicode.entries[PDFUnicodeMap.key(code, length: length)] {
                        output.append(Character(text: text, code: Int(code), isSingleByteSpace: length == 1 && code == 32))
                        index += length
                        matched = true
                        break
                    }
                }
            }
            if matched { continue }
            let byte = bytes[index]
            guard let encoding, let text = decode(byte, encoding: encoding) else { return nil }
            output.append(Character(text: text, code: Int(byte), isSingleByteSpace: byte == 32))
            index += 1
        }
        return output
    }

    private func decode(_ byte: UInt8, encoding: String) -> String? {
        if let name = differences[byte] { return Self.glyphName(name) }
        switch encoding {
        case "WinAnsiEncoding": return String(data: Data([byte]), encoding: .windowsCP1252)
        case "MacRomanEncoding": return String(data: Data([byte]), encoding: .macOSRoman)
        case "StandardEncoding":
            if byte == 39 { return "’" }
            if byte == 96 { return "‘" }
            if (32...126).contains(byte) { return String(UnicodeScalar(byte)) }
            return Self.standard[byte]
        default: return nil
        }
    }

    func advance(_ characters: [Character]) -> CGFloat {
        guard let font else { return 0 }
        return characters.reduce(0) { sum, character in
            let offset = character.code - firstCode
            if widths.indices.contains(offset) { return sum + widths[offset] }
            if let width = cidWidths[character.code] ?? defaultWidth { return sum + width }
            let attributed = NSAttributedString(string: character.text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
            ])
            return sum + CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed), nil, nil, nil))
        }
    }

    private static func glyphName(_ name: String) -> String? {
        let base = name.split(separator: ".", maxSplits: 1).first.map(String.init) ?? name
        if base.count == 1 { return base }
        if let known = glyphs[base] { return known }
        if base.hasPrefix("uni"), base.count > 3, (base.count - 3).isMultiple(of: 4) {
            let hex = Array(base.dropFirst(3))
            let parts = stride(from: 0, to: hex.count, by: 4).compactMap { UInt16(String(hex[$0..<$0 + 4]), radix: 16) }
            if parts.count * 4 == hex.count { return String(decoding: parts, as: UTF16.self) }
        }
        if base.hasPrefix("u"), let value = UInt32(base.dropFirst(), radix: 16), let scalar = UnicodeScalar(value) {
            return String(scalar)
        }
        let accents = ["acute": "\u{301}", "grave": "\u{300}", "circumflex": "\u{302}", "tilde": "\u{303}",
                       "dieresis": "\u{308}", "ring": "\u{30A}", "cedilla": "\u{327}", "caron": "\u{30C}"]
        for (suffix, mark) in accents where base.hasSuffix(suffix) && base.count == suffix.count + 1 {
            return (String(base.prefix(1)) + mark).precomposedStringWithCanonicalMapping
        }
        return nil
    }

    private static let glyphs: [String: String] = [
        "space": " ", "exclam": "!", "quotedbl": "\"", "numbersign": "#", "dollar": "$", "percent": "%",
        "ampersand": "&", "quotesingle": "'", "parenleft": "(", "parenright": ")", "asterisk": "*", "plus": "+",
        "comma": ",", "hyphen": "-", "period": ".", "slash": "/", "zero": "0", "one": "1", "two": "2", "three": "3",
        "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9", "colon": ":", "semicolon": ";",
        "less": "<", "equal": "=", "greater": ">", "question": "?", "at": "@", "bracketleft": "[", "bracketright": "]",
        "backslash": "\\", "underscore": "_", "braceleft": "{", "braceright": "}", "bar": "|", "asciitilde": "~",
        "fi": "ﬁ", "fl": "ﬂ", "ff": "ﬀ", "ffi": "ﬃ", "ffl": "ﬄ", "Euro": "€", "bullet": "•", "ellipsis": "…",
        "quoteleft": "‘", "quoteright": "’", "quotedblleft": "“", "quotedblright": "”", "endash": "–", "emdash": "—",
        "AE": "Æ", "ae": "æ", "OE": "Œ", "oe": "œ", "Oslash": "Ø", "oslash": "ø", "germandbls": "ß", "dotlessi": "ı",
    ]
    private static let standard: [UInt8: String] = [
        161: "¡", 162: "¢", 163: "£", 164: "⁄", 165: "¥", 166: "ƒ", 167: "§", 168: "¤", 169: "'",
        170: "“", 171: "«", 172: "‹", 173: "›", 174: "ﬁ", 175: "ﬂ", 177: "–", 178: "†", 179: "‡", 180: "·",
        182: "¶", 183: "•", 184: "‚", 185: "„", 186: "”", 187: "»", 188: "…", 189: "‰", 191: "¿",
        193: "`", 194: "´", 195: "ˆ", 196: "˜", 197: "¯", 198: "˘", 199: "˙", 200: "¨", 202: "˚", 203: "¸",
        205: "˝", 206: "˛", 207: "ˇ", 208: "—", 225: "Æ", 227: "ª", 232: "Ł", 233: "Ø", 234: "Œ",
        235: "º", 241: "æ", 245: "ı", 248: "ł", 249: "ø", 250: "œ", 251: "ß",
    ]
}

struct PDFUnicodeMap {
    let entries: [UInt64: String]
    let lengths: [Int]

    static func key(_ code: UInt32, length: Int) -> UInt64 { (UInt64(length) << 32) | UInt64(code) }

    init?(_ stream: CGPDFStreamRef) {
        var format = CGPDFDataFormat.raw
        guard let data = CGPDFStreamCopyData(stream, &format) as Data?, format == .raw, data.count <= 1_048_576,
              let source = String(data: data, encoding: .ascii),
              let regex = try? NSRegularExpression(pattern: "%[^\\r\\n]*|<[0-9A-Fa-f\\s]+>|\\[|\\]|[A-Za-z]+") else { return nil }
        let string = source as NSString
        let tokens = regex.matches(in: source, range: NSRange(location: 0, length: string.length)).compactMap { match -> String? in
            let token = string.substring(with: match.range)
            return token.hasPrefix("%") ? nil : token
        }
        func hex(_ token: String) -> String? {
            guard token.hasPrefix("<"), token.hasSuffix(">") else { return nil }
            let value = token.dropFirst().dropLast().filter { !$0.isWhitespace }
            return value.isEmpty || !value.count.isMultiple(of: 2) ? nil : value
        }
        func code(_ token: String) -> (UInt32, Int)? {
            guard let hex = hex(token), hex.count <= 8, let number = UInt32(hex, radix: 16) else { return nil }
            return (number, hex.count / 2)
        }
        func utf16(_ hex: String) -> String? {
            let chars = Array(hex)
            guard chars.count.isMultiple(of: 4), !chars.isEmpty else { return nil }
            let units = stride(from: 0, to: chars.count, by: 4).compactMap { UInt16(String(chars[$0..<$0 + 4]), radix: 16) }
            guard units.count * 4 == chars.count else { return nil }
            let text = String(decoding: units, as: UTF16.self)
            return text.contains("�") && !units.contains(0xFFFD) ? nil : text
        }
        var map: [UInt64: String] = [:]
        var sizes: Set<Int> = []
        var i = 0
        var mode = ""
        var budget = 65_536
        while i < tokens.count, budget > 0 {
            let token = tokens[i]
            if token == "beginbfchar" || token == "beginbfrange" { mode = token; i += 1; continue }
            if token == "endbfchar" || token == "endbfrange" { mode = ""; i += 1; continue }
            guard let (first, length) = code(token) else { i += 1; continue }
            if mode == "beginbfchar", i + 1 < tokens.count, let raw = hex(tokens[i + 1]), let text = utf16(raw) {
                map[Self.key(first, length: length)] = text
                sizes.insert(length)
                budget -= 1
                i += 2
            } else if mode == "beginbfrange", i + 2 < tokens.count,
                      let (last, endLength) = code(tokens[i + 1]), length == endLength, last >= first, last - first < 65_536 {
                i += 2
                if tokens[i] == "[" {
                    i += 1
                    for value in first...last where i < tokens.count && tokens[i] != "]" && budget > 0 {
                        if let raw = hex(tokens[i]), let text = utf16(raw) { map[Self.key(value, length: length)] = text }
                        i += 1
                        budget -= 1
                    }
                } else {
                    if let raw = hex(tokens[i]), raw.count >= 4, let low = UInt16(raw.suffix(4), radix: 16) {
                        for value in first...last where UInt32(low) + (value - first) <= UInt16.max && budget > 0 {
                            let target = String(raw.dropLast(4)) + String(format: "%04X", UInt32(low) + (value - first))
                            if let text = utf16(target) { map[Self.key(value, length: length)] = text }
                            budget -= 1
                        }
                    }
                    i += 1
                }
                sizes.insert(length)
            } else { i += 1 }
        }
        guard !map.isEmpty else { return nil }
        entries = map
        lengths = sizes.sorted(by: >)
    }
}
