import Foundation

/// Ink values a CMYK-to-CMYK profile conversion keeps exactly, the way print tools offer "preserve numbers".
/// Paper (0/0/0/0) is always kept.
public struct InkPreservation: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    /// Black-only colours (0/0/0/K and gray inks) keep their numbers, so black text stays on the K plate.
    public static let blackOnly = InkPreservation(rawValue: 1 << 0)
    /// Colours made of a single process ink at any amount (a pure C, M, Y or K tint) keep their numbers.
    public static let purePrimaries = InkPreservation(rawValue: 1 << 1)
    /// Both of the above.
    public static let numbers: InkPreservation = [.blackOnly, .purePrimaries]
}

// MARK: - Visiting and mapping every colour

public extension Document {
    /// Calls `body` with every document colour: fills, strokes and gradient stops, effect colours, text run fills,
    /// swatches and artboard backgrounds. Layer selection colours are interface colours and are not included.
    func forEachColor(_ body: (RGBAColor) -> Void) {
        var document = self
        withoutActuallyEscaping(body) { body in ColorMapper { body($0); return $0 }.map(&document) }
    }

    /// A copy with `transform` applied to every document colour (see `forEachColor`). Only nodes with a colour
    /// that actually changes are written, so untouched nodes keep their storage and revision; a group is
    /// rewritten only when a descendant changed.
    func mappingColors(_ transform: (RGBAColor) -> RGBAColor) -> Document {
        var document = self
        withoutActuallyEscaping(transform) { ColorMapper($0).map(&document) }
        return document
    }
}

/// Walks every colour site in a document and rebuilds only what changed.
private struct ColorMapper {
    let transform: (RGBAColor) -> RGBAColor
    init(_ transform: @escaping (RGBAColor) -> RGBAColor) { self.transform = transform }

    func map(_ document: inout Document) {
        for l in document.layers.indices {
            // Enter the mutable layer only when its first change is found. On native read this lets
            // replaced nodes go immediately; a live document still shares its unchanged history.
            for i in document.layers[l].children.indices {
                if let first = node(document.layers[l].children[i]) {
                    mapChildren(&document.layers[l].children, from: i, first: first)
                    break
                }
            }
        }
        for i in document.swatches.indices {
            if let p = paint(document.swatches[i].paint) { document.swatches[i].paint = p }
        }
        for i in document.artboards.indices {
            if let bg = document.artboards[i].background, let c = color(bg) { document.artboards[i].background = c }
        }
    }

    private func mapChildren(_ children: inout [Node], from firstIndex: Int, first: Node) {
        children[firstIndex] = first
        for i in (firstIndex + 1)..<children.count {
            if let changed = node(children[i]) { children[i] = changed }
        }
    }

    func color(_ c: RGBAColor) -> RGBAColor? {
        let n = transform(c)
        return n == c ? nil : n
    }

    func paint(_ p: Paint) -> Paint? {
        switch p {
        case .solid(let c): return color(c).map(Paint.solid)
        case .gradient(var g):
            var changed = false
            for i in g.stops.indices { if let c = color(g.stops[i].color) { g.stops[i].color = c; changed = true } }
            return changed ? .gradient(g) : nil
        }
    }

    func effect(_ e: Effect) -> Effect? {
        switch e {
        case .dropShadow(let offset, let blur, let c): color(c).map { .dropShadow(offset: offset, blur: blur, color: $0) }
        case .innerShadow(let offset, let blur, let c): color(c).map { .innerShadow(offset: offset, blur: blur, color: $0) }
        case .outerGlow(let blur, let c): color(c).map { .outerGlow(blur: blur, color: $0) }
        case .gaussianBlur, .feather: nil
        }
    }

    func appearance(_ a: Appearance) -> Appearance? {
        var out = a, changed = false
        for i in a.fills.indices { if let p = paint(a.fills[i].paint) { out.fills[i].paint = p; changed = true } }
        for i in a.strokes.indices { if let p = paint(a.strokes[i].paint) { out.strokes[i].paint = p; changed = true } }
        for i in a.effects.indices { if let e = effect(a.effects[i]) { out.effects[i] = e; changed = true } }
        return changed ? out : nil
    }

    // Keep appearance and text values out of the recursive frame. Native reads refresh previews
    // on worker threads, where retaining those values for every ancestor exhausts the stack.
    func node(_ n: Node) -> Node? {
        var result = mapOwnColors(n)
        guard var group = n.group else { return result }
        var changed = false
        for i in group.children.indices {
            if let child = node(group.children[i]) {
                group.children[i] = child
                changed = true
            }
        }
        if changed {
            var copy = result ?? n
            copy.group = group
            result = copy
        }
        return result
    }

