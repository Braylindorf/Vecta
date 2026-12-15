// High-throughput parallel JSON encoder for `.vecta` manifests.
//
// Emits the exact same JSON schema as `JSONEncoder` for `NativeCodec.ContainerManifest` and
// `NativeCodec.ContainerFragmentManifest` (verified by decoding through `JSONDecoder`), while
// bypassing per-field `Codable` container overhead on the path/anchor hot path and parallelizing
// large node lists across CPU cores.
//
// Safety against silent field loss:
// `SchemaGuard.live` inspects every hand-encoded model type's stored fields via `Mirror` once per
// process. If any type gains, renames, or removes a stored field that the fast writer does not know
// about, the corresponding flag becomes `false` and the writer falls back to `JSONEncoder` for that
// value rather than ever omitting a field.
import CoreGraphics
import Dispatch
import Foundation
import VectaCore

enum NativeFastJSON {
    /// Minimum sibling node count before fanning out across worker threads.
    private static let parallelThreshold = 512

    /// Per-type schema verification flags computed once per process against the live model types.
    struct SchemaGuard: Sendable, Equatable {
        var containerManifest: Bool
        var fragmentManifest: Bool
        var layer: Bool
        var node: Bool
        var pathContent: Bool
        var vectorPath: Bool
        var subpath: Bool
        var anchor: Bool
        var groupContent: Bool
        var appearance: Bool
        var fill: Bool
        var stroke: Bool
        var rgbaColor: Bool

        var allFastPathsEnabled: Bool {
            containerManifest && fragmentManifest && layer && node && pathContent
                && vectorPath && subpath && anchor && groupContent && appearance
                && fill && stroke && rgbaColor
        }

        static let live: SchemaGuard = {
            let sampleManifest = NativeCodec.ContainerManifest(
                artboards: [], layers: [], guides: [], swatches: [],
                settings: DocumentSettings(), colorSettings: ColorSettings(), colorProfiles: nil
            )
            let sampleFragment = NativeCodec.ContainerFragmentManifest(nodes: [])
            let sampleLayer = Layer(name: "")
            let sampleNode = Node(content: .path(PathContent(path: VectorPath())))
            let samplePath = PathContent(path: VectorPath())
            let sampleVector = VectorPath()
            let sampleSubpath = Subpath()
            let sampleAnchor = Anchor(.zero)
            let sampleGroup = GroupContent()
            let sampleAppearance = Appearance()
            let sampleFill = Fill(.solid(.black))
            let sampleStroke = Stroke(.solid(.black))
            let sampleColor = RGBAColor.black

            return SchemaGuard(
                containerManifest: fields(of: sampleManifest) == [
                    "artboards", "layers", "guides", "swatches", "settings", "colorSettings", "colorProfiles",
                ],
                fragmentManifest: fields(of: sampleFragment) == ["nodes", "rgbProfile", "rgbProfileID"],
                layer: fields(of: sampleLayer) == [
                    "id", "name", "isVisible", "isLocked", "color", "opacity", "children",
                ],
                node: nodeFieldsMatch(sampleNode),
                pathContent: fields(of: samplePath) == ["path", "fillRule", "liveShape"],
                vectorPath: fields(of: sampleVector) == ["subpaths"],
                subpath: fields(of: sampleSubpath) == ["anchors", "isClosed"],
                anchor: fields(of: sampleAnchor) == ["point", "handleIn", "handleOut", "kind"],
                groupContent: fields(of: sampleGroup) == ["children", "isClipGroup"],
                appearance: fields(of: sampleAppearance) == ["fills", "strokes", "effects"],
                fill: fields(of: sampleFill) == ["paint", "opacity", "blendMode", "isVisible"],
                stroke: fields(of: sampleStroke) == [
                    "paint", "width", "cap", "join", "miterLimit", "dashes", "dashPhase",
                    "alignment", "widthProfile", "startArrow", "endArrow", "arrowScale",
                    "opacity", "blendMode", "isVisible",
                ],
                rgbaColor: fields(of: sampleColor) == ["r", "g", "b", "a", "inks"]
            )
        }()

