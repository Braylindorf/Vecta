// XML DOM parser (built on Foundation.XMLParser with external entities disabled) and CSS selector engine.
import Foundation
import VectaCore

/// A child inside an SVG XML element: either a nested element or character text.
enum SVGDOMChild {
    case element(SVGElement)
    case text(String)
}

/// An SVG XML element with parent link for CSS descendant/child matching.
final class SVGElement {
    let tag: String
    /// Lowercased local tag name (without XML namespace prefix), cached once at parse time.
    let localTag: String
    let attributes: [String: String]
    var children: [SVGDOMChild] = []
    weak var parent: SVGElement?

    init(tag: String, attributes: [String: String], parent: SVGElement?) {
        self.tag = tag
        self.localTag = SVGXMLParser.stripPrefix(tag).lowercased()
        self.attributes = attributes
        self.parent = parent
    }

    var id: String? { attributes["id"] }

    var classList: [String] {
        guard let raw = attributes["class"], !raw.isEmpty else { return [] }
        return raw.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    var elementChildren: [SVGElement] {
        children.compactMap { if case .element(let e) = $0 { e } else { nil } }
    }

    /// Concatenated text content of this element and its descendants.
    var textContent: String {
        var out = ""
        for child in children {
            switch child {
            case .text(let t): out += t
            case .element(let e): out += e.textContent
            }
        }
        return out
    }

    /// Resolves `href` or `xlink:href` attribute.
    var href: String? {
        attributes["href"] ?? attributes["xlink:href"]
    }
}

struct SVGDOMDocument {
    let root: SVGElement
    let elementsByID: [String: SVGElement]
    let stylesheet: SVGCSSStylesheet
    let hasAnimationKeyframes: Bool
}

// MARK: - XMLParser-based DOM Builder

enum SVGXMLParser {
    private static let maxDepth = 256
    private static let maxElementCount = 250_000

    static func parse(_ data: Data) throws -> SVGDOMDocument {
        guard !data.isEmpty else {
            throw IOError.unreadable("The SVG file is empty.")
        }
        let delegate = ParserDelegate()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.delegate = delegate

        let ok = parser.parse()
        if let fatal = delegate.fatalError {
            throw fatal
        }
        guard ok, let root = delegate.root else {
            let reason = parser.parserError?.localizedDescription ?? "Malformed XML."
            throw IOError.unreadable("Could not parse SVG XML: \(reason)")
        }

        // Normalize root tag check (allow `svg` or prefixed `svg:svg`).
        let rootLocal = stripPrefix(root.tag).lowercased()
        guard rootLocal == "svg" else {
            throw IOError.unreadable("Expected an <svg> root element, found <\(root.tag)>.")
        }

        var cssText = ""
        for styleElem in delegate.styleElements {
            cssText += "\n"
            cssText += styleElem.textContent
        }
        let (stylesheet, hasKeyframes) = SVGCSSParser.parse(cssText)

        return SVGDOMDocument(
            root: root,
            elementsByID: delegate.elementsByID,
            stylesheet: stylesheet,
            hasAnimationKeyframes: hasKeyframes
        )
    }

    static func stripPrefix(_ tag: String) -> String {
        if let colon = tag.lastIndex(of: ":") {
            return String(tag[tag.index(after: colon)...])
        }
        return tag
    }

    private final class ParserDelegate: NSObject, XMLParserDelegate {
        var root: SVGElement?
        var stack: [SVGElement] = []
        var elementsByID: [String: SVGElement] = [:]
        var styleElements: [SVGElement] = []
        var elementCount = 0
        var fatalError: IOError?

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            elementCount += 1
            if elementCount > maxElementCount {
                fatalError = IOError.unreadable("SVG exceeds the maximum supported element count.")
                parser.abortParsing()
                return
            }
            if stack.count >= maxDepth {
                fatalError = IOError.unreadable("SVG nesting exceeds maximum supported depth.")
                parser.abortParsing()
                return
            }

