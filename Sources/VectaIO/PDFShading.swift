import CoreGraphics
import Foundation
import VectaCore

extension PDFStreamParser {
    func drawShading(_ name: String) {
        guard !scope.bounds.isEmpty, !scope.bounds.isNull,
              let shading = readShading(resource("Shading", name), transform: state.transform) else { return }
        var path = VectorPath.rect(scope.bounds)
        if let domain = shading.coverage { path = VectorPath(cgPath: path.cgPath.intersection(domain)) }
        var node = Node.path(path, appearance: Appearance(fills: [Fill(.gradient(shading.gradient), opacity: state.fill.opacity)]))
        node.blendMode = state.blendMode
        append(node)
    }

    func setPattern(_ name: String, stroke: Bool) {
        let resource = resource("Pattern", name)
        let dictionary = PDFObject.dictionary(resource) ?? PDFObject.stream(resource).flatMap(CGPDFStreamGetDictionary)
        guard let dictionary, PDFObject.number(PDFObject.object(dictionary, "PatternType")) == 2 else {
            importer.warn("A PDF tiling pattern was replaced with a solid fill.")
            return
        }
        let matrix = PDFObject.numbers(PDFObject.object(dictionary, "Matrix")) ?? []
        let transform = matrix.count == 6 ? PDFObject.transform(matrix).concatenating(initialTransform) : initialTransform
        guard let shading = readShading(PDFObject.object(dictionary, "Shading"), transform: transform) else { return }
        if shading.coverage != nil { importer.warn("A PDF gradient pattern was extended to fill its object.") }
        if stroke { state.stroke.paint = .gradient(shading.gradient) }
        else { state.fill.paint = .gradient(shading.gradient) }
    }