        static func fields(of value: Any) -> Set<String> {
            Set(Mirror(reflecting: value).children.compactMap(\.label))
        }

        private static func nodeFieldsMatch(_ node: Node) -> Bool {
            let top = Mirror(reflecting: node).children
            guard top.count == 1, let first = top.first, first.label == "storage" else {
                return false
            }
            return fields(of: first.value) == [
                "id", "name", "isVisible", "isLocked", "opacity", "blendMode",
                "appearance", "content", "revision",
            ]
        }
    }

    static func encodeDocumentManifest(_ manifest: NativeCodec.ContainerManifest,
                                       schema: SchemaGuard = .live) throws -> Data {
        let encoder = JSONEncoder()
        guard schema.containerManifest else {
            return try encoder.encode(manifest)
        }

        var out: [UInt8] = []
        out.reserveCapacity(max(4096, estimatedBytes(for: manifest.layers)))

        out.append(ascii: "{\"artboards\":")
        out.append(contentsOf: try encoder.encode(manifest.artboards))
        out.append(ascii: ",\"layers\":[")
        for (i, layer) in manifest.layers.enumerated() {
            if i > 0 { out.append(0x2C) } // ','
            try appendLayer(layer, to: &out, encoder: encoder, schema: schema)
        }
        out.append(ascii: "],\"guides\":")
        out.append(contentsOf: try encoder.encode(manifest.guides))
        out.append(ascii: ",\"swatches\":")
        out.append(contentsOf: try encoder.encode(manifest.swatches))
        out.append(ascii: ",\"settings\":")
        out.append(contentsOf: try encoder.encode(manifest.settings))
        if let colorSettings = manifest.colorSettings {
            out.append(ascii: ",\"colorSettings\":")
            out.append(contentsOf: try encoder.encode(colorSettings))
        }
        if let colorProfiles = manifest.colorProfiles {
            out.append(ascii: ",\"colorProfiles\":")
            out.append(contentsOf: try encoder.encode(colorProfiles))
        }
        out.append(0x7D) // '}'

        return Data(out)
    }

    static func encodeDocumentManifest(_ document: Document, schema: SchemaGuard = .live) throws -> Data {
        let manifest = NativeCodec.ContainerManifest(
            artboards: document.artboards,
            layers: document.layers,
            guides: document.guides,
            swatches: document.swatches,
            settings: document.settings,
            colorSettings: document.colorSettings,
            colorProfiles: nil
        )
        return try encodeDocumentManifest(manifest, schema: schema)
    }

    static func encodeFragmentManifest(_ fragment: DocumentFragment,
                                       schema: SchemaGuard = .live) throws -> Data {
        let manifest = NativeCodec.fragmentManifest(fragment)
        guard schema.fragmentManifest else {
            return try JSONEncoder().encode(manifest)
        }
        var out: [UInt8] = []
        out.reserveCapacity(max(1024, fragment.nodes.count * 256))
        out.append(ascii: "{\"nodes\":")
        try appendNodeArray(fragment.nodes, to: &out, schema: schema)
        if let profile = manifest.rgbProfile {
            out.append(ascii: ",\"rgbProfile\":")
            out.append(contentsOf: try JSONEncoder().encode(profile))
        }
        if let id = manifest.rgbProfileID {
            out.append(ascii: ",\"rgbProfileID\":")
            out.append(contentsOf: try JSONEncoder().encode(id))
        }
        out.append(0x7D) // '}'
        return Data(out)
    }

    // MARK: - Parallel Codable manifest decoding

    /// Minimum manifest JSON size before splitting large layer `children` arrays across worker cores.
    static let parallelDecodeThreshold = 256 * 1024

    /// Decodes a `ContainerManifest` using `JSONDecoder`, parallelizing large `Layer.children` arrays
    /// across CPU cores while keeping every value decoded through `Codable`.
    static func decodeDocumentManifest(_ data: Data, threshold: Int = parallelDecodeThreshold) throws -> NativeCodec.ContainerManifest {
        try NativeHierarchy.decode(data) {
            try decodeShallowManifest($0, threshold: threshold)
        } restore: { try $1.attach(to: &$0.layers) }
    }