            let parent = stack.last
            let element = SVGElement(tag: elementName, attributes: attributeDict, parent: parent)
            if let parent {
                parent.children.append(.element(element))
            } else {
                root = element
            }
            if let id = attributeDict["id"], !id.isEmpty, elementsByID[id] == nil {
                elementsByID[id] = element
            }
            if SVGXMLParser.stripPrefix(elementName).lowercased() == "style" {
                styleElements.append(element)
            }
            stack.append(element)
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard let current = stack.last else { return }
            let lastIdx = current.children.count - 1
            if lastIdx >= 0, case .text(var prev) = current.children[lastIdx] {
                current.children[lastIdx] = .text("")
                prev.append(string)
                current.children[lastIdx] = .text(prev)
            } else {
                current.children.append(.text(string))
            }
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            guard let current = stack.last else { return }
            let text = String(decoding: CDATABlock, as: UTF8.self)
            let lastIdx = current.children.count - 1
            if lastIdx >= 0, case .text(var prev) = current.children[lastIdx] {
                current.children[lastIdx] = .text("")
                prev.append(text)
                current.children[lastIdx] = .text(prev)
            } else {
                current.children.append(.text(text))
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if !stack.isEmpty { stack.removeLast() }
        }
    }
}

// MARK: - CSS Stylesheet & Selector Matching

struct SVGCSSDeclaration: Sendable {
    let property: String
    let value: String
    let important: Bool
}

struct SVGCSSSimpleSelector: Sendable {
    var element: String? // nil = universal or omitted
    var id: String?
    var classes: [String] = []

    func matches(_ el: SVGElement) -> Bool {
        if let element, el.localTag != element { return false }
        if let id, el.id != id { return false }
        if !classes.isEmpty {
            let elClasses = el.classList
            for c in classes where !elClasses.contains(c) { return false }
        }
        return true
    }

    var specificity: (Int, Int, Int) {
        (id == nil ? 0 : 1, classes.count, element == nil ? 0 : 1)
    }
}

enum SVGCSSCombinator: Sendable {
    case descendant
    case child
}

struct SVGCSSSelector: Sendable {
    /// Ordered from leftmost to rightmost; `parts.last` matches the target element.
    var parts: [SVGCSSSimpleSelector]
    /// Combinator between `parts[i]` and `parts[i + 1]`.
    var combinators: [SVGCSSCombinator]

    var specificity: (Int, Int, Int) {
        parts.reduce((0, 0, 0)) { acc, s in
            let sp = s.specificity
            return (acc.0 + sp.0, acc.1 + sp.1, acc.2 + sp.2)
        }
    }

    func matches(_ element: SVGElement) -> Bool {
        guard let last = parts.last, last.matches(element) else { return false }
        return matchPrefix(partIndex: parts.count - 2, current: element)
    }

    private func matchPrefix(partIndex: Int, current: SVGElement) -> Bool {
        if partIndex < 0 { return true }
        let combinator = combinators[partIndex]
        let selector = parts[partIndex]
        switch combinator {
        case .child:
            guard let parent = current.parent, selector.matches(parent) else { return false }
            return matchPrefix(partIndex: partIndex - 1, current: parent)
        case .descendant:
            var ancestor = current.parent
            while let a = ancestor {
                if selector.matches(a) && matchPrefix(partIndex: partIndex - 1, current: a) {
                    return true
                }
                ancestor = a.parent
            }
            return false
        }
    }
}

struct SVGCSSRule: Sendable {
    let selector: SVGCSSSelector
    let declarations: [SVGCSSDeclaration]
    let order: Int
}

struct SVGCSSStylesheet: Sendable {
    let rules: [SVGCSSRule]
    private let byID: [String: [SVGCSSRule]]
    private let byClass: [String: [SVGCSSRule]]
    private let byElement: [String: [SVGCSSRule]]
    private let universal: [SVGCSSRule]

    var isEmpty: Bool { rules.isEmpty }

