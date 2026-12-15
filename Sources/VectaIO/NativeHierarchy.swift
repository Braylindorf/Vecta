import Foundation
import VectaCore

/// One group adds five nested JSON containers. Decode deep manifests a sibling list at a time so
/// neither Foundation's JSON nesting limit nor a worker's stack limits a normal round trip.
/// The on-disk representation stays unchanged, including for files written by older builds.
struct NativeHierarchy {
    static let maxGroups = 128
    static let limitMessage = "Vecta supports up to \(maxGroups) nested groups. Ungroup some artwork and try again."

    // Child lists finish in paint order. Attach in reverse so each list can be moved out once.
    private var groups: [[Node]] = []

    mutating func attach(to layers: inout [Layer]) throws {
        for i in layers.indices.reversed() { try attach(to: &layers[i].children) }
    }

    mutating func attach(to nodes: inout [Node]) throws {
        for i in nodes.indices.reversed() where nodes[i].isGroup {
            guard let children = groups.popLast(), nodes[i].children.isEmpty else { throw Self.invalid }
            nodes[i].withChildren { $0 = children }
        }
    }

    private static var invalid: IOError { .unreadable("Invalid group hierarchy.") }

    private struct Frame {
        var json = Data()
        var hierarchy = NativeHierarchy()
    }

    static func decode<T>(_ data: Data, root: (Data) throws -> T,
                          restore: (inout T, inout NativeHierarchy) throws -> Void) throws -> T {
        // Keep the ordinary parallel decoder for shallow files. Check structural depth outside
        // strings, including escaped quotes in names and text, before handing JSON to Codable.
        guard try scan(data, visit: nil) else { return try root(data) }
        var frames = [Frame()]
        var cursor = data.startIndex
        let decoder = JSONDecoder()
        _ = try scan(data) { offset, opening in
            let index = data.startIndex + offset
            let top = frames.count - 1
            if opening {
                guard top < maxGroups else { throw IOError.unreadable(limitMessage) }
                frames[top].json.append(data[cursor..<index])
                frames[top].json.append(contentsOf: "[]".utf8)
                frames.append(Frame())
                cursor = index
            } else {
                var frame = frames.removeLast()
                frame.json.append(data[cursor...index])
                cursor = index + 1
                var nodes = try decoder.decode([Node].self, from: frame.json)
                try frame.hierarchy.attach(to: &nodes)
                guard frame.hierarchy.groups.isEmpty else { throw invalid }
                frames[top - 1].hierarchy.groups.append(nodes)
            }
        }
        guard frames.count == 1 else { throw invalid }
        frames[0].json.append(data[cursor...])
        var result = try root(frames[0].json)
        try restore(&result, &frames[0].hierarchy)
        guard frames[0].hierarchy.groups.isEmpty else { throw invalid }
        return result
    }

    /// With no visitor, stop as soon as the fast path becomes unsafe. With a visitor, report
    /// group children (layer children are at depth four) and array ends. Codable validates values.
    private static func scan(_ data: Data, visit: ((Int, Bool) throws -> Void)?) throws -> Bool {
        try data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var i = 0, depth = 0, start = 0, end = 0, split = 0
            var escaped = false
            var levels = [Int]()
            while i < bytes.count {
                switch bytes[i] {
                case 0x22:
                    start = i
                    escaped = false
                    i += 1
                    while i < bytes.count && bytes[i] != 0x22 {
                        if bytes[i] == 0x5C { escaped = true; i += 1 }
                        i += 1
                    }
                    guard i < bytes.count else { throw invalid }
                    end = i + 1
                case 0x7B, 0x5B:
                    depth += 1
                    guard depth - split <= 48 else {
                        if visit == nil { return true }
                        throw invalid
                    }
                    if let visit, bytes[i] == 0x5B, depth > 4, end > start {
                        let key = bytes[start..<end]
                        let children = escaped ? try JSONDecoder().decode(String.self, from: Data(key)) == "children"
                                               : key.elementsEqual(#""children""#.utf8)
                        if children {
                            try visit(i, true)
                            levels.append(split)
                            split = depth
                        }
                    }
                    end = 0
                case 0x7D, 0x5D:
                    guard depth > 0 else { throw invalid }
                    if depth == split {
                        guard bytes[i] == 0x5D, let parent = levels.popLast() else { throw invalid }
                        try visit?(i, false)
                        split = parent
                    }
                    depth -= 1
                    end = 0
                case 0x3A, 0x20, 0x09, 0x0A, 0x0D: break // colon or whitespace after a key
                default: end = 0
                }
                i += 1
            }
            guard depth == 0 else { throw invalid }
            return false
        }
    }
}
