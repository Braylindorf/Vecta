import Foundation
import Testing
import VectaCore
@testable import VectaIO

@Suite struct NativeHierarchyTests {
    @Test func largeLayerWithDeepTextAndEffects() throws {
        let text = Node(content: .text(TextContent("Example", at: .zero)),
                        appearance: Appearance(effects: [.gaussianBlur(radius: 4)]))
        var node = text
        for _ in 0..<101 { node = .group([node]) }
        var layer = Layer(name: "Mixed")
        layer.children = (0..<2_000).map { i in
            Node.path(.rect(CGRect(x: i, y: 0, width: 4, height: 5)))
        }
        layer.children.insert(node, at: 800)
        let data = try NativeFastJSON.encodeDocumentManifest(Document(artboards: [], layers: [layer]))
        try #require(data.count > NativeFastJSON.parallelDecodeThreshold)
        for threshold in [0, Int.max] {
            let manifest = try NativeFastJSON.decodeDocumentManifest(data, threshold: threshold)
            let doc = Document(artboards: [], layers: manifest.layers)
            #expect(doc.ancestors(of: text.id).count == 101)
            #expect(doc.node(text.id)?.text == text.text)
            #expect(doc.node(text.id)?.appearance == text.appearance)
            #expect(doc.layers[0].children.map(\.id) == layer.children.map(\.id))
        }
        let fragment = try DocumentFragment(decoding: DocumentFragment(nodes: [node]).encoded())
        #expect(fragment.nodes.first?.id == node.id)
    }

    @Test func restoreSiblingsAndMasksInPaintOrder() throws {
        let name = #"\"children\": [}, [[["#
        let box = Node.path(.rect(CGRect(x: 10, y: 3, width: 5, height: 11)), name: name)
        let mask = Node.path(.ellipse(in: CGRect(x: 2, y: 1, width: 8, height: 20)))
        let clip = Node.group([box, mask], name: name, isClipGroup: true)
        var deep = clip
        for _ in 1..<NativeHierarchy.maxGroups { deep = .group([.group([]), deep]) }
        let sibling = Node.group([.group([]), .group([])])
        let doc = Document(artboards: [], layers: [
            Layer(name: name, children: [.group([]), deep, sibling]),
            Layer(name: "Top", children: [.group([.group([])])])
        ])
        let json = try NativeFastJSON.encodeDocumentManifest(doc)
        let escaped = String(decoding: json, as: UTF8.self)
            .replacingOccurrences(of: #""children":["#, with: #""chil\u0064ren" : ["#)
        for data in [json, Data(escaped.utf8)] {
            let manifest = try NativeFastJSON.decodeDocumentManifest(data, threshold: 0)
            #expect(manifest.layers.map(\.id) == doc.layers.map(\.id))
            #expect(manifest.layers[0].children.map(\.id) == doc.layers[0].children.map(\.id))
            #expect(manifest.layers[1].children.first?.children.count == 1)
            var group = manifest.layers[0].children[1]
            for _ in 1..<NativeHierarchy.maxGroups {
                #expect(group.children.first?.children.isEmpty == true)
                group = try #require(group.children.last)
            }
            #expect(group.group?.isClipGroup == true)
            #expect(group.children.map(\.id) == [box.id, mask.id])
            #expect(group.children.first?.name == name)
        }
        #expect(throws: (any Error).self) { try NativeFastJSON.decodeDocumentManifest(json.dropLast()) }
    }
}