    init(rules: [SVGCSSRule]) {
        self.rules = rules
        var byID: [String: [SVGCSSRule]] = [:]
        var byClass: [String: [SVGCSSRule]] = [:]
        var byElement: [String: [SVGCSSRule]] = [:]
        var universal: [SVGCSSRule] = []

        for rule in rules {
            guard let target = rule.selector.parts.last else { continue }
            if let id = target.id {
                byID[id, default: []].append(rule)
            } else if let firstClass = target.classes.first {
                byClass[firstClass, default: []].append(rule)
            } else if let elem = target.element {
                byElement[elem, default: []].append(rule)
            } else {
                universal.append(rule)
            }
        }
        self.byID = byID
        self.byClass = byClass
        self.byElement = byElement
        self.universal = universal
    }

    /// Returns all declarations from `<style>` matching `element`, ordered from lowest to highest priority.
    func declarations(for element: SVGElement) -> [SVGCSSDeclaration] {
        guard !rules.isEmpty else { return [] }
        var matched: [(specificity: (Int, Int, Int), order: Int, decl: SVGCSSDeclaration)] = []
        var seenOrders: Set<Int> = []

        func consider(_ candidates: [SVGCSSRule]?) {
            guard let candidates else { return }
            for rule in candidates where rule.selector.matches(element) {
                if seenOrders.insert(rule.order).inserted {
                    let sp = rule.selector.specificity
                    for decl in rule.declarations {
                        matched.append((sp, rule.order, decl))
                    }
                }
            }
        }

        if let id = element.id {
            consider(byID[id])
        }
        if !byClass.isEmpty, let rawClass = element.attributes["class"], !rawClass.isEmpty {
            for cls in rawClass.split(whereSeparator: { $0.isWhitespace }) {
                consider(byClass[String(cls)])
            }
        }
        consider(byElement[element.localTag])
        if !universal.isEmpty {
            consider(universal)
        }

        guard !matched.isEmpty else { return [] }
        if matched.count > 1 {
            matched.sort { a, b in
                if a.decl.important != b.decl.important { return !a.decl.important }
                if a.specificity != b.specificity { return a.specificity < b.specificity }
                return a.order < b.order
            }
        }
        return matched.map(\.decl)
    }
}

enum SVGCSSParser {
    static func parse(_ rawCSS: String) -> (stylesheet: SVGCSSStylesheet, hasKeyframes: Bool) {
        let stripped = stripComments(rawCSS)
        var hasKeyframes = false
        var rules: [SVGCSSRule] = []
        var order = 0
        let chars = Array(stripped)
        var i = 0

        while i < chars.count {
            while i < chars.count && chars[i].isWhitespace { i += 1 }
            if i >= chars.count { break }

            // Handle @-rules (e.g. @keyframes, @media, @import)
            if chars[i] == "@" {
                let start = i
                while i < chars.count && chars[i] != "{" && chars[i] != ";" { i += 1 }
                let header = String(chars[start..<i]).lowercased()
                if header.contains("keyframes") { hasKeyframes = true }
                if i < chars.count && chars[i] == ";" {
                    i += 1
                } else if i < chars.count && chars[i] == "{" {
                    // Skip nested block safely.
                    var depth = 0
                    while i < chars.count {
                        if chars[i] == "{" { depth += 1 }
                        else if chars[i] == "}" {
                            depth -= 1
                            if depth == 0 { i += 1; break }
                        }
                        i += 1
                    }
                }
                continue
            }

            let selStart = i
            while i < chars.count && chars[i] != "{" { i += 1 }
            guard i < chars.count else { break }
            let selectorList = String(chars[selStart..<i])
            i += 1 // skip '{'

            let bodyStart = i
            var depth = 1
            while i < chars.count && depth > 0 {
                if chars[i] == "{" { depth += 1 }
                else if chars[i] == "}" { depth -= 1 }
                if depth > 0 { i += 1 }
            }
            let body = String(chars[bodyStart..<i])
            if i < chars.count && chars[i] == "}" { i += 1 }

            let declarations = parseDeclarations(body)
            guard !declarations.isEmpty else { continue }

            for rawSel in selectorList.split(separator: ",") {
                if let selector = parseSelector(String(rawSel)) {
                    rules.append(SVGCSSRule(selector: selector, declarations: declarations, order: order))
                    order += 1
                }
            }
        }

        return (SVGCSSStylesheet(rules: rules), hasKeyframes)
    }

