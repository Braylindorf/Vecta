import Foundation

/// The degree-five stationarity polynomial is the largest polynomial used by the curve kernels.
/// Inline storage keeps root isolation allocation-free.
struct UnitRoots {
    private var values = SIMD8<Double>.zero
    private(set) var count = 0

    subscript(index: Int) -> Double { values[index] }

    mutating func append(_ root: Double) {
        guard count < 8, count == 0 || root - values[count - 1] > 2e-13 else { return }
        values[count] = root
        count += 1
    }

    var array: [Double] { (0..<count).map { values[$0] } }
}

enum UnitPolynomial {
    static func evaluate(_ coefficients: SIMD8<Double>, degree: Int, at t: Double) -> Double {
        var result = coefficients[degree]
        for i in (0..<degree).reversed() { result = coefficients[i].addingProduct(result, t) }
        return result
    }

    /// Isolate each monotone interval using the derivative's roots. Testing those boundaries also
    /// finds even-multiplicity roots that have no sign change.
    static func roots(_ coefficients: SIMD8<Double>, degree proposedDegree: Int) -> UnitRoots {
        var scale = 0.0
        for i in 0...proposedDegree { scale = max(scale, abs(coefficients[i])) }
        guard scale > 0, scale.isFinite else { return UnitRoots() }
        let c = coefficients / scale
        var degree = proposedDegree
        while degree > 0 && abs(c[degree]) < 8 * Double.ulpOfOne { degree -= 1 }

        var result = UnitRoots()
        if degree == 0 { return result }
        if degree == 1 {
            let root = -c[0] / c[1]
            appendClamped(root, to: &result)
            return result
        }

        if degree == 2 {
            let a = c[2], b = c[1], d = c[0]
            let discriminant = (b * b).addingProduct(-4 * a, d)
            let roundoff = 8 * Double.ulpOfOne * (b * b + abs(4 * a * d))
            if discriminant < -roundoff { return result }
            let root = sqrt(max(0, discriminant))
            if root == 0 {
                appendClamped(-b / (2 * a), to: &result)
            } else {
                let q = -0.5 * (b + copysign(root, b))
                let first = q / a, second = d / q
                appendClamped(min(first, second), to: &result)
                appendClamped(max(first, second), to: &result)
            }
            return result
        }

        var derivative = SIMD8<Double>.zero
        for i in 1...degree { derivative[i - 1] = Double(i) * c[i] }
        let turning = roots(derivative, degree: degree - 1)
        var low = 0.0
        var fLow = c[0]
        let epsilon = 8 * Double.ulpOfOne * Double(degree)
        if abs(fLow) <= epsilon { result.append(0) }
        for i in 0...turning.count {
            let high = i == turning.count ? 1 : turning[i]
            guard high > low else { continue }
            let fHigh = evaluate(c, degree: degree, at: high)
            if (fLow < 0 && fHigh > 0) || (fLow > 0 && fHigh < 0) {
                var a = low, b = high
                for _ in 0..<46 {
                    let mid = (a + b) / 2
                    let f = evaluate(c, degree: degree, at: mid)
                    if f == 0 { a = mid; b = mid; break }
                    if (f < 0) == (fLow < 0) { a = mid } else { b = mid }
                }
                result.append((a + b) / 2)
            }
            if abs(fHigh) <= epsilon { result.append(high) }
            low = high
            fLow = fHigh
        }
        return result
    }

    private static func appendClamped(_ root: Double, to result: inout UnitRoots) {
        if root >= -2e-14 && root <= 1 + 2e-14 { result.append(max(0, min(1, root))) }
    }

}
