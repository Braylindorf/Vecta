// Complete SVG 1.1 / SVG 2 path `d` grammar parser and `points` parser.
import CoreGraphics
import Foundation
import VectaCore

enum SVGPathParser {
    /// Parses an SVG `d` attribute into a `VectorPath`.
    ///
    /// Supports every SVG command (`M/m`, `L/l`, `H/h`, `V/v`, `C/c`, `S/s`, `Q/q`, `T/t`, `A/a`, `Z/z`),
    /// implicit repeats, missing separators (`10-20`, `.5.5`, `1e-5-2`), single-digit arc flags (`10`),
    /// quadratic-to-cubic elevation, and exact W3C F.6.5-F.6.6 elliptical arc conversion.
    static func parsePath(_ d: String) -> VectorPath {
        var scanner = SVGNumberScanner(d)
        var subpaths: [Subpath] = []
        var currentAnchors: [Anchor] = []
        var hasOpenSubpath = false

        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var lastCommand: UInt8 = 0
        var lastCubicControl = CGPoint.zero
        var lastQuadControl = CGPoint.zero

        func flushSubpath(closed: Bool) {
            guard hasOpenSubpath, !currentAnchors.isEmpty else {
                hasOpenSubpath = false
                currentAnchors = []
                return
            }
            var anchors = currentAnchors
            if closed, anchors.count > 1,
               let first = anchors.first, let last = anchors.last,
               abs(last.point.x - first.point.x) < 1e-9,
               abs(last.point.y - first.point.y) < 1e-9 {
                if last.hasHandleIn {
                    anchors[0].handleIn = last.handleIn
                }
                anchors.removeLast()
            }
            subpaths.append(Subpath(anchors: anchors, isClosed: closed))
            currentAnchors = []
            hasOpenSubpath = false
        }

        func ensureSubpathStarted() {
            if !hasOpenSubpath {
                currentAnchors = [Anchor(current)]
                subpathStart = current
                hasOpenSubpath = true
            }
        }

        func appendLine(to p: CGPoint) {
            ensureSubpathStarted()
            currentAnchors.append(Anchor(p))
            current = p
        }

        func appendCubic(c1: CGPoint, c2: CGPoint, to p: CGPoint) {
            ensureSubpathStarted()
            let lastIdx = currentAnchors.count - 1
            currentAnchors[lastIdx].handleOut = c1
            currentAnchors.append(Anchor(point: p, handleIn: c2, handleOut: p, kind: .corner))
            current = p
        }

        var command: UInt8 = 0

        while true {
            scanner.skipWhitespaceAndComma()
            guard let byte = scanner.peekByte() else { break }

            if isCommandLetter(byte) {
                command = byte
                scanner.index += 1
            } else if command == 0 {
                // Invalid leading token before any command; stop safely.
                break
            }

            switch command {
            case 77, 109: // 'M', 'm'
                let relative = (command == 109)
                guard let x = scanner.nextNumber(), let y = scanner.nextNumber() else { return VectorPath(subpaths: subpaths) }
                flushSubpath(closed: false)
                let p = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                current = p
                subpathStart = p
                currentAnchors = [Anchor(p)]
                hasOpenSubpath = true
                lastCommand = command
                // Subsequent coordinate pairs after M/m are implicit L/l.
                command = relative ? 108 : 76

            case 76, 108: // 'L', 'l'
                let relative = (command == 108)
                guard let x = scanner.nextNumber(), let y = scanner.nextNumber() else { break }
                let p = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                appendLine(to: p)
                lastCommand = command

            case 72, 104: // 'H', 'h'
                let relative = (command == 104)
                guard let x = scanner.nextNumber() else { break }
                let p = CGPoint(x: relative ? current.x + x : x, y: current.y)
                appendLine(to: p)
                lastCommand = command

            case 86, 118: // 'V', 'v'
                let relative = (command == 118)
                guard let y = scanner.nextNumber() else { break }
                let p = CGPoint(x: current.x, y: relative ? current.y + y : y)
                appendLine(to: p)
                lastCommand = command

            case 67, 99: // 'C', 'c'
                let relative = (command == 99)
                guard let x1 = scanner.nextNumber(), let y1 = scanner.nextNumber(),
                      let x2 = scanner.nextNumber(), let y2 = scanner.nextNumber(),
                      let x = scanner.nextNumber(), let y = scanner.nextNumber() else { break }
                let c1 = relative ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                let c2 = relative ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                let p = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                appendCubic(c1: c1, c2: c2, to: p)
                lastCubicControl = c2
                lastCommand = command

            case 83, 115: // 'S', 's'
                let relative = (command == 115)
                guard let x2 = scanner.nextNumber(), let y2 = scanner.nextNumber(),
                      let x = scanner.nextNumber(), let y = scanner.nextNumber() else { break }
                let isPrevCubic = (lastCommand == 67 || lastCommand == 99 || lastCommand == 83 || lastCommand == 115)
                let c1 = isPrevCubic
                    ? CGPoint(x: 2 * current.x - lastCubicControl.x, y: 2 * current.y - lastCubicControl.y)
                    : current
                let c2 = relative ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                let p = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                if isPrevCubic, hasOpenSubpath, !currentAnchors.isEmpty {
                    currentAnchors[currentAnchors.count - 1].kind = .smooth
                }
                appendCubic(c1: c1, c2: c2, to: p)
                lastCubicControl = c2
                lastCommand = command

            case 81, 113: // 'Q', 'q'
                let relative = (command == 113)
                guard let x1 = scanner.nextNumber(), let y1 = scanner.nextNumber(),
                      let x = scanner.nextNumber(), let y = scanner.nextNumber() else { break }
                let q = relative ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                let p = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                let c1 = CGPoint(x: current.x + (q.x - current.x) * (2.0 / 3.0),
                                 y: current.y + (q.y - current.y) * (2.0 / 3.0))
                let c2 = CGPoint(x: p.x + (q.x - p.x) * (2.0 / 3.0),
                                 y: p.y + (q.y - p.y) * (2.0 / 3.0))
                appendCubic(c1: c1, c2: c2, to: p)
                lastQuadControl = q
                lastCommand = command

            case 84, 116: // 'T', 't'
                let relative = (command == 116)
                guard let x = scanner.nextNumber(), let y = scanner.nextNumber() else { break }
                let isPrevQuad = (lastCommand == 81 || lastCommand == 113 || lastCommand == 84 || lastCommand == 116)
                let q = isPrevQuad
                    ? CGPoint(x: 2 * current.x - lastQuadControl.x, y: 2 * current.y - lastQuadControl.y)
                    : current
                let p = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                let c1 = CGPoint(x: current.x + (q.x - current.x) * (2.0 / 3.0),
                                 y: current.y + (q.y - current.y) * (2.0 / 3.0))
                let c2 = CGPoint(x: p.x + (q.x - p.x) * (2.0 / 3.0),
                                 y: p.y + (q.y - p.y) * (2.0 / 3.0))
                appendCubic(c1: c1, c2: c2, to: p)
                lastQuadControl = q
                lastCommand = command

            case 65, 97: // 'A', 'a'
                let relative = (command == 97)
                guard let rx = scanner.nextNumber(), let ry = scanner.nextNumber(),
                      let xAxisRotation = scanner.nextNumber(),
                      let largeArc = scanner.nextFlag(), let sweep = scanner.nextFlag(),
                      let x = scanner.nextNumber(), let y = scanner.nextNumber() else { break }
                let end = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                let cubics = arcToCubics(from: current, to: end, rx: rx, ry: ry,
                                         xAxisRotationDegrees: xAxisRotation, largeArc: largeArc, sweep: sweep)
                if cubics.isEmpty {
                    if current != end { appendLine(to: end) }
                } else {
                    for seg in cubics {
                        appendCubic(c1: seg.c1, c2: seg.c2, to: seg.p3)
                    }
                }
                lastCommand = command

            case 90, 122: // 'Z', 'z'
                flushSubpath(closed: true)
                current = subpathStart
                lastCommand = command
                // After Z, no implicit parameter repeats without a new command letter.
                command = 0

            default:
                break
            }
        }

        flushSubpath(closed: false)
        return VectorPath(subpaths: subpaths)
    }