    private func readShading(_ object: CGPDFObjectRef?, transform: CGAffineTransform) -> (gradient: Gradient, coverage: CGPath?)? {
        let dictionary = PDFObject.dictionary(object) ?? PDFObject.stream(object).flatMap(CGPDFStreamGetDictionary)
        guard let dictionary else { importer.warn("A PDF shading could not be read."); return nil }
        func value(_ key: String) -> CGPDFObjectRef? { PDFObject.object(dictionary, key) }
        let type = PDFObject.number(value("ShadingType"))
        guard type == 2 || type == 3 else { importer.warn("A PDF shading other than axial or radial was skipped."); return nil }
        let radial = type == 3
        let spaceValue = value("ColorSpace")
        let namedSpace = PDFObject.name(spaceValue).flatMap { deviceSpace($0) ?? importer.colorSpace(resource("ColorSpace", $0)) }
        guard let space = namedSpace ?? importer.colorSpace(spaceValue),
              let coordinates = PDFObject.numbers(value("Coords")), coordinates.count == (radial ? 6 : 4) else {
            importer.warn("A PDF shading with unsupported colors or coordinates was skipped.")
            return nil
        }
        importer.useProfile(space.profile)
        let function = value("Function")
        let functions: [PDFFunction]
        if let array = PDFObject.array(function), CGPDFArrayGetCount(array) == space.count {
            functions = (0..<space.count).compactMap { PDFFunction(PDFObject.item(array, $0), outputs: 1) }
            guard functions.count == space.count else {
                importer.warn("A PDF gradient with an unsupported color function was skipped.")
                return nil
            }
        } else if let evaluator = PDFFunction(function, outputs: space.count) {
            functions = [evaluator]
        } else {
            importer.warn("A PDF gradient with an unsupported color function was skipped.")
            return nil
        }
        let inputs = PDFObject.numbers(value("Domain")) ?? []
        let domain = inputs.count == 2 ? [Double(inputs[0]), Double(inputs[1])] : [0, 1]
        let span = domain[1] - domain[0]
        guard span > 0 else { return nil }
        var samples = Set((0...64).map { Double($0) / 64 })
        for point in functions.flatMap(\.breakpoints) where point > domain[0] && point < domain[1] {
            let fraction = (point - domain[0]) / span
            samples.insert(fraction)
            samples.insert(max(0, fraction - 1e-8))
        }
        let ordered = samples.sorted()
        let stride = max(1, ordered.count / 512)
        let stops = ordered.enumerated().compactMap { index, offset -> GradientStop? in
            guard index % stride == 0 || index == ordered.count - 1 else { return nil }
            let components = functions.flatMap { $0.evaluate(domain[0] + offset * span) }.map { CGFloat($0) }
            if let tint = components.first, space.approximatesSpotTint(tint) {
                importer.warn("A PDF spot tint used a nonlinear alternate recipe. Its name, tint and full-strength recipe were kept.")
            }
            return space.color(components).map { GradientStop(offset: offset, color: $0) }
        }
        guard stops.count >= 2 else {
            importer.warn("The colors in a PDF gradient could not be converted.")
            return nil
        }
        let extend = PDFObject.array(value("Extend"))
        let extendStart = extend.map { PDFObject.bool(PDFObject.item($0, 0)) == true } ?? false
        let extendEnd = extend.map { PDFObject.bool(PDFObject.item($0, 1)) == true } ?? false
        var coverage: CGPath?
        var gradient: Gradient
        if radial {
            let start = CGPoint(x: coordinates[0], y: coordinates[1])
            let end = CGPoint(x: coordinates[3], y: coordinates[4])
            let firstRadius = coordinates[2], lastRadius = coordinates[5]
            guard firstRadius >= 0, lastRadius >= 0, max(firstRadius, lastRadius) > 0 else { return nil }
            let reverse = firstRadius > lastRadius
            let inner = min(firstRadius, lastRadius), outer = max(firstRadius, lastRadius)
            let center = reverse ? start : end
            if hypot(start.x - end.x, start.y - end.y) > 1e-7 {
                importer.warn("An off-center PDF radial gradient was approximated by a centered gradient.")
            }
            let a = transform.a * transform.a + transform.c * transform.c
            let b = transform.a * transform.b + transform.c * transform.d
            let d = transform.b * transform.b + transform.d * transform.d
            let angle = atan2(2 * b, a - d) / 2
            let major = sqrt(max(0, (a + d + hypot(a - d, 2 * b)) / 2))
            let minor = major > 0 ? abs(transform.a * transform.d - transform.b * transform.c) / major : 0
            guard minor > 0 else { return nil }
            let origin = center.applying(transform)
            let endpoint = CGPoint(x: origin.x + cos(angle) * outer * major, y: origin.y + sin(angle) * outer * major)
            let amount = inner / outer
            let colors = (reverse ? stops.reversed().map { GradientStop(offset: 1 - $0.offset, color: $0.color) } : stops)
                .map { GradientStop(offset: amount + $0.offset * (1 - amount), color: $0.color) }
            gradient = Gradient(kind: .radial, stops: colors, start: origin, end: endpoint, aspectRatio: minor / major)
            var matrix = transform
            func circle(_ radius: CGFloat) -> CGPath {
                CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius),
                       transform: &matrix)
            }
            if !(reverse ? extendStart : extendEnd) { coverage = circle(outer) }
            if inner > 0, !(reverse ? extendEnd : extendStart) {
                coverage = (coverage ?? CGPath(rect: scope.bounds, transform: nil)).subtracting(circle(inner))
            }
        } else {
            let localStart = CGPoint(x: coordinates[0], y: coordinates[1])
            let vector = CGVector(dx: coordinates[2] - localStart.x, dy: coordinates[3] - localStart.y)
            let start = localStart.applying(transform)
            let squared = vector.dx * vector.dx + vector.dy * vector.dy
            guard squared > 0, abs(transform.a * transform.d - transform.b * transform.c) > 1e-15 else { return nil }
            let inverse = transform.inverted()
            let nx = (inverse.a * vector.dx + inverse.b * vector.dy) / squared
            let ny = (inverse.c * vector.dx + inverse.d * vector.dy) / squared
            let reciprocal = nx * nx + ny * ny
            guard reciprocal.isFinite, reciprocal > 0 else { return nil }
            let end = CGPoint(x: start.x + nx / reciprocal, y: start.y + ny / reciprocal)
            gradient = Gradient(stops: stops, start: start, end: end)
            if !extendStart || !extendEnd {
                let corners = [CGPoint(x: scope.bounds.minX, y: scope.bounds.minY), CGPoint(x: scope.bounds.maxX, y: scope.bounds.maxY),
                               CGPoint(x: scope.bounds.maxX, y: scope.bounds.minY), CGPoint(x: scope.bounds.minX, y: scope.bounds.maxY)]
                let length = sqrt(reciprocal)
                var span: CGFloat = 0
                var range: [CGFloat] = []
                for corner in corners {
                    let dx = corner.x - start.x, dy = corner.y - start.y
                    span = max(span, abs(dy * nx - dx * ny) / length)
                    range.append(dx * nx + dy * ny)
                }
                let a = extendStart ? (range.min() ?? 0) - 1 : 0
                let b = extendEnd ? (range.max() ?? 1) + 1 : 1
                func point(_ t: CGFloat, _ side: CGFloat) -> CGPoint {
                    let alongX = CGFloat(t) * (end.x - start.x)
                    let alongY = CGFloat(t) * (end.y - start.y)
                    let across = CGFloat(side) / length
                    return CGPoint(x: start.x + alongX - across * ny, y: start.y + alongY + across * nx)
                }
                coverage = a < b ? VectorPath.polygon([point(a, span + 1), point(b, span + 1),
                                                        point(b, -span - 1), point(a, -span - 1)]).cgPath : CGMutablePath()
            }
        }
        if let box = PDFObject.numbers(value("BBox")), box.count == 4 {
            var matrix = transform
            let path = CGPath(rect: CGRect(x: box[0], y: box[1], width: box[2] - box[0], height: box[3] - box[1]), transform: &matrix)
            coverage = coverage?.intersection(path) ?? path
        }
        if value("Background") != nil { importer.warn("The separate background of a PDF shading was ignored.") }
        return (gradient, coverage)
    }
}