    private func mapOwnColors(_ n: Node) -> Node? {
        let newAppearance = appearance(n.appearance)
        var newContent: NodeContent?
        if var t = n.text {
            var changed = false
            for i in t.runs.indices {
                if let fill = t.runs[i].style.fill, let p = paint(fill) { t.runs[i].style.fill = p; changed = true }
            }
            if changed { newContent = .text(t) }
        }
        guard newAppearance != nil || newContent != nil else { return nil }
        var copy = n
        if let newAppearance { copy.appearance = newAppearance }
        if let newContent { copy.content = newContent }
        return copy
    }
}

// MARK: - Colour conversions

public extension Document {
    /// The colour engine for this document's colour settings.
    func colorEngine() throws -> ColorEngine { try ColorEngine(settings: colorSettings) }

    /// A copy with every ink colour's preview recomputed through the current profiles. Use after a profile or
    /// intent is assigned; ink values and RGB colours are unchanged.
    func refreshingColorPreviews() throws -> Document {
        var document = self
        try document.refreshColorPreviews()
        return document
    }

    /// Refreshes ink previews in place so a freshly decoded document can reuse its storage.
    mutating func refreshColorPreviews() throws {
        try refreshColorPreviews(validatedEngine: nil)
    }

    private mutating func refreshColorPreviews(validatedEngine: ColorEngine?) throws {
        var recipes = Set<InkComponents>()
        forEachColor { if let inks = $0.inks { recipes.insert(inks) } }
        guard !recipes.isEmpty else { return }
        let inks = Array(recipes)
        let engine = try validatedEngine ?? colorEngine()
        let previews = try engine.previews(inks)
        let table = Dictionary(uniqueKeysWithValues: zip(inks, previews))
        ColorMapper { color in
            guard let inks = color.inks, let preview = table[inks] else { return color }
            return RGBAColor(inks: inks, preview: preview, a: color.a)
        }.map(&self)
    }

    /// Assigns new colour settings without converting colour numbers ("Assign Profile"): RGB colours keep their
    /// values in the new RGB space, ink colours keep their inks and get previews through the new profiles.
    func assigningColorSettings(_ settings: ColorSettings) throws -> Document {
        // An assignment must validate the chosen profiles even when there are no ink colours.
        let engine = try ColorEngine(settings: settings)
        var document = self
        document.colorSettings = settings
        try document.refreshColorPreviews(validatedEngine: engine)
        return document
    }

    /// Converts the document to CMYK: every RGB colour (fills, strokes, gradient stops, effect colours, text run
    /// fills, swatches, artboard backgrounds) is separated through the CMYK profile with the document's intent and
    /// gets the preview of its separation. Colours that already have inks keep them exactly. Placed images are
    /// not changed; the canvas soft-proofs them.
    func convertedToCMYK() throws -> Document {
        var settings = colorSettings
        settings.mode = .cmyk
        let engine = try ColorEngine(settings: settings)
        var document = try converting(where: { _ in true }) { try engine.separated($0) }
        document.colorSettings = settings
        return document
    }

    /// Converts the document to RGB: every colour drops its inks and keeps its preview as its RGB value.
    func convertedToRGB() -> Document {
        var document = mappingColors { color in
            var plain = color
            plain.inks = nil
            return plain
        }
        document.colorSettings.mode = .rgb
        return document
    }

