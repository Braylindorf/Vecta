import CoreGraphics
import CoreText
import VectaCore

struct PDFTextStyle {
    var font: PDFFont?
    var name = ""
    var size: CGFloat = 12
    var characterSpacing: CGFloat = 0
    var wordSpacing: CGFloat = 0
    var horizontalScale: CGFloat = 1
    var leading: CGFloat = 0
    var rise: CGFloat = 0
    var mode = 0
}

extension PDFStreamParser {
    func textOperator(_ op: String, _ scanner: CGPDFScannerRef) {
        func numbers(_ count: Int) -> [CGFloat]? { Self.popNumbers(scanner, count: count) }
        func nextLine() { moveText(x: 0, y: -state.text.leading) }
        func string() {
            var value: CGPDFStringRef?
            if CGPDFScannerPopString(scanner, &value), let value { show(value) }
        }
        switch op {
        case "BT":
            textMatrix = .identity
            lineMatrix = .identity
            textClip = CGMutablePath()
            usesTextClip = false
        case "ET":
            if usesTextClip { clip(textClip, rule: .nonZero) }
        case "Tf":
            guard let size = numbers(1)?.first, let name = Self.popName(scanner) else { return }
            state.text.size = size
            state.text.name = name
            if let dictionary = PDFObject.dictionary(resource("Font", name)) {
                if let font = importer.fonts[dictionary] { state.text.font = font }
                else {
                    let font = PDFFont(dictionary)
                    importer.fonts[dictionary] = font
                    state.text.font = font
                }
            } else { state.text.font = nil }
        case "Tm":
            if let a = numbers(6) {
                textMatrix = PDFObject.transform(a)
                lineMatrix = textMatrix
            }
        case "Td", "TD":
            if let a = numbers(2) {
                if op == "TD" { state.text.leading = -a[1] }
                moveText(x: a[0], y: a[1])
            }
        case "T*": nextLine()
        case "Tj": string()
        case "'": nextLine(); string()
        case "\"":
            var value: CGPDFStringRef?
            if CGPDFScannerPopString(scanner, &value), let value, let a = numbers(2) {
                state.text.wordSpacing = a[0]
                state.text.characterSpacing = a[1]
                nextLine()
                show(value)
            }
        case "TJ":
            var array: CGPDFArrayRef?
            if CGPDFScannerPopArray(scanner, &array), let array {
                let count = CGPDFArrayGetCount(array)
                guard count <= 65_536 else { importer.warn("An excessively long PDF text run was skipped."); return }
                for index in 0..<count {
                    let item = PDFObject.item(array, index)
                    if let value = PDFObject.string(item) { show(value) }
                    else if let adjustment = PDFObject.number(item) {
                        advanceText(-adjustment * state.text.size * state.text.horizontalScale / 1000)
                    }
                }
            }
        case "Tc": if let n = numbers(1)?.first { state.text.characterSpacing = n }
        case "Tw": if let n = numbers(1)?.first { state.text.wordSpacing = n }
        case "Tz": if let n = numbers(1)?.first { state.text.horizontalScale = n / 100 }
        case "TL": if let n = numbers(1)?.first { state.text.leading = n }
        case "Ts": if let n = numbers(1)?.first { state.text.rise = n }
        case "Tr": if let n = numbers(1)?.first, (0...7).contains(n) { state.text.mode = Int(n) }
        default: break
        }
    }

    private func moveText(x: CGFloat, y: CGFloat) {
        lineMatrix = CGAffineTransform(translationX: x, y: y).concatenating(lineMatrix)
        textMatrix = lineMatrix
    }

    private func advanceText(_ x: CGFloat) {
        textMatrix = CGAffineTransform(translationX: x, y: 0).concatenating(textMatrix)
    }

    private func show(_ string: CGPDFStringRef) {
        let text = state.text
        guard text.size != 0, text.horizontalScale != 0, !scope.bounds.isNull else { return }
        guard abs(text.size) <= 1e5 else {
            importer.warn("Text with an invalid size was skipped.")
            return
        }
        guard let font = text.font, let installed = font.font, !font.vertical, let chars = font.characters(string) else {
            if text.mode != 3 {
                let name = text.font?.displayName ?? text.name
                importer.warn("Text using “\(name)” was skipped because its font or character encoding could not be recovered.")
            }
            return
        }
        if chars.isEmpty { return }
        if text.wordSpacing != 0 {
            // PDF applies word spacing only to the single-byte space code.
            var start = chars.startIndex
            for i in chars.indices where chars[i].isSingleByteSpace {
                emit(Array(chars[start...i]), font: font, name: CTFontCopyPostScriptName(installed) as String)
                advanceText(text.wordSpacing * text.horizontalScale)
                start = i + 1
            }
            if start < chars.endIndex {
                emit(Array(chars[start...]), font: font, name: CTFontCopyPostScriptName(installed) as String)
            }
        } else {
            emit(chars, font: font, name: CTFontCopyPostScriptName(installed) as String)
        }
    }

    private func emit(_ chars: [PDFFont.Character], font: PDFFont, name: String) {
        let text = state.text
        defer {
            let advance = font.advance(chars) * text.size / 1000 + Double(chars.count) * text.characterSpacing
            advanceText(advance * text.horizontalScale)
        }
        let mode = text.mode % 4
        guard mode != 3 || text.mode >= 4 else { return }
        let direction: CGFloat = text.size < 0 ? -1 : 1
        let scale = text.horizontalScale * direction
        let offset = CGAffineTransform(a: scale, b: 0, c: 0, d: -direction, tx: 0, ty: text.rise)
        let transform = offset.concatenating(textMatrix).concatenating(state.transform)
        let style = CharacterStyle(fontName: name, size: abs(text.size), tracking: text.characterSpacing * 1000 / text.size)
        let content = TextContent(runs: [TextRun(chars.map(\.text).joined(), style: style)], transform: transform)
        if text.mode >= 4 {
            textClip.addPath(TextLayout.cached(for: content).outlines.cgPath)
            usesTextClip = true
        }
        if mode != 3 {
            let filled = mode == 0 || mode == 2
            let stroked = mode == 1 || mode == 2
            let lineScale = hypot(state.transform.a, state.transform.b)
            let stroke = Stroke(state.stroke.paint, width: state.width * lineScale, cap: state.cap, join: state.join,
                                miterLimit: state.miter, dashes: state.dashes.map { $0 * lineScale },
                                dashPhase: state.phase * lineScale, opacity: state.stroke.opacity)
            let appearance = Appearance(fills: filled ? [Fill(state.fill.paint, opacity: state.fill.opacity)] : [],
                                        strokes: stroked ? [stroke] : [])
            var node = Node(content: .text(content), appearance: appearance)
            node.blendMode = state.blendMode
            append(node)
        }
    }
}
