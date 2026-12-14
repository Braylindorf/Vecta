import CoreGraphics
import VectaCore

extension PDFImporter {
    static func makeOperatorTable() -> CGPDFOperatorTableRef? {
        guard let table = CGPDFOperatorTableCreate() else { return nil }
        CGPDFOperatorTableSetCallback(table, "q") { PDFStreamParser.dispatch("q", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "Q") { PDFStreamParser.dispatch("Q", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "cm") { PDFStreamParser.dispatch("cm", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "m") { PDFStreamParser.dispatch("m", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "l") { PDFStreamParser.dispatch("l", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "c") { PDFStreamParser.dispatch("c", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "v") { PDFStreamParser.dispatch("v", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "y") { PDFStreamParser.dispatch("y", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "h") { PDFStreamParser.dispatch("h", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "re") { PDFStreamParser.dispatch("re", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "f") { PDFStreamParser.dispatch("f", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "F") { PDFStreamParser.dispatch("F", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "f*") { PDFStreamParser.dispatch("f*", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "B") { PDFStreamParser.dispatch("B", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "B*") { PDFStreamParser.dispatch("B*", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "b") { PDFStreamParser.dispatch("b", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "b*") { PDFStreamParser.dispatch("b*", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "S") { PDFStreamParser.dispatch("S", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "s") { PDFStreamParser.dispatch("s", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "n") { PDFStreamParser.dispatch("n", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "W") { PDFStreamParser.dispatch("W", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "W*") { PDFStreamParser.dispatch("W*", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "g") { PDFStreamParser.dispatch("g", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "G") { PDFStreamParser.dispatch("G", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "rg") { PDFStreamParser.dispatch("rg", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "RG") { PDFStreamParser.dispatch("RG", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "k") { PDFStreamParser.dispatch("k", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "K") { PDFStreamParser.dispatch("K", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "cs") { PDFStreamParser.dispatch("cs", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "CS") { PDFStreamParser.dispatch("CS", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "sc") { PDFStreamParser.dispatch("sc", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "SC") { PDFStreamParser.dispatch("SC", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "scn") { PDFStreamParser.dispatch("scn", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "SCN") { PDFStreamParser.dispatch("SCN", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "w") { PDFStreamParser.dispatch("w", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "J") { PDFStreamParser.dispatch("J", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "j") { PDFStreamParser.dispatch("j", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "M") { PDFStreamParser.dispatch("M", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "d") { PDFStreamParser.dispatch("d", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "gs") { PDFStreamParser.dispatch("gs", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "sh") { PDFStreamParser.dispatch("sh", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "Do") { PDFStreamParser.dispatch("Do", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "BT") { PDFStreamParser.dispatch("BT", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "ET") { PDFStreamParser.dispatch("ET", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "Tf") { PDFStreamParser.dispatch("Tf", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "Tj") { PDFStreamParser.dispatch("Tj", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "TJ") { PDFStreamParser.dispatch("TJ", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "Td") { PDFStreamParser.dispatch("Td", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "TD") { PDFStreamParser.dispatch("TD", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "Tm") { PDFStreamParser.dispatch("Tm", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "T*") { PDFStreamParser.dispatch("T*", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "Tc") { PDFStreamParser.dispatch("Tc", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "Tw") { PDFStreamParser.dispatch("Tw", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "Tz") { PDFStreamParser.dispatch("Tz", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "TL") { PDFStreamParser.dispatch("TL", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "Tr") { PDFStreamParser.dispatch("Tr", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "Ts") { PDFStreamParser.dispatch("Ts", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "'") { PDFStreamParser.dispatch("'", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "\"") { PDFStreamParser.dispatch("\"", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "BI") { PDFStreamParser.dispatch("BI", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "EI") { PDFStreamParser.dispatch("EI", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "BMC") { PDFStreamParser.dispatch("BMC", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "BDC") { PDFStreamParser.dispatch("BDC", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "EMC") { PDFStreamParser.dispatch("EMC", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "MP") { PDFStreamParser.dispatch("MP", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "DP") { PDFStreamParser.dispatch("DP", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "BX") { PDFStreamParser.dispatch("BX", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "EX") { PDFStreamParser.dispatch("EX", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "ri") { PDFStreamParser.dispatch("ri", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "i") { PDFStreamParser.dispatch("i", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "d0") { PDFStreamParser.dispatch("d0", $0, $1) }
        CGPDFOperatorTableSetCallback(table, "d1") { PDFStreamParser.dispatch("d1", $0, $1) }
        return table
    }
}

extension PDFStreamParser {
    static func dispatch(_ op: String, _ scanner: CGPDFScannerRef, _ info: UnsafeMutableRawPointer?) {
        guard let info else { return }
        let parser = Unmanaged<PDFStreamParser>.fromOpaque(info).takeUnretainedValue()
        guard parser.importer.remainingOperators > 0, parser.importer.remainingNodes > 0 else {
            parser.importer.warn("The PDF is too complex. Some artwork was skipped.")
            CGPDFScannerStop(scanner)
            return
        }
        parser.importer.remainingOperators -= 1
        parser.handle(op, scanner)
    }

    static func popNumbers(_ scanner: CGPDFScannerRef, count: Int) -> [CGFloat]? {
        var values = [CGFloat](repeating: 0, count: count)
        for index in values.indices.reversed() {
            guard CGPDFScannerPopNumber(scanner, &values[index]), values[index].isFinite, abs(values[index]) <= 1e12 else { return nil }
        }
        return values
    }

    static func popName(_ scanner: CGPDFScannerRef) -> String? {
        var value: UnsafePointer<CChar>?
        guard CGPDFScannerPopName(scanner, &value), let value else { return nil }
        return String(cString: value)
    }

    private func handle(_ op: String, _ scanner: CGPDFScannerRef) {
        func numbers(_ count: Int) -> [CGFloat]? { Self.popNumbers(scanner, count: count) }
        func scalar() -> CGFloat? { numbers(1)?.first }
        switch op {
        case "q":
            guard saved.count < 256 else {
                importer.warn("Part of an excessively nested PDF content stream was skipped.")
                CGPDFScannerStop(scanner)
                return
            }
            saved.append((state, scope))
        case "Q":
            if let restored = saved.popLast() { (state, scope) = restored }
        case "cm":
            if let a = numbers(6) {
                let t = PDFObject.transform(a).concatenating(state.transform)
                guard [t.a, t.b, t.c, t.d, t.tx, t.ty].allSatisfy({ $0.isFinite && abs($0) <= 1e15 }) else {
                    importer.warn("An invalid PDF transform was ignored.")
                    return
                }
                state.transform = t
            }
        case "m":
            if let a = numbers(2) { path.move(to: point(a[0], a[1])); pathHasPoint = true }
        case "l":
            if let a = numbers(2), pathHasPoint { path.addLine(to: point(a[0], a[1])) }
        case "c":
            if let a = numbers(6), pathHasPoint {
                path.addCurve(to: point(a[4], a[5]), control1: point(a[0], a[1]), control2: point(a[2], a[3]))
            }
        case "v":
            if let a = numbers(4), pathHasPoint {
                path.addCurve(to: point(a[2], a[3]), control1: path.currentPoint, control2: point(a[0], a[1]))
            }
        case "y":
            if let a = numbers(4), pathHasPoint {
                let end = point(a[2], a[3])
                path.addCurve(to: end, control1: point(a[0], a[1]), control2: end)
            }
        case "h":
            if pathHasPoint { path.closeSubpath() }
        case "re":
            if let a = numbers(4) { path.addPath(rectangle(a)); pathHasPoint = true }
        case "W", "W*": pendingClip = op == "W*" ? .evenOdd : .nonZero
        case "f", "F", "f*", "B", "B*", "b", "b*", "S", "s", "n":
            finishPath(fill: ["f", "F", "f*", "B", "B*", "b", "b*"].contains(op),
                       stroke: ["B", "B*", "b", "b*", "S", "s"].contains(op),
                       rule: op.hasSuffix("*") ? .evenOdd : .nonZero, close: ["b", "b*", "s"].contains(op))
        case "g", "G", "rg", "RG", "k", "K":
            let name = op.count == 2 ? "DeviceRGB" : (op.lowercased() == "k" ? "DeviceCMYK" : "DeviceGray")
            if let space = deviceSpace(name), let a = numbers(space.count) {
                setColor(a, space: space, stroke: op == op.uppercased())
            }
        case "cs", "CS":
            if let name = Self.popName(scanner) { setColorSpace(name, stroke: op == "CS") }
        case "sc", "SC", "scn", "SCN":
            let stroke = op == op.uppercased()
            let ink = stroke ? state.stroke : state.fill
            if ink.pattern, let name = Self.popName(scanner) {
                setPattern(name, stroke: stroke)
            } else if let count = ink.space?.count, let a = numbers(count) {
                setColor(a, stroke: stroke)
            }
        case "w": if let a = scalar(), a >= 0 { state.width = a }
        case "J": if let a = scalar() { setCap(a) }
        case "j": if let a = scalar() { setJoin(a) }
        case "M": if let a = scalar(), a >= 1 { state.miter = a }
        case "d":
            if let phase = scalar() {
                var array: CGPDFArrayRef?
                if CGPDFScannerPopArray(scanner, &array), let array, let a = PDFObject.numbers(array) { setDash(a, phase: phase) }
            }
        case "gs": if let name = Self.popName(scanner) { applyState(name) }
        case "Do": if let name = Self.popName(scanner) { drawXObject(name) }
        case "sh": if let name = Self.popName(scanner) { drawShading(name) }
        case "BT", "ET", "Tf", "Tj", "TJ", "Td", "TD", "Tm", "T*", "Tc", "Tw", "Tz", "TL", "Tr", "Ts", "'", "\"":
            textOperator(op, scanner)
        case "BI", "EI":
            importer.warn("Inline PDF images were skipped.")
        case "ri", "i", "MP", "DP", "BMC", "BDC", "d0", "d1":
            let count = ["DP", "BDC", "d0"].contains(op) ? 2 : (op == "d1" ? 6 : 1)
            for _ in 0..<count { var operand: CGPDFObjectRef?; _ = CGPDFScannerPopObject(scanner, &operand) }
        default: break
        }
    }
}