    private static func decodeShallowManifest(_ data: Data, threshold: Int) throws -> NativeCodec.ContainerManifest {
        guard data.count >= threshold,
              let plan = extractLargeLayerChildren(from: data),
              !plan.isEmpty else {
            return try JSONDecoder().decode(NativeCodec.ContainerManifest.self, from: data)
        }

        // Build skeleton manifest JSON replacing only the extracted `children` arrays with `[]`.
        var skeleton = Data()
        let extractedBytes = plan.reduce(0) { $0 + ($1.range.upperBound - $1.range.lowerBound) }
        skeleton.reserveCapacity(max(64, data.count - extractedBytes + plan.count * 2))
        var cursor = 0
        for item in plan {
            skeleton.append(data[(data.startIndex + cursor)..<(data.startIndex + item.range.lowerBound)])
            skeleton.append(0x5B) // '['
            skeleton.append(0x5D) // ']'
            cursor = item.range.upperBound
        }
        skeleton.append(data[(data.startIndex + cursor)..<data.endIndex])

        var manifest = try JSONDecoder().decode(NativeCodec.ContainerManifest.self, from: skeleton)
        for item in plan {
            guard manifest.layers.indices.contains(item.layerIndex) else {
                return try JSONDecoder().decode(NativeCodec.ContainerManifest.self, from: data)
            }
            manifest.layers[item.layerIndex].children = try decodeNodeArrayParallel(data: data, arrayRange: item.range)
        }
        return manifest
    }

    private struct ExtractedLayerChildren {
        let layerIndex: Int
        let range: Range<Int> // byte offsets of `[` ... `]` (end exclusive)
    }

