import CoreGraphics
import Foundation

/// Evaluates the one-input functions used by axial and radial PDF shadings.
struct PDFFunction {
    let evaluate: (Double) -> [Double]
    let breakpoints: [Double]

    init?(_ object: CGPDFObjectRef?, outputs: Int, depth: Int = 0) {
        guard depth < 8, (1...4).contains(outputs) else { return nil }
        let stream = PDFObject.stream(object)
        guard let dictionary = PDFObject.dictionary(object) ?? stream.flatMap(CGPDFStreamGetDictionary) else { return nil }
        func value(_ key: String) -> CGPDFObjectRef? { PDFObject.object(dictionary, key) }
        func numbers(_ key: String) -> [Double]? { PDFObject.numbers(value(key))?.map(Double.init) }
        let domain = numbers("Domain") ?? [0, 1]
        guard domain.count == 2, domain[0] <= domain[1] else { return nil }
        let range = numbers("Range")
        let raw: (Double) -> [Double]
        var points: [Double] = []

        switch PDFObject.number(value("FunctionType")) {
        case 2:
            let start = numbers("C0") ?? [0], end = numbers("C1") ?? [1]
            guard start.count == outputs, end.count == outputs,
                  let exponent = PDFObject.number(value("N")), exponent > 0 else { return nil }
            raw = { input in zip(start, end).map { a, b in a + pow(input, exponent) * (b - a) } }
        case 3:
            guard let functions = PDFObject.array(value("Functions")), let bounds = numbers("Bounds"),
                  let encoding = numbers("Encode"), !bounds.isEmpty || CGPDFArrayGetCount(functions) == 1,
                  bounds == bounds.sorted(), bounds.allSatisfy({ $0 >= domain[0] && $0 <= domain[1] }),
                  bounds.count < 64, CGPDFArrayGetCount(functions) == bounds.count + 1,
                  encoding.count == (bounds.count + 1) * 2 else { return nil }
            let parts = (0...bounds.count).compactMap {
                PDFFunction(PDFObject.item(functions, $0), outputs: outputs, depth: depth + 1)
            }
            guard parts.count == bounds.count + 1 else { return nil }
            let edges = [domain[0]] + bounds + [domain[1]]
            points = bounds
            for index in parts.indices where encoding[index * 2] != encoding[index * 2 + 1] {
                let start = encoding[index * 2], end = encoding[index * 2 + 1]
                for point in parts[index].breakpoints {
                    let position = (point - start) / (end - start)
                    if position > 0, position < 1 {
                        points.append(edges[index] + position * (edges[index + 1] - edges[index]))
                    }
                }
            }
            raw = { input in
                let i = bounds.firstIndex { input < $0 } ?? bounds.count
                let span = edges[i + 1] - edges[i]
                let fraction = span > 0 ? (input - edges[i]) / span : 0
                return parts[i].evaluate(encoding[2 * i] + fraction * (encoding[2 * i + 1] - encoding[2 * i]))
            }
        case 0:
            guard let stream, let size = numbers("Size"), size.count == 1, (1...8192).contains(size[0]),
                  size[0].rounded() == size[0], let bits = PDFObject.number(value("BitsPerSample")),
                  [1, 2, 4, 8, 12, 16, 24, 32].contains(bits),
                  (PDFObject.number(value("Order")) ?? 1) == 1, let range, range.count == outputs * 2 else { return nil }
            let count = Int(size[0]), bitWidth = Int(bits)
            let encoding = numbers("Encode") ?? [0, Double(count - 1)]
            let decoding = numbers("Decode") ?? range
            var format = CGPDFDataFormat.raw
            guard encoding.count == 2, decoding.count == range.count,
                  let data = CGPDFStreamCopyData(stream, &format) as Data?, format == .raw,
                  data.count >= (count * outputs * bitWidth + 7) / 8 else { return nil }
            let maximum = Double((UInt64(1) << bitWidth) - 1)
            var samples: [[Double]] = []
            var bit = 0
            for _ in 0..<count {
                var sample: [Double] = []
                for j in 0..<outputs {
                    var packed: UInt64 = 0
                    for _ in 0..<bitWidth {
                        packed = packed << 1 | UInt64((data[bit / 8] >> (7 - bit % 8)) & 1)
                        bit += 1
                    }
                    sample.append(decoding[2 * j] + Double(packed) / maximum * (decoding[2 * j + 1] - decoding[2 * j]))
                }
                samples.append(sample)
            }
            if count > 1, encoding[0] != encoding[1] {
                points = (0..<count).compactMap { i in
                    let u = (Double(i) - encoding[0]) / (encoding[1] - encoding[0])
                    return (0...1).contains(u) ? domain[0] + u * (domain[1] - domain[0]) : nil
                }
            }
            raw = { input in
                let span = domain[1] - domain[0]
                let u = span > 0 ? (input - domain[0]) / span : 0
                let index = min(max(encoding[0] + u * (encoding[1] - encoding[0]), 0), Double(count - 1))
                let i = Int(index)
                return zip(samples[i], samples[min(i + 1, count - 1)]).map { a, b in a + (b - a) * (index - Double(i)) }
            }
        default: return nil
        }
        evaluate = { input in
            let values = raw(min(max(input, domain[0]), domain[1]))
            return values.enumerated().map { index, value in
                let value = value.isFinite ? value : 0
                guard let range, range.count == outputs * 2 else { return value }
                return min(max(value, range[index * 2]), range[index * 2 + 1])
            }
        }
        breakpoints = points
    }
}
