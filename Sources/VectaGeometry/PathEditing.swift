import CoreGraphics
import Foundation

public extension VectorPath {
    /// Rounds corner anchors with circular fillets, clamping each radius to the space available on both sides.
    func roundingCorners(radius: Double) -> VectorPath {
        roundingCorners { _ in radius }
    }

    /// Rounds the specified corner anchors. An omitted or nonpositive radius leaves an anchor alone.
    func roundingCorners(radii: [AnchorIndex: Double]) -> VectorPath {
        roundingCorners { radii[$0] ?? 0 }
    }

    /// Adds an anchor halfway along the arc length of every existing segment, preserving the outline.
    func addingMidpointAnchors() -> VectorPath {
        var result = self
        for (si, subpath) in subpaths.enumerated() where subpath.hasFiniteGeometry {
            // Build in a single pass so dense contours do not shift their anchor storage on every insertion.
            guard subpath.segmentCount > 0 else { continue }
            var anchors: [Anchor] = []
            anchors.reserveCapacity(subpath.anchors.count + subpath.segmentCount)
            anchors.append(subpath.anchors[0])
            for i in 0..<subpath.segmentCount {
                let segment = subpath.segment(at: i)
                let length = segment.length
                let t = length > 0 ? CurveEngine.parameter(on: segment, at: length / 2, length: length) : 0.5
                let (left, right) = segment.split(at: t)
                anchors[anchors.count - 1].handleOut = left.c1
                anchors.append(Anchor(point: left.p3, handleIn: left.c2, handleOut: right.c1,
                                      kind: segment.isLine ? .corner : .smooth))
                let next = (i + 1) % subpath.anchors.count
                if next == 0 {
                    anchors[0].handleIn = right.c2
                } else {
                    var anchor = subpath.anchors[next]
                    anchor.handleIn = right.c2
                    anchors.append(anchor)
                }
            }
            result.subpaths[si] = Subpath(anchors: anchors, isClosed: subpath.isClosed)
        }
        return result
    }

    /// Changes an anchor to a corner or a smooth point. Corners keep both handles.
    /// Smooth points align existing handles and use one third of the adjacent chord for retracted handles.
    func settingAnchorKind(_ kind: Anchor.Kind, at index: AnchorIndex) -> VectorPath {
        guard subpaths.indices.contains(index.subpath) else { return self }
        let sub = subpaths[index.subpath], i = index.anchor
        guard sub.anchors.indices.contains(i), sub.hasFiniteGeometry else { return self }
        var result = self
        var anchor = self[index]
        anchor.kind = kind
        if kind == .smooth {
            let p = anchor.point.curveVector
            let previous = i > 0 || sub.isClosed ? sub.anchors[(i + sub.anchors.count - 1) % sub.anchors.count].point.curveVector : p
            let next = i + 1 < sub.anchors.count || sub.isClosed ? sub.anchors[(i + 1) % sub.anchors.count].point.curveVector : p
            let incoming = p - anchor.handleIn.curveVector, outgoing = anchor.handleOut.curveVector - p
            let a = incoming != .zero ? incoming.unit : (p - previous).unit
            let b = outgoing != .zero ? outgoing.unit : (next - p).unit
            let bisector = (a + b).unit
            let tangent = bisector != .zero ? bisector : (b != .zero ? b : a)
            let inLength = incoming != .zero ? incoming.magnitude : (p - previous).magnitude / 3
            let outLength = outgoing != .zero ? outgoing.magnitude : (next - p).magnitude / 3
            anchor.handleIn = (p - inLength * tangent).curvePoint
            anchor.handleOut = (p + outLength * tangent).curvePoint
        }
        result[index] = anchor
        return result
    }

