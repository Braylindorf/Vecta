import Foundation
import VectaCore

/// Quartz writes PDF transparency forms in sRGB even when their artwork and output
/// intent are CMYK. Set the blend space on the forms Quartz just wrote, leaving their
/// content, image streams, fonts, and paint colour spaces intact.
enum PDFTransparency {
    static func hasForms(in data: Data) -> Bool {
        data.range(of: Data("/Transparency".utf8)) != nil
    }

    static func settingBlendSpace(in data: Data, profile: ResolvedProfile, embed: Bool) throws -> Data {
        guard let index = Index(data) else { throw invalidIndex }
        let device = profile.colorModel == .cmyk ? "/DeviceCMYK" : "/DeviceRGB"
        let space = embed ? "\(index.size) 0 R" : device
        let objects = index.objects.sorted { $0.offset < $1.offset }
        var replacements: [Int: (String, Int)] = [:]
        for (i, object) in objects.enumerated() {
            let end = i + 1 < objects.count ? objects[i + 1].offset : index.offset
            // Quartz emits a short Form header followed by a compressed stream. Only inspect the
            // header at an xref-verified object boundary, never colour strings inside stream data.
            let prefix = String(decoding: data[object.offset..<min(end, object.offset + 2048)], as: UTF8.self)
            guard let stream = prefix.range(of: "\nstream") else { continue }
            let header = String(prefix[..<stream.lowerBound])
            guard header.range(of: #"/Subtype\s+/Form\b"#, options: .regularExpression) != nil,
                  let groupRange = header.range(of: #"/Group\s*<<[^>]*>>"#, options: .regularExpression) else { continue }
            let group = header[groupRange]
            guard group.range(of: #"/S\s*/Transparency\b"#, options: .regularExpression) != nil else { continue }
            guard let color = group.range(of: #"/CS\s+(?:\d+\s+\d+\s+R|/[A-Za-z]+)"#,
                                          options: .regularExpression) else { throw invalidIndex }
            var revised = header
            revised.replaceSubrange(color, with: "/CS \(space)")
            replacements[object.number] = (revised, header.utf8.count)
        }
        guard !replacements.isEmpty else { return data }
        guard let first = objects.first else { throw invalidIndex }

        var revised = Data(data[..<first.offset])
        var offsets = [Int: Int](minimumCapacity: objects.count + 2)
        for (i, object) in objects.enumerated() {
            let end = i + 1 < objects.count ? objects[i + 1].offset : index.offset
            offsets[object.number] = revised.count
            if let (header, length) = replacements[object.number] {
                revised.append(contentsOf: header.utf8)
                revised.append(data[(object.offset + length)..<end])
            } else {
                revised.append(data[object.offset..<end])
            }
        }
        let size = index.size + (embed ? 2 : 0)
        if embed {
            let color = index.size
            let icc = color + 1
            offsets[color] = revised.count
            revised.append(contentsOf: "\(color) 0 obj\n[/ICCBased \(icc) 0 R]\nendobj\n".utf8)
            offsets[icc] = revised.count
            revised.append(contentsOf: "\(icc) 0 obj\n<< /N \(profile.channelCount) /Alternate \(device) /Length \(profile.data.count) >>\nstream\n".utf8)
            revised.append(profile.data)
            revised.append(contentsOf: "\nendstream\nendobj\n".utf8)
        }
        let xref = revised.count
        revised.append(contentsOf: "xref\n0 \(size)\n0000000000 65535 f \n".utf8)
        let generations = Dictionary(uniqueKeysWithValues: index.objects.map { ($0.number, $0.generation) })
        for number in 1..<size {
            if let offset = offsets[number] {
                revised.append(contentsOf: String(format: "%010lld %05d n \n", Int64(offset), generations[number] ?? 0).utf8)
            } else {
                revised.append(contentsOf: "0000000000 00000 f \n".utf8)
            }
        }
        let trailer = index.trailer.replacingOccurrences(of: #"/Size\s+\d+"#, with: "/Size \(size)", options: .regularExpression)
        revised.append(contentsOf: "trailer\n\(trailer)\nstartxref\n\(xref)\n%%EOF\n".utf8)
        return revised
    }

    private static var invalidIndex: IOError { .writeFailed("The PDF transparency blend space could not be set.") }

    /// A fresh Quartz PDF uses a classic cross-reference table.
    private struct Index {
        struct Object {
            let number: Int
            let generation: Int
            let offset: Int
        }

        let offset: Int
        let size: Int
        let objects: [Object]
        let trailer: String

        init?(_ data: Data) {
            guard let marker = data.range(of: Data("startxref".utf8), options: .backwards),
                  let start = String(decoding: data[marker.upperBound...], as: UTF8.self).split(whereSeparator: \.isWhitespace).first,
                  let offset = Int(start), offset > 0, offset < marker.lowerBound else { return nil }
            let table = String(decoding: data[offset..<marker.lowerBound], as: UTF8.self)
            guard let delimiter = table.range(of: "trailer") else { return nil }
            let trailer = String(table[delimiter.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let sizeRange = trailer.range(of: #"/Size\s+\d+"#, options: .regularExpression),
                  let sizeField = trailer[sizeRange].split(whereSeparator: \.isWhitespace).last,
                  let size = Int(sizeField), size > 1 else { return nil }
            let fields = table[..<delimiter.lowerBound].split(whereSeparator: \.isWhitespace)
            guard fields.first == "xref", size <= fields.count else { return nil }
            var objects: [Object] = []
            var numbers = Set<Int>(), positions = Set<Int>()
            var i = 1
            while i + 1 < fields.count {
                guard let first = Int(fields[i]), let count = Int(fields[i + 1]), first >= 0, first < size,
                      count > 0, count <= size - first, count <= (fields.count - i - 2) / 3 else { return nil }
                i += 2
                for number in first..<(first + count) {
                    defer { i += 3 }
                    if fields[i + 2] == "f" { continue }
                    guard fields[i + 2] == "n", number > 0, let position = Int(fields[i]), position > 0, position < offset,
                          let generation = Int(fields[i + 1]), (0..<65535).contains(generation),
                          numbers.insert(number).inserted, positions.insert(position).inserted else { return nil }
                    objects.append(Object(number: number, generation: generation, offset: position))
                }
            }
            guard i == fields.count else { return nil }
            self.offset = offset
            self.size = size
            self.objects = objects
            self.trailer = trailer
        }
    }
}