    /// Converts ink values to another press condition ("Convert to Profile"): every process recipe is converted
    /// from the current CMYK profile to `profile` with `intent` (default: the document's) and black point
    /// compensation (default: the document's), except values `preserving` keeps. Gray inks that are not kept
    /// become process colours; spot inks keep their name and tint and have their recipe converted. RGB colours
    /// are unchanged. Every ink colour's preview is then recomputed through the new profile.
    func convertedToCMYKProfile(_ profile: ColorProfile, intent: RenderingIntent? = nil,
                                blackPointCompensation: Bool? = nil, preserving: InkPreservation = []) throws -> Document {
        let old = try colorEngine()
        var settings = colorSettings
        settings.cmykProfile = profile
        let new = try ColorEngine(settings: settings)
        var document = self
        document.colorSettings = settings
        if old.cmykProfile == new.cmykProfile { return try document.refreshingColorPreviews() }
        let conversion = try ColorConversion.make(from: old.cmykProfile, to: new.cmykProfile, purpose: .profileConversion, intent: intent ?? colorSettings.intent,
                                                  blackPointCompensation: blackPointCompensation ?? colorSettings.blackPointCompensation)
        return try document.converting(where: { $0.inks != nil }) { colors in
            // The full-strength recipe of each colour (a spot's tint is applied after conversion).
            let recipes: [(c: Double, m: Double, y: Double, k: Double)] = colors.map { color in
                switch color.inks {
                case .spot(_, _, let c, let m, let y, let k): (c, m, y, k)
                case let inks?: inks.process
                case nil: (0, 0, 0, 0)
                }
            }
            func kept(_ r: (c: Double, m: Double, y: Double, k: Double)) -> Bool {
                let used = [r.c, r.m, r.y, r.k].filter { $0 != 0 }.count
                if used == 0 { return true }
                if preserving.contains(.blackOnly), r.c == 0, r.m == 0, r.y == 0 { return true }
                return preserving.contains(.purePrimaries) && used == 1
            }
            let convertIndices = recipes.indices.filter { !kept(recipes[$0]) }
            let input = convertIndices.flatMap { i in [recipes[i].c, recipes[i].m, recipes[i].y, recipes[i].k].map { Float($0) } }
            let output = try conversion.convert(input)
            var converted = recipes
            for (j, i) in convertIndices.enumerated() {
                converted[i] = (ColorEngine.unit(output[j * 4]), ColorEngine.unit(output[j * 4 + 1]),
                                ColorEngine.unit(output[j * 4 + 2]), ColorEngine.unit(output[j * 4 + 3]))
            }
            let converting = Set(convertIndices)
            let inks: [InkComponents] = colors.indices.map { i in
                let r = converted[i]
                switch colors[i].inks {
                case .spot(let name, let tint, _, _, _, _)?: return .spot(name: name, tint: tint, c: r.c, m: r.m, y: r.y, k: r.k)
                case .gray(let k)? where !converting.contains(i): return .gray(k: k)
                case .cmyk? where !converting.contains(i): return colors[i].inks ?? .cmyk(c: r.c, m: r.m, y: r.y, k: r.k)
                default: return .cmyk(c: r.c, m: r.m, y: r.y, k: r.k)
                }
            }
            let previews = try new.previews(inks)
            return colors.indices.map { RGBAColor(inks: inks[$0], preview: previews[$0], a: colors[$0].a) }
        }
    }

    /// Converts RGB colour values to another RGB working space with `intent` (default: the document's) and black
    /// point compensation (default: the document's), so they look the same; ink colours keep their inks and get
    /// previews in the new space.
    func convertedToRGBProfile(_ profile: ColorProfile, intent: RenderingIntent? = nil,
                               blackPointCompensation: Bool? = nil) throws -> Document {
        let old = try colorEngine()
        var settings = colorSettings
        settings.rgbProfile = profile
        let new = try ColorEngine(settings: settings)
        var document = self
        document.colorSettings = settings
        if old.rgbProfile == new.rgbProfile { return try document.refreshingColorPreviews() }
        let conversion = try ColorConversion.make(from: old.rgbProfile, to: new.rgbProfile, purpose: .profileConversion, intent: intent ?? colorSettings.intent,
                                                  blackPointCompensation: blackPointCompensation ?? colorSettings.blackPointCompensation)
        return try document.converting(where: { _ in true }) { colors in
            let rgbIndices = colors.indices.filter { colors[$0].inks == nil }
            let output = try conversion.convert(rgbIndices.flatMap { [Float(colors[$0].r), Float(colors[$0].g), Float(colors[$0].b)] })
            var out = try new.refreshed(colors)
            for (j, i) in rgbIndices.enumerated() {
                out[i].r = ColorEngine.unit(output[j * 3]); out[i].g = ColorEngine.unit(output[j * 3 + 1])
                out[i].b = ColorEngine.unit(output[j * 3 + 2])
            }
            return out
        }
    }

    /// Collects the distinct colours `needs` selects, converts them in one batch and writes the results back,
    /// touching only nodes whose colours change.
    private func converting(where needs: (RGBAColor) -> Bool, _ batch: ([RGBAColor]) throws -> [RGBAColor]) throws -> Document {
        var unique: [RGBAColor] = [], seen = Set<RGBAColor>()
        forEachColor { if needs($0), seen.insert($0).inserted { unique.append($0) } }
        guard !unique.isEmpty else { return self }
        let converted = try batch(unique)
        guard converted.count == unique.count else { throw ColorEngineError.conversionFailed("A batch returned the wrong number of colours.") }
        let table = Dictionary(zip(unique, converted), uniquingKeysWith: { a, _ in a })
        return mappingColors { table[$0] ?? $0 }
    }
}