    /// Removes an anchor, fitting a replacement cubic to its two neighboring segments when both exist.
    /// Removing an endpoint keeps the remaining outline. Contours with fewer than two anchors are removed.
    func removingAnchor(at index: AnchorIndex) -> VectorPath {
        guard subpaths.indices.contains(index.subpath) else { return self }
        var sub = subpaths[index.subpath]
        let i = index.anchor, count = sub.anchors.count
        guard sub.anchors.indices.contains(i), sub.hasFiniteGeometry else { return self }
        var result = self
        if count < 3 {
            result.subpaths.remove(at: index.subpath)
            return result
        }
        if sub.isClosed || (i > 0 && i + 1 < count) {
            let previous = (i + count - 1) % count, next = (i + 1) % count
            let curve = AnchorRefit.join(sub.segment(at: previous), sub.segment(at: i))
            sub.anchors[previous].handleOut = curve.c1
            sub.anchors[next].handleIn = curve.c2
        } else if i == 0 {
            sub.anchors[1].handleIn = sub.anchors[1].point
        } else {
            sub.anchors[i - 1].handleOut = sub.anchors[i - 1].point
        }
        sub.anchors.remove(at: i)
        result.subpaths[index.subpath] = sub
        return result
    }

    /// Joins two open contours end to end. Reverse either contour to select its other endpoint.
    /// Coincident endpoints share an anchor. A gap gets a straight connecting segment.
    func joiningOpenSubpaths(_ first: Int, _ second: Int, reversingFirst: Bool = false,
                             reversingSecond: Bool = false) -> VectorPath {
        guard first != second, subpaths.indices.contains(first), subpaths.indices.contains(second) else { return self }
        let a = reversingFirst ? subpaths[first].reversed() : subpaths[first]
        let b = reversingSecond ? subpaths[second].reversed() : subpaths[second]
        guard !a.isClosed, !b.isClosed, a.hasFiniteGeometry, b.hasFiniteGeometry,
              var end = a.anchors.last, var start = b.anchors.first else { return self }
        var joined = a.anchors
        joined.removeLast()
        if end.point == start.point {
            end.handleOut = start.handleOut
            let incoming = (end.point.curveVector - end.handleIn.curveVector).unit
            let outgoing = (end.handleOut.curveVector - end.point.curveVector).unit
            end.kind = incoming.dot(outgoing) > 1 - 1e-10 ? .smooth : .corner
            joined.append(end)
        } else {
            end.handleOut = end.point
            start.handleIn = start.point
            joined.append(end)
            joined.append(start)
        }
        joined.append(contentsOf: b.anchors.dropFirst())
        var result = self
        result.subpaths[first] = Subpath(anchors: joined)
        result.subpaths.remove(at: second)
        return result
    }

    /// Fits a smoother path through its anchor positions. Turns sharper than `cornerAngle` remain corners.
    /// Endpoint positions and whether each contour is closed are preserved.
    func smoothed(tolerance: Double = 1, cornerAngle: Double = .pi / 2) -> VectorPath {
        guard tolerance.isFinite, tolerance >= 0 else { return self }
        return VectorPath(subpaths: subpaths.map { sub in
            guard sub.anchors.count > 2, sub.hasFiniteGeometry else { return sub }
            return FitEngine.fit(points: sub.anchors.map(\.point), isClosed: sub.isClosed,
                                 tolerance: tolerance, cornerAngle: cornerAngle)
        })
    }