    /// Parses semicolon-separated CSS declarations (used for both `<style>` blocks and inline `style="..."`).
    static func parseDeclarations(_ raw: String) -> [SVGCSSDeclaration] {
        var result: [SVGCSSDeclaration] = []
        let cleaned = stripComments(raw)
        for entry in cleaned.split(separator: ";") {
            guard let colon = entry.firstIndex(of: ":") else { continue }
            let prop = entry[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var val = entry[entry.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prop.isEmpty, !val.isEmpty else { continue }

            var important = false
            if val.lowercased().hasSuffix("!important") {
                important = true
                val = String(val.dropLast(10)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !val.isEmpty {
                result.append(SVGCSSDeclaration(property: prop, value: val, important: important))
            }
        }
        return result
    }

    private static func parseSelector(_ raw: String) -> SVGCSSSelector? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Ignore unsupported pseudo-classes/attributes gracefully rather than mis-matching everything.
        if trimmed.contains(":") || trimmed.contains("[") || trimmed.contains("+") || trimmed.contains("~") {
            return nil
        }

        var parts: [SVGCSSSimpleSelector] = []
        var combinators: [SVGCSSCombinator] = []
        let chars = Array(trimmed)
        var i = 0

        while i < chars.count {
            while i < chars.count && chars[i].isWhitespace { i += 1 }
            if i >= chars.count { break }

            if chars[i] == ">" {
                if parts.isEmpty { return nil }
                if combinators.count < parts.count { combinators.append(.child) }
                else { combinators[combinators.count - 1] = .child }
                i += 1
                continue
            }

            if !parts.isEmpty && combinators.count < parts.count {
                combinators.append(.descendant)
            }

            let start = i
            while i < chars.count && !chars[i].isWhitespace && chars[i] != ">" { i += 1 }
            let token = String(chars[start..<i])
            guard let simple = parseSimpleSelector(token) else { return nil }
            parts.append(simple)
        }

        guard !parts.isEmpty, combinators.count == parts.count - 1 else { return nil }
        return SVGCSSSelector(parts: parts, combinators: combinators)
    }

    private static func parseSimpleSelector(_ token: String) -> SVGCSSSimpleSelector? {
        var sel = SVGCSSSimpleSelector()
        let chars = Array(token)
        var i = 0
        var recognizedAny = false

        while i < chars.count {
            let c = chars[i]
            if c == "*" {
                recognizedAny = true
                i += 1
            } else if c == "." {
                i += 1
                let start = i
                while i < chars.count && chars[i] != "." && chars[i] != "#" { i += 1 }
                let cls = String(chars[start..<i])
                guard !cls.isEmpty else { return nil }
                sel.classes.append(cls)
                recognizedAny = true
            } else if c == "#" {
                i += 1
                let start = i
                while i < chars.count && chars[i] != "." && chars[i] != "#" { i += 1 }
                let id = String(chars[start..<i])
                guard !id.isEmpty else { return nil }
                sel.id = id
                recognizedAny = true
            } else {
                let start = i
                while i < chars.count && chars[i] != "." && chars[i] != "#" { i += 1 }
                let elem = String(chars[start..<i]).lowercased()
                guard !elem.isEmpty else { return nil }
                sel.element = elem
                recognizedAny = true
            }
        }
        return recognizedAny ? sel : nil
    }

    private static func stripComments(_ s: String) -> String {
        guard s.contains("/*") else { return s }
        var out = ""
        out.reserveCapacity(s.count)
        let chars = Array(s)
        var i = 0
        while i < chars.count {
            if i + 1 < chars.count && chars[i] == "/" && chars[i + 1] == "*" {
                i += 2
                while i + 1 < chars.count && !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
                i = min(i + 2, chars.count)
            } else {
                out.append(chars[i])
                i += 1
            }
        }
        return out
    }
}
