import Foundation

struct StrokeDash {
    var start: Double
    var end: Double
}

enum StrokeDashes {
    static func runs(length: Double, pattern input: [Double], phase: Double) -> [StrokeDash] {
        guard input.allSatisfy({ $0.isFinite && $0 >= 0 }), input.contains(where: { $0 > 0 }) else {
            return [StrokeDash(start: 0, end: length)]
        }
        let pattern = input.count.isMultiple(of: 2) ? input : input + input
        // Zero gaps leave the pen down, including across a pattern boundary. Coalescing them
        // upfront also avoids walking periods that cannot change the result.
        let period = pattern.reduce(0, +)
        guard period.isFinite, period > 0 else { return [StrokeDash(start: 0, end: length)] }
        if stride(from: 1, to: pattern.count, by: 2).allSatisfy({ pattern[$0] == 0 }) {
            return [StrokeDash(start: 0, end: length)]
        }

        var offset = phase.isFinite ? phase.truncatingRemainder(dividingBy: period) : 0
        if offset < 0 { offset += period }
        var cursor = -offset, result: [StrokeDash] = []
        let precision = max(length.ulp * 4, period * 2e-14)
        while cursor <= length {
            let cycleStart = cursor
            for (i, width) in pattern.enumerated() {
                let next = cursor + width
                if i.isMultiple(of: 2), next >= 0, cursor <= length,
                   width == 0 || next > 0 && cursor < length || length == 0 && cursor <= 0 && next > 0 {
                    let start = max(0, cursor), end = min(length, next)
                    if let previous = result.last, start <= previous.end + precision {
                        result[result.count - 1].end = max(previous.end, end)
                    } else {
                        result.append(StrokeDash(start: start, end: end))
                    }
                }
                cursor = next
            }
            // A period smaller than the representable spacing cannot advance the cursor.
            if cursor <= cycleStart { break }
        }
        return result
    }
}