    /// Parses SVG `<polyline>` / `<polygon>` `points` attribute into a list of `CGPoint`.
    static func parsePoints(_ raw: String) -> [CGPoint] {
        var scanner = SVGNumberScanner(raw)
        var pts: [CGPoint] = []
        while let x = scanner.nextNumber(), let y = scanner.nextNumber() {
            pts.append(CGPoint(x: x, y: y))
        }
        return pts
    }

    /// Converts an SVG elliptical arc (W3C SVG 1.1 Implementation Notes F.6.5 & F.6.6) into cubic Bézier segments.
    static func arcToCubics(from p1: CGPoint, to p2: CGPoint, rx rawRx: Double, ry rawRy: Double,
                            xAxisRotationDegrees: Double, largeArc: Bool, sweep: Bool) -> [CubicSegment] {
        guard abs(p1.x - p2.x) > 1e-12 || abs(p1.y - p2.y) > 1e-12 else { return [] }
        var rx = abs(rawRx)
        var ry = abs(rawRy)
        guard rx > 1e-12, ry > 1e-12 else {
            return [CubicSegment(p0: p1, c1: p1, c2: p2, p3: p2)]
        }

        let phi = xAxisRotationDegrees * .pi / 180.0
        let cosPhi = cos(phi)
        let sinPhi = sin(phi)

        // Step 1: Compute (x1', y1')
        let dx2 = (p1.x - p2.x) * 0.5
        let dy2 = (p1.y - p2.y) * 0.5
        let x1p = cosPhi * dx2 + sinPhi * dy2
        let y1p = -sinPhi * dx2 + cosPhi * dy2

        // Ensure radii are large enough (F.6.6.3)
        let rxSq = rx * rx
        let rySq = ry * ry
        let x1pSq = x1p * x1p
        let y1pSq = y1p * y1p
        let lambda = x1pSq / rxSq + y1pSq / rySq
        if lambda > 1.0 {
            let scale = sqrt(lambda)
            rx *= scale
            ry *= scale
        }

        // Step 2: Compute (cx', cy')
        let rx2 = rx * rx
        let ry2 = ry * ry
        let num = max(0.0, rx2 * ry2 - rx2 * y1pSq - ry2 * x1pSq)
        let den = rx2 * y1pSq + ry2 * x1pSq
        let coef = (largeArc == sweep ? -1.0 : 1.0) * (den > 1e-18 ? sqrt(num / den) : 0.0)
        let cxp = coef * (rx * y1p / ry)
        let cyp = coef * (-ry * x1p / rx)

        // Step 3: Compute center (cx, cy) in original coordinates
        let cx = cosPhi * cxp - sinPhi * cyp + (p1.x + p2.x) * 0.5
        let cy = sinPhi * cxp + cosPhi * cyp + (p1.y + p2.y) * 0.5

        // Step 4: Compute theta1 and deltaTheta
        func vectorAngle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double {
            let dot = ux * vx + uy * vy
            let mag = hypot(ux, uy) * hypot(vx, vy)
            guard mag > 1e-18 else { return 0 }
            let angle = acos(clamp(dot / mag, -1.0, 1.0))
            return (ux * vy - uy * vx) < 0 ? -angle : angle
        }

        let ux = (x1p - cxp) / rx
        let uy = (y1p - cyp) / ry
        let vx = (-x1p - cxp) / rx
        let vy = (-y1p - cyp) / ry

        let theta1 = vectorAngle(1, 0, ux, uy)
        var deltaTheta = vectorAngle(ux, uy, vx, vy)
        if !sweep && deltaTheta > 0 { deltaTheta -= 2.0 * .pi }
        else if sweep && deltaTheta < 0 { deltaTheta += 2.0 * .pi }

        // Split into segments of at most 90 degrees
        let segmentCount = max(1, Int(ceil(abs(deltaTheta) / (.pi * 0.5))))
        let delta = deltaTheta / Double(segmentCount)
        let alpha = (4.0 / 3.0) * tan(delta * 0.25)

        func mapPoint(_ x: Double, _ y: Double) -> CGPoint {
            let sx = x * rx
            let sy = y * ry
            return CGPoint(x: cosPhi * sx - sinPhi * sy + cx, y: sinPhi * sx + cosPhi * sy + cy)
        }

        var segments: [CubicSegment] = []
        segments.reserveCapacity(segmentCount)
        var t1 = theta1
        var prev = p1
        for segIdx in 0..<segmentCount {
            let t2 = t1 + delta
            let cos1 = cos(t1), sin1 = sin(t1)
            let cos2 = cos(t2), sin2 = sin(t2)
            let c1 = mapPoint(cos1 - alpha * sin1, sin1 + alpha * cos1)
            let c2 = mapPoint(cos2 + alpha * sin2, sin2 - alpha * cos2)
            let end = (segIdx == segmentCount - 1) ? p2 : mapPoint(cos2, sin2)
            segments.append(CubicSegment(p0: prev, c1: c1, c2: c2, p3: end))
            prev = end
            t1 = t2
        }
        return segments
    }

    private static func isCommandLetter(_ b: UInt8) -> Bool {
        switch b {
        case 65, 67, 72, 76, 77, 81, 83, 84, 86, 90, // A C H L M Q S T V Z
             97, 99, 104, 108, 109, 113, 115, 116, 118, 122: // a c h l m q s t v z
            true
        default:
            false
        }
    }
}