    private func roundingCorners(radiusAt radius: (AnchorIndex) -> Double) -> VectorPath {
        var result = self
        for (si, sub) in subpaths.enumerated() where sub.segmentCount > 1 && sub.hasFiniteGeometry {
            let count = sub.anchors.count
            var fillets = [CornerFillet?](repeating: nil, count: count)
            let range = sub.isClosed ? 0..<count : 1..<(count - 1)
            for i in range where sub.anchors[i].kind == .corner {
                let value = radius(AnchorIndex(subpath: si, anchor: i))
                guard value.isFinite, value > 0 else { continue }
                fillets[i] = CornerFillet.make(incoming: sub.segment(at: (i + count - 1) % count),
                                                outgoing: sub.segment(at: i), radius: value)
            }
            guard fillets.contains(where: { $0 != nil }) else { continue }
            let pieces = (0..<sub.segmentCount).map { i in
                let start = fillets[i]?.outgoing ?? 0, end = fillets[(i + 1) % count]?.incoming ?? 1
                return sub.segment(at: i).portion(from: start, to: max(start, end))
            }
            var contour = CurveContour()
            for (i, piece) in pieces.enumerated() {
                let j = (i + 1) % count
                if piece.p0 != piece.p3 || !piece.isLine || contour.anchors.isEmpty {
                    contour.append(piece, corner: fillets[i] == nil && sub.anchors[i].kind == .corner)
                }
                if let fillet = fillets[j] {
                    CircularArc.append(from: piece.p3.curveVector, to: pieces[j].p0.curveVector,
                                       around: fillet.center, sweep: fillet.sweep, into: &contour)
                }
            }
            result.subpaths[si] = contour.subpath(closed: sub.isClosed)
        }
        return result
    }
}

public extension Subpath {
    /// Splits the contour exactly at `locations` (each a segment index and parameter; the `subpath` field is
    /// ignored), keeping every curve as it was.
    ///
    /// An open contour gives one more piece than it has interior cuts; cuts at its ends are ignored. A closed contour
    /// opens into as many pieces as it has cuts, the first starting at the earliest cut, and with no cuts comes back
    /// whole. Cuts at an anchor split there without adding an anchor, and repeated cuts count once. Anchors inside a
    /// piece keep their kind; the pieces' ends are corners.
    func pieces(cutAt locations: [PathLocation]) -> [Subpath] {
        let count = segmentCount
        guard count > 0, hasFiniteGeometry else { return [self] }
        // Global positions: segment index plus parameter, with ends folded onto the next anchor.
        var cuts: [Double] = []
        for location in locations where location.t.isFinite && (0..<count).contains(location.segment) {
            let t = min(1, max(0, location.t))
            var position = Double(location.segment) + (t >= 1 - 1e-12 ? 1 : (t <= 1e-12 ? 0 : t))
            if isClosed, position >= Double(count) { position -= Double(count) }
            if !isClosed, position <= 0 || position >= Double(count) { continue }
            cuts.append(position)
        }
        cuts.sort()
        var unique: [Double] = []
        for cut in cuts where unique.last.map({ cut - $0 > 1e-12 }) ?? true { unique.append(cut) }
        if isClosed, unique.count > 1, let first = unique.first, let last = unique.last,
           first + Double(count) - last <= 1e-12 { unique.removeLast() }
        guard !unique.isEmpty else { return [self] }

        let bounds: [(Double, Double)]
        if isClosed {
            bounds = unique.indices.map { k in
                (unique[k], k + 1 < unique.count ? unique[k + 1] : unique[0] + Double(count))
            }
        } else {
            let stops = [0] + unique + [Double(count)]
            bounds = zip(stops, stops.dropFirst()).map { ($0, $1) }
        }
        return bounds.map { start, end in piece(from: start, to: end) }
    }

    /// The stretch between two global positions (`end` may pass the seam of a closed contour once).
    private func piece(from start: Double, to end: Double) -> Subpath {
        let count = segmentCount
        var contour = CurveContour()
        var position = start
        while position < end - 1e-12 {
            let index = Int(position.rounded(.down))
            let segment = index % count
            let local = position - Double(index)
            let stop = min(end, Double(index + 1))
            let curve = self.segment(at: segment).portion(from: local, to: stop - Double(index))
            let anchorCorner = local > 0 || contour.anchors.isEmpty || anchors[segment].kind == .corner
            contour.append(curve, corner: anchorCorner)
            position = stop
        }
        var result = contour.subpath(closed: false)
        if let first = result.anchors.indices.first { result.anchors[first].kind = .corner }
        if let last = result.anchors.indices.last { result.anchors[last].kind = .corner }
        return result
    }
}