    /// Single-pass O(n) JSON byte scanner that locates large `layers[i].children` array ranges.
    /// Returns `nil` on any unexpected JSON structure so the caller safely falls back to `JSONDecoder`.
    private static func extractLargeLayerChildren(from data: Data) -> [ExtractedLayerChildren]? {
        let minChildrenBytes = 64 * 1024
        return data.withUnsafeBytes { raw -> [ExtractedLayerChildren]? in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let count = raw.count

            func skipWS(_ i: Int) -> Int {
                var p = i
                while p < count {
                    let b = base[p]
                    if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D { p += 1 } else { break }
                }
                return p
            }

            func skipString(_ i: Int) -> Int? {
                guard i < count, base[i] == 0x22 else { return nil }
                var p = i + 1
                while p < count {
                    let b = base[p]
                    if b == 0x5C { p += 2 }
                    else if b == 0x22 { return p + 1 }
                    else { p += 1 }
                }
                return nil
            }

            func readPlainKey(_ i: Int) -> (String, Int)? {
                guard i < count, base[i] == 0x22 else { return nil }
                var p = i + 1
                while p < count {
                    let b = base[p]
                    if b == 0x5C { return nil } // escaped key -> fall back
                    if b == 0x22 {
                        let key = String(decoding: UnsafeBufferPointer(start: base + i + 1, count: p - i - 1), as: UTF8.self)
                        return (key, p + 1)
                    }
                    p += 1
                }
                return nil
            }

            func skipValue(_ i: Int) -> Int? {
                var p = skipWS(i)
                guard p < count else { return nil }
                let first = base[p]
                if first == 0x22 { return skipString(p) }
                if first == 0x7B || first == 0x5B { // '{' or '['
                    var depth = 0
                    while p < count {
                        let b = base[p]
                        if b == 0x22 {
                            guard let next = skipString(p) else { return nil }
                            p = next
                        } else if b == 0x7B || b == 0x5B {
                            depth += 1; p += 1
                        } else if b == 0x7D || b == 0x5D {
                            depth -= 1; p += 1
                            if depth == 0 { return p }
                        } else {
                            p += 1
                        }
                    }
                    return nil
                }
                while p < count {
                    let b = base[p]
                    if b == 0x2C || b == 0x7D || b == 0x5D || b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                        return p
                    }
                    p += 1
                }
                return p
            }

            var p = skipWS(0)
            guard p < count, base[p] == 0x7B else { return nil } // '{'
            p += 1

            var results: [ExtractedLayerChildren] = []

            while true {
                p = skipWS(p)
                guard p < count else { return nil }
                if base[p] == 0x7D { break } // '}'
                guard let (key, afterKey) = readPlainKey(p) else { return nil }
                p = skipWS(afterKey)
                guard p < count, base[p] == 0x3A else { return nil } // ':'
                p = skipWS(p + 1)

                if key == "layers" {
                    guard p < count, base[p] == 0x5B else { return nil } // '['
                    p += 1
                    var layerIndex = 0
                    while true {
                        p = skipWS(p)
                        guard p < count else { return nil }
                        if base[p] == 0x5D { p += 1; break } // ']'
                        guard base[p] == 0x7B else { return nil } // '{'
                        p += 1
                        while true {
                            p = skipWS(p)
                            guard p < count else { return nil }
                            if base[p] == 0x7D { p += 1; break } // '}'
                            guard let (lKey, afterLKey) = readPlainKey(p) else { return nil }
                            p = skipWS(afterLKey)
                            guard p < count, base[p] == 0x3A else { return nil }
                            p = skipWS(p + 1)
                            let valStart = p
                            guard let valEnd = skipValue(p) else { return nil }
                            if lKey == "children", base[valStart] == 0x5B, valEnd - valStart >= minChildrenBytes {
                                results.append(ExtractedLayerChildren(layerIndex: layerIndex, range: valStart..<valEnd))
                            }
                            p = skipWS(valEnd)
                            guard p < count else { return nil }
                            if base[p] == 0x2C { p += 1 }
                            else if base[p] != 0x7D { return nil }
                        }
                        layerIndex += 1
                        p = skipWS(p)
                        guard p < count else { return nil }
                        if base[p] == 0x2C { p += 1 }
                        else if base[p] != 0x5D { return nil }
                    }
                } else {
                    guard let valEnd = skipValue(p) else { return nil }
                    p = valEnd
                }

                p = skipWS(p)
                guard p < count else { return nil }
                if base[p] == 0x2C { p += 1 }
                else if base[p] != 0x7D { return nil }
            }

            return results
        }
    }

    private static func decodeNodeArrayParallel(data: Data, arrayRange: Range<Int>) throws -> [Node] {
        let contentStart = arrayRange.lowerBound + 1
        let contentEnd = arrayRange.upperBound - 1
        guard contentStart < contentEnd else { return [] }

        let workerCount = min(max(ProcessInfo.processInfo.activeProcessorCount, 1), 8)
        let targetChunkBytes = max(64 * 1024, (contentEnd - contentStart) / workerCount)

        // Split the `[...]` payload into balanced byte ranges at top-level comma boundaries.
        let slices: [Range<Int>] = data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return [] }
            var ranges: [Range<Int>] = []
            var sliceStart = contentStart
            var p = contentStart
            var depth = 0
            while p < contentEnd {
                let b = base[p]
                if b == 0x22 { // '"'
                    p += 1
                    while p < contentEnd {
                        let sb = base[p]
                        if sb == 0x5C { p += 2 }
                        else if sb == 0x22 { p += 1; break }
                        else { p += 1 }
                    }
                } else if b == 0x7B || b == 0x5B {
                    depth += 1; p += 1
                } else if b == 0x7D || b == 0x5D {
                    depth -= 1; p += 1
                } else if b == 0x2C && depth == 0 && (p - sliceStart) >= targetChunkBytes {
                    ranges.append(sliceStart..<p)
                    sliceStart = p + 1
                    p += 1
                } else {
                    p += 1
                }
            }
            if sliceStart < contentEnd {
                ranges.append(sliceStart..<contentEnd)
            }
            return ranges
        }

        guard slices.count > 1 else {
            let sub = data[(data.startIndex + arrayRange.lowerBound)..<(data.startIndex + arrayRange.upperBound)]
            return try JSONDecoder().decode([Node].self, from: sub)
        }

        final class SharedNodes: @unchecked Sendable {
            var chunks: [[Node]]
            var error: (any Error)?
            let lock = NSLock()
            init(count: Int) { chunks = Array(repeating: [], count: count) }
        }

        let shared = SharedNodes(count: slices.count)
        DispatchQueue.concurrentPerform(iterations: slices.count) { idx in
            let range = slices[idx]
            var buf = Data()
            buf.reserveCapacity((range.upperBound - range.lowerBound) + 2)
            buf.append(0x5B) // '['
            buf.append(data[(data.startIndex + range.lowerBound)..<(data.startIndex + range.upperBound)])
            buf.append(0x5D) // ']'
            do {
                let decoded = try JSONDecoder().decode([Node].self, from: buf)
                shared.lock.lock()
                shared.chunks[idx] = decoded
                shared.lock.unlock()
            } catch {
                shared.lock.lock()
                if shared.error == nil { shared.error = error }
                shared.lock.unlock()
            }
        }

        if let error = shared.error { throw error }

        let totalCount = shared.chunks.reduce(0) { $0 + $1.count }
        var out: [Node] = []
        out.reserveCapacity(totalCount)
        for chunk in shared.chunks {
            out.append(contentsOf: chunk)
        }
        return out
    }

    // MARK: - Layer & parallel node arrays

    private static func appendLayer(_ layer: Layer, to out: inout [UInt8], encoder: JSONEncoder,
                                    schema: SchemaGuard) throws {
        guard schema.layer else {
            out.append(contentsOf: try encoder.encode(layer))
            return
        }
        out.append(ascii: "{\"id\":")
        appendUInt64(layer.id.raw, to: &out)
        out.append(ascii: ",\"name\":")
        appendJSONString(layer.name, to: &out)
        out.append(ascii: ",\"isVisible\":")
        out.append(ascii: layer.isVisible ? "true" : "false")
        out.append(ascii: ",\"isLocked\":")
        out.append(ascii: layer.isLocked ? "true" : "false")
        out.append(ascii: ",\"color\":")
        try appendColor(layer.color, to: &out, encoder: encoder, schema: schema)
        out.append(ascii: ",\"opacity\":")
        appendDouble(layer.opacity, to: &out)
        out.append(ascii: ",\"children\":")
        try appendNodeArray(layer.children, to: &out, schema: schema)
        out.append(0x7D) // '}'
    }

    private static func appendNodeArray(_ nodes: [Node], to out: inout [UInt8], schema: SchemaGuard) throws {
        if nodes.count < parallelThreshold {
            var writer = NodeWriter(schema: schema)
            out.append(0x5B) // '['
            for (i, node) in nodes.enumerated() {
                if i > 0 { out.append(0x2C) }
                try writer.appendNode(node, to: &out)
            }
            out.append(0x5D) // ']'
            return
        }

        // Parallelize encoding across bounded worker slices.
        let workerCount = min(max(ProcessInfo.processInfo.activeProcessorCount, 1), 8)
        let chunkSize = (nodes.count + workerCount - 1) / workerCount
        let sliceCount = (nodes.count + chunkSize - 1) / chunkSize

        final class SharedBuffers: @unchecked Sendable {
            var chunks: [[UInt8]]
            var error: (any Error)?
            let lock = NSLock()
            init(count: Int) { chunks = Array(repeating: [], count: count) }
        }

        let shared = SharedBuffers(count: sliceCount)
        DispatchQueue.concurrentPerform(iterations: sliceCount) { idx in
            let start = idx * chunkSize
            let end = min(start + chunkSize, nodes.count)
            var local: [UInt8] = []
            local.reserveCapacity((end - start) * 384)
            var writer = NodeWriter(schema: schema)
            do {
                for i in start..<end {
                    if i > start { local.append(0x2C) }
                    try writer.appendNode(nodes[i], to: &local)
                }
                shared.lock.lock()
                shared.chunks[idx] = local
                shared.lock.unlock()
            } catch {
                shared.lock.lock()
                if shared.error == nil { shared.error = error }
                shared.lock.unlock()
            }
        }

        if let error = shared.error { throw error }

        let totalBytes = shared.chunks.reduce(2 + max(sliceCount - 1, 0)) { $0 + $1.count }
        out.reserveCapacity(out.count + totalBytes)
        out.append(0x5B) // '['
        for (idx, chunk) in shared.chunks.enumerated() {
            if idx > 0 { out.append(0x2C) }
            out.append(contentsOf: chunk)
        }
        out.append(0x5D) // ']'
    }

    // MARK: - Per-thread node writer

    private struct NodeWriter {
        let schema: SchemaGuard
        let fallbackEncoder = JSONEncoder()
        let emptyAppearance = Appearance()
        var lastAppearance: Appearance?
        var lastAppearanceBytes: [UInt8] = []

        mutating func appendNode(_ node: Node, to out: inout [UInt8], depth: Int = 0) throws {
            guard schema.node else {
                out.append(contentsOf: try fallbackEncoder.encode(node))
                return
            }

            out.append(ascii: "{\"id\":")
            appendUInt64(node.id.raw, to: &out)

            if !node.name.isEmpty {
                out.append(ascii: ",\"name\":")
                appendJSONString(node.name, to: &out)
            }
            if !node.isVisible {
                out.append(ascii: ",\"visible\":false")
            }
            if node.isLocked {
                out.append(ascii: ",\"locked\":true")
            }
            if node.opacity != 1 {
                out.append(ascii: ",\"opacity\":")
                appendDouble(node.opacity, to: &out)
            }
            if node.blendMode != .normal {
                out.append(ascii: ",\"blend\":")
                appendJSONString(node.blendMode.rawValue, to: &out)
            }
            if node.appearance != emptyAppearance {
                out.append(ascii: ",\"appearance\":")
                try appendAppearance(node.appearance, to: &out)
            }

            out.append(ascii: ",\"content\":")
            switch node.content {
            case .path(let p):
                if schema.pathContent {
                    out.append(ascii: "{\"path\":{\"_0\":")
                    try appendPathContent(p, to: &out)
                    out.append(ascii: "}}")
                } else {
                    out.append(contentsOf: try fallbackEncoder.encode(node.content))
                }
            case .group(let g):
                guard depth < NativeHierarchy.maxGroups else { throw IOError.writeFailed(NativeHierarchy.limitMessage) }
                if schema.groupContent {
                    out.append(ascii: "{\"group\":{\"_0\":{\"children\":[")
                    for (i, child) in g.children.enumerated() {
                        if i > 0 { out.append(0x2C) }
                        try appendNode(child, to: &out, depth: depth + 1)
                    }
                    out.append(ascii: "],\"isClipGroup\":")
                    out.append(ascii: g.isClipGroup ? "true}}}" : "false}}}")
                } else {
                    out.append(contentsOf: try fallbackEncoder.encode(node.content))
                }
            case .text, .image:
                out.append(contentsOf: try fallbackEncoder.encode(node.content))
            }
            out.append(0x7D) // '}'
        }

        private mutating func appendAppearance(_ appearance: Appearance, to out: inout [UInt8]) throws {
            if let cached = lastAppearance, cached == appearance {
                out.append(contentsOf: lastAppearanceBytes)
                return
            }
            var buf: [UInt8] = []
            buf.reserveCapacity(128)
            if schema.appearance && appearance.effects.isEmpty {
                buf.append(ascii: "{\"fills\":[")
                for (i, fill) in appearance.fills.enumerated() {
                    if i > 0 { buf.append(0x2C) }
                    try appendFill(fill, to: &buf)
                }
                buf.append(ascii: "],\"strokes\":[")
                for (i, stroke) in appearance.strokes.enumerated() {
                    if i > 0 { buf.append(0x2C) }
                    try appendStroke(stroke, to: &buf)
                }
                buf.append(ascii: "],\"effects\":[]}")
            } else {
                buf.append(contentsOf: try fallbackEncoder.encode(appearance))
            }
            lastAppearance = appearance
            lastAppearanceBytes = buf
            out.append(contentsOf: buf)
        }

        private func appendFill(_ fill: Fill, to out: inout [UInt8]) throws {
            guard schema.fill, schema.rgbaColor,
                  case .solid(let color) = fill.paint, color.inks == nil else {
                out.append(contentsOf: try fallbackEncoder.encode(fill))
                return
            }
            out.append(ascii: "{\"paint\":{\"solid\":{\"_0\":")
            try appendColor(color, to: &out, encoder: fallbackEncoder, schema: schema)
            out.append(ascii: "}},\"opacity\":")
            appendDouble(fill.opacity, to: &out)
            out.append(ascii: ",\"blendMode\":")
            appendJSONString(fill.blendMode.rawValue, to: &out)
            out.append(ascii: ",\"isVisible\":")
            out.append(ascii: fill.isVisible ? "true}" : "false}")
        }

        private func appendStroke(_ stroke: Stroke, to out: inout [UInt8]) throws {
            guard schema.stroke, schema.rgbaColor,
                  case .solid(let color) = stroke.paint, color.inks == nil,
                  stroke.widthProfile.isEmpty else {
                out.append(contentsOf: try fallbackEncoder.encode(stroke))
                return
            }
            out.append(ascii: "{\"paint\":{\"solid\":{\"_0\":")
            try appendColor(color, to: &out, encoder: fallbackEncoder, schema: schema)
            out.append(ascii: "}},\"width\":")
            appendDouble(stroke.width, to: &out)
            out.append(ascii: ",\"cap\":")
            appendJSONString(stroke.cap.rawValue, to: &out)
            out.append(ascii: ",\"join\":")
            appendJSONString(stroke.join.rawValue, to: &out)
            out.append(ascii: ",\"miterLimit\":")
            appendDouble(stroke.miterLimit, to: &out)
            out.append(ascii: ",\"dashes\":[")
            for (j, d) in stroke.dashes.enumerated() {
                if j > 0 { out.append(0x2C) }
                appendDouble(d, to: &out)
            }
            out.append(ascii: "],\"dashPhase\":")
            appendDouble(stroke.dashPhase, to: &out)
            out.append(ascii: ",\"alignment\":")
            appendJSONString(stroke.alignment.rawValue, to: &out)
            out.append(ascii: ",\"widthProfile\":[],\"startArrow\":")
            appendJSONString(stroke.startArrow.rawValue, to: &out)
            out.append(ascii: ",\"endArrow\":")
            appendJSONString(stroke.endArrow.rawValue, to: &out)
            out.append(ascii: ",\"arrowScale\":")
            appendDouble(stroke.arrowScale, to: &out)
            out.append(ascii: ",\"opacity\":")
            appendDouble(stroke.opacity, to: &out)
            out.append(ascii: ",\"blendMode\":")
            appendJSONString(stroke.blendMode.rawValue, to: &out)
            out.append(ascii: ",\"isVisible\":")
            out.append(ascii: stroke.isVisible ? "true}" : "false}")
        }

        private func appendPathContent(_ p: PathContent, to out: inout [UInt8]) throws {
            out.append(ascii: "{\"path\":")
            if schema.vectorPath {
                out.append(ascii: "{\"subpaths\":[")
                for (si, sub) in p.path.subpaths.enumerated() {
                    if si > 0 { out.append(0x2C) }
                    if schema.subpath {
                        out.append(ascii: "{\"anchors\":[")
                        for (ai, anchor) in sub.anchors.enumerated() {
                            if ai > 0 { out.append(0x2C) }
                            if schema.anchor {
                                out.append(ascii: "{\"point\":")
                                appendPoint(anchor.point, to: &out)
                                out.append(ascii: ",\"handleIn\":")
                                appendPoint(anchor.handleIn, to: &out)
                                out.append(ascii: ",\"handleOut\":")
                                appendPoint(anchor.handleOut, to: &out)
                                out.append(ascii: ",\"kind\":")
                                appendJSONString(anchor.kind.rawValue, to: &out)
                                out.append(0x7D) // '}'
                            } else {
                                out.append(contentsOf: try fallbackEncoder.encode(anchor))
                            }
                        }
                        out.append(ascii: sub.isClosed ? "],\"isClosed\":true}" : "],\"isClosed\":false}")
                    } else {
                        out.append(contentsOf: try fallbackEncoder.encode(sub))
                    }
                }
                out.append(ascii: "]}")
            } else {
                out.append(contentsOf: try fallbackEncoder.encode(p.path))
            }
            out.append(ascii: ",\"fillRule\":")
            appendJSONString(p.fillRule.rawValue, to: &out)
            if let live = p.liveShape {
                out.append(ascii: ",\"liveShape\":")
                out.append(contentsOf: try fallbackEncoder.encode(live))
            }
            out.append(0x7D) // '}'
        }
    }

    // MARK: - Primitive JSON emitters

    private static func estimatedBytes(for layers: [Layer]) -> Int {
        var count = 0
        for l in layers { count += l.children.count }
        return min(count * 512, 128 * 1024 * 1024)
    }

    private static func appendPoint(_ p: CGPoint, to out: inout [UInt8]) {
        out.append(0x5B) // '['
        appendDouble(Double(p.x), to: &out)
        out.append(0x2C) // ','
        appendDouble(Double(p.y), to: &out)
        out.append(0x5D) // ']'
    }

    private static func appendColor(_ c: RGBAColor, to out: inout [UInt8], encoder: JSONEncoder,
                                    schema: SchemaGuard) throws {
        guard schema.rgbaColor, c.inks == nil else {
            out.append(contentsOf: try encoder.encode(c))
            return
        }
        out.append(ascii: "{\"r\":")
        appendDouble(c.r, to: &out)
        out.append(ascii: ",\"g\":")
        appendDouble(c.g, to: &out)
        out.append(ascii: ",\"b\":")
        appendDouble(c.b, to: &out)
        out.append(ascii: ",\"a\":")
        appendDouble(c.a, to: &out)
        out.append(0x7D)
    }

    private static func appendUInt64(_ value: UInt64, to out: inout [UInt8]) {
        if value == 0 { out.append(0x30); return }
        var v = value
        var buf: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                  UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)
            = (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
        var len = 0
        withUnsafeMutableBytes(of: &buf) { raw in
            let ptr = raw.bindMemory(to: UInt8.self)
            while v > 0 {
                ptr[len] = UInt8(48 + (v % 10))
                v /= 10
                len += 1
            }
            while len > 0 {
                len -= 1
                out.append(ptr[len])
            }
        }
    }

    private static func appendInt64(_ value: Int64, to out: inout [UInt8]) {
        if value < 0 {
            out.append(0x2D) // '-'
            appendUInt64(UInt64(bitPattern: -value), to: &out)
        } else {
            appendUInt64(UInt64(value), to: &out)
        }
    }

    private static func appendDouble(_ value: Double, to out: inout [UInt8]) {
        guard value.isFinite else { out.append(ascii: "0"); return }
        if value == 0 { out.append(0x30); return }
        // Fast allocation-free path for exact integers (very common for artboard/shape coordinates).
        if value >= -9_007_199_254_740_992 && value <= 9_007_199_254_740_992 {
            let truncated = value.rounded(.towardZero)
            if truncated == value {
                appendInt64(Int64(truncated), to: &out)
                return
            }
        }
        // Swift's built-in shortest round-trip IEEE-754 formatter (fits in inline small-String buffer).
        out.append(contentsOf: value.description.utf8)
    }

    private static func appendJSONString(_ s: String, to out: inout [UInt8]) {
        out.append(0x22) // '"'
        for byte in s.utf8 {
            switch byte {
            case 0x22: out.append(ascii: "\\\"")
            case 0x5C: out.append(ascii: "\\\\")
            case 0x08: out.append(ascii: "\\b")
            case 0x0C: out.append(ascii: "\\f")
            case 0x0A: out.append(ascii: "\\n")
            case 0x0D: out.append(ascii: "\\r")
            case 0x09: out.append(ascii: "\\t")
            case 0x00..<0x20:
                let hex: [UInt8] = [48,49,50,51,52,53,54,55,56,57,97,98,99,100,101,102]
                out.append(ascii: "\\u00")
                out.append(hex[Int(byte >> 4)])
                out.append(hex[Int(byte & 0x0F)])
            default:
                out.append(byte)
            }
        }
        out.append(0x22) // '"'
    }
}

private extension Array where Element == UInt8 {
    mutating func append(ascii: String) {
        append(contentsOf: ascii.utf8)
    }
}
