import CoreGraphics
import Foundation
import Testing
import VectaCore
@testable import VectaIO

@Suite struct SVGImportTests {
    private func parseSVG(_ xml: String, name: String = "Test") throws -> ImportResult {
        try DocumentIO.read(Data(xml.utf8), format: .svg, name: name)
    }

    // MARK: - Root <svg>, CSS units, viewBox, preserveAspectRatio

    @Test func rootUnitsAndViewBoxMapping() throws {
        // 100x100 SVG opens as 100x100 pt artboard (1 CSS px = 1 Vecta pt).
        let simple = try parseSVG(#"<svg width="100" height="100"><rect x="10" y="20" width="30" height="40"/></svg>"#)
        #expect(simple.document.artboards.count == 1)
        #expect(simple.document.artboards[0].frame == CGRect(x: 0, y: 0, width: 100, height: 100))

        // Every physical CSS unit converts per CSS Values & Units (1in = 96px, 1pt = 4/3px, etc.)
        let inches = try parseSVG(#"<svg width="2in" height="2.54cm"></svg>"#)
        #expect(abs(inches.document.artboards[0].frame.width - 192) < 1e-3)
        #expect(abs(inches.document.artboards[0].frame.height - 96) < 1e-3)

        let mmAndPt = try parseSVG(#"<svg width="25.4mm" height="72pt"></svg>"#)
        #expect(abs(mmAndPt.document.artboards[0].frame.width - 96) < 1e-3)
        #expect(abs(mmAndPt.document.artboards[0].frame.height - 96) < 1e-3)

        let pcAndQ = try parseSVG(#"<svg width="6pc" height="101.6q"></svg>"#)
        #expect(abs(pcAndQ.document.artboards[0].frame.width - 96) < 1e-3)
        #expect(abs(pcAndQ.document.artboards[0].frame.height - 96) < 1e-3)

        // viewBox + preserveAspectRatio="xMidYMid meet" maps centered square into wide artboard.
        let vbMeet = try parseSVG("""
            <svg width="200" height="100" viewBox="0 0 100 100" preserveAspectRatio="xMidYMid meet">
              <rect x="0" y="0" width="100" height="100"/>
            </svg>
            """)
        let rectBounds = vbMeet.document.layers[0].children[0].geometryBounds
        #expect(abs(rectBounds.minX - 50) < 1e-3)
        #expect(abs(rectBounds.minY - 0) < 1e-3)
        #expect(abs(rectBounds.width - 100) < 1e-3)
        #expect(abs(rectBounds.height - 100) < 1e-3)

        // preserveAspectRatio="none" stretches non-uniformly.
        let vbNone = try parseSVG("""
            <svg width="200" height="100" viewBox="0 0 100 100" preserveAspectRatio="none">
              <rect x="0" y="0" width="100" height="100"/>
            </svg>
            """)
        let stretched = vbNone.document.layers[0].children[0].geometryBounds
        #expect(abs(stretched.width - 200) < 1e-3)
        #expect(abs(stretched.height - 100) < 1e-3)
    }

    // MARK: - Complete SVG Path Grammar

    @Test func completePathGrammarIncludingArcsAndMissingSeparators() throws {
        // Exercises M, implicit L, l, H, h, V, v, C, c, S, s, Q, q, T, t, A, a, Z, exponents, missing separators, compact arc flags
        let d = "M10-20 30-20l1e1 0H50h10V0v10C60 20 70 20 80 10S100 0 110 10Q120 30 130 10T150 10a25,25 0 1050,0Z"
        let path = SVGPathParser.parsePath(d)
        #expect(path.subpaths.count == 1)
        let sub = path.subpaths[0]
        #expect(sub.isClosed)
        #expect(sub.anchors[0].point == CGPoint(x: 10, y: -20))
        #expect(sub.anchors[1].point == CGPoint(x: 30, y: -20))
        #expect(sub.anchors[2].point == CGPoint(x: 40, y: -20))
        #expect(sub.anchors[3].point == CGPoint(x: 50, y: -20))
        #expect(sub.anchors[4].point == CGPoint(x: 60, y: -20))
        #expect(sub.anchors[5].point == CGPoint(x: 60, y: 0))
        #expect(sub.anchors[6].point == CGPoint(x: 60, y: 10))
        // Verify arc endpoint reached (150 + 50, 10) = (200, 10)
        #expect(abs(sub.anchors.last!.point.x - 200) < 1e-6)
        #expect(abs(sub.anchors.last!.point.y - 10) < 1e-6)

        // Compact decimal separators: `.5.5` and `1e-1-2`
        let compact = SVGPathParser.parsePath("M.5.5L1e1-2.5.5")
        #expect(compact.subpaths[0].anchors[0].point == CGPoint(x: 0.5, y: 0.5))
        #expect(compact.subpaths[0].anchors[1].point == CGPoint(x: 10, y: -2.5))

        // Verify semicircular arc points lie on circle of radius 50 centered at (50, 50)
        let arcPath = SVGPathParser.parsePath("M 0 50 A 50 50 0 0 1 100 50")
        let segs = arcPath.subpaths[0].segments
        #expect(segs.count == 2) // 180 degrees splits into two 90-degree cubics
        for seg in segs {
            for t in [0.0, 0.25, 0.5, 0.75, 1.0] {
                let p = seg.point(at: t)
                let dist = hypot(p.x - 50, p.y - 50)
                #expect(abs(dist - 50) < 0.05)
            }
        }
    }

    // MARK: - Basic Shapes & LiveShape Mapping

    @Test func shapesMapToExactLiveShapes() throws {
        let svg = """
        <svg width="200" height="200">
          <rect x="10" y="20" width="60" height="40"/>
          <rect x="10" y="70" width="60" height="40" rx="8"/>
          <rect x="10" y="120" width="60" height="40" rx="10" ry="4"/>
          <circle cx="120" cy="40" r="25"/>
          <ellipse cx="120" cy="110" rx="30" ry="15"/>
          <line x1="5" y1="180" x2="195" y2="185" stroke="black"/>
          <polyline points="0,0 10,10 20,0" fill="none" stroke="black"/>
          <polygon points="0,0 20,0 10,15"/>
        </svg>
        """
        let doc = try parseSVG(svg).document
        let nodes = doc.layers[0].children
        #expect(nodes.count == 8)

        // Plain rect -> LiveShape.rectangle
        if case .rectangle(let frame, let radii, let rot) = nodes[0].pathContent?.liveShape {
            #expect(frame == CGRect(x: 10, y: 20, width: 60, height: 40))
            #expect(radii == [0, 0, 0, 0] && rot == 0)
        } else { Issue.record("Expected LiveShape.rectangle") }

        // Uniform rounded rect -> LiveShape.rectangle with rx=8
        if case .rectangle(_, let radii, _) = nodes[1].pathContent?.liveShape {
            #expect(radii == [8, 8, 8, 8])
        } else { Issue.record("Expected LiveShape.rectangle with corner radii") }

        // Elliptical rx != ry rect -> exact path, nil LiveShape
        #expect(nodes[2].pathContent?.liveShape == nil)
        #expect(nodes[2].pathContent?.path.subpaths.first?.anchors.count == 8)

        // Circle -> LiveShape.ellipse
        if case .ellipse(let frame, _) = nodes[3].pathContent?.liveShape {
            #expect(frame == CGRect(x: 95, y: 15, width: 50, height: 50))
        } else { Issue.record("Expected LiveShape.ellipse for circle") }

        // Ellipse -> LiveShape.ellipse
        if case .ellipse(let frame, _) = nodes[4].pathContent?.liveShape {
            #expect(frame == CGRect(x: 90, y: 95, width: 60, height: 30))
        } else { Issue.record("Expected LiveShape.ellipse") }

        // Line -> LiveShape.line
        if case .line(let a, let b) = nodes[5].pathContent?.liveShape {
            #expect(a == CGPoint(x: 5, y: 180) && b == CGPoint(x: 195, y: 185))
        } else { Issue.record("Expected LiveShape.line") }

        // Polyline -> open path
        #expect(nodes[6].path?.subpaths[0].isClosed == false)
        // Polygon -> closed path
        #expect(nodes[7].path?.subpaths[0].isClosed == true)
    }

    // MARK: - Colors, CSS Selectors, Cascade & Inheritance

    @Test func allColorSyntaxesAndCSSCascade() throws {
        #expect(SVGColor.parseColor("rebeccapurple") == RGBAColor(hex: 0x663399))
        #expect(SVGColor.parseColor("#f0a") == RGBAColor(r: 1, g: 0, b: 0xAA / 255.0))
        #expect(SVGColor.parseColor("#112233") == RGBAColor(hex: 0x112233))
        #expect(SVGColor.parseColor("#ff000080")!.a > 0.49 && SVGColor.parseColor("#ff000080")!.a < 0.51)
        #expect(SVGColor.parseColor("rgb(255, 0, 128)")!.r == 1)
        #expect(abs(SVGColor.parseColor("rgba(0, 100%, 0%, 0.5)")!.g - 1) < 1e-6)
        #expect(abs(SVGColor.parseColor("rgb(255 0 0 / 50%)")!.a - 0.5) < 1e-6)
        let green = try #require(SVGColor.parseColor("hsl(120, 100%, 50%)"))
        #expect(abs(green.r) < 1e-6 && abs(green.g - 1) < 1e-6 && abs(green.b) < 1e-6)
        let current = try #require(SVGColor.parseColor("currentColor", currentColor: RGBAColor(hex: 0x123456)))
        #expect(current == RGBAColor(hex: 0x123456))

        let svg = """
        <svg width="100" height="100">
          <style>
            /* CSS comment */
            rect { fill: #0000ff; stroke-width: 2; }
            .accent { fill: #00ff00; stroke: currentColor; }
            #hero { fill: #ff0000; }
          </style>
          <g color="#ff8800" stroke-linecap="round" stroke-linejoin="bevel" stroke-miterlimit="6"
             stroke-dasharray="4 2 1" stroke-dashoffset="3">
            <rect id="hero" class="accent" x="0" y="0" width="10" height="10" fill="black"
                  fill-opacity="0.7" stroke-opacity="0.5" opacity="0.8"
                  style="mix-blend-mode: multiply; fill-rule: evenodd;"/>
            <rect class="accent" x="20" y="0" width="10" height="10" style="fill: #123456;"/>
            <rect x="40" y="0" width="10" height="10" display="none"/>
            <g visibility="hidden">
              <rect x="60" y="0" width="10" height="10"/>
              <rect x="80" y="0" width="10" height="10" visibility="visible"/>
            </g>
          </g>
        </svg>
        """
        let doc = try parseSVG(svg).document
        let group = try #require(doc.layers[0].children.first)
        let children = group.children
        #expect(children.count == 4)

        // #hero beats .accent beats rect beats presentation attribute fill="black"
        let hero = children[0]
        #expect(hero.appearance.fill?.paint.solidColor == RGBAColor(hex: 0xFF0000))
        #expect(abs((hero.appearance.fill?.opacity ?? 0) - 0.7) < 1e-6)
        #expect(hero.appearance.stroke?.paint.solidColor == RGBAColor(hex: 0xFF8800)) // currentColor inherited!
        #expect(hero.appearance.stroke?.cap == .round)
        #expect(hero.appearance.stroke?.join == .bevel)
        #expect(hero.appearance.stroke?.miterLimit == 6)
        #expect(hero.appearance.stroke?.dashes == [4, 2, 1, 4, 2, 1]) // odd dasharray doubled per SVG spec
        #expect(hero.appearance.stroke?.dashPhase == 3)
        #expect(abs(hero.opacity - 0.8) < 1e-6)
        #expect(hero.blendMode == .multiply)
        #expect(hero.pathContent?.fillRule == .evenOdd)

        // Inline style beats class selector
        #expect(children[1].appearance.fill?.paint.solidColor == RGBAColor(hex: 0x123456))
        // display="none" -> invisible
        #expect(children[2].isVisible == false)
        // visibility="hidden" parent with visibility="visible" child keeps visible child visible!
        let visGroup = children[3]
        #expect(visGroup.isVisible == true)
        #expect(visGroup.children[0].isVisible == false)
        #expect(visGroup.children[1].isVisible == true)
    }

    // MARK: - Gradients, ClipPath, Defs/Use/Symbol

    @Test func gradientsInheritanceClipPathAndBoundedUse() throws {
        let svg = """
        <svg width="200" height="100">
          <defs>
            <linearGradient id="base">
              <stop offset="0%" stop-color="#ff0000"/>
              <stop offset="100%" stop-color="#0000ff" stop-opacity="0.5"/>
            </linearGradient>
            <linearGradient id="derived" href="#base" x1="0" y1="0" x2="1" y2="0"/>
            <radialGradient id="rad" gradientUnits="userSpaceOnUse" cx="50" cy="50" r="40"
                            gradientTransform="translate(10 0)">
              <stop offset="0" stop-color="white"/>
              <stop offset="1" stop-color="black"/>
            </radialGradient>
            <clipPath id="cp">
              <circle cx="50" cy="50" r="30" clip-rule="evenodd"/>
            </clipPath>
            <symbol id="badge" viewBox="0 0 10 10">
              <rect x="0" y="0" width="10" height="10"/>
            </symbol>
            <g id="cycleA"><use href="#cycleB"/></g>
            <g id="cycleB"><use href="#cycleA"/></g>
          </defs>
          <rect x="10" y="20" width="80" height="40" fill="url(#derived)" clip-path="url(#cp)"/>
          <circle cx="150" cy="50" r="30" fill="url(#rad)"/>
          <use href="#badge" x="10" y="10" width="20" height="20" fill="#00aa00"/>
          <use href="#cycleA"/>
        </svg>
        """
        let result = try parseSVG(svg)
        let nodes = result.document.layers[0].children
        #expect(nodes.count == 3) // cycleA produces nothing, warns cleanly

        // Clipped rect with inherited linearGradient
        let clipGroup = nodes[0]
        #expect(clipGroup.group?.isClipGroup == true)
        #expect(clipGroup.children.count == 2)
        #expect(clipGroup.children[1].pathContent?.fillRule == .evenOdd)
        let linGrad = try #require(clipGroup.children[0].appearance.fill?.paint.gradient)
        #expect(linGrad.kind == .linear)
        #expect(linGrad.stops.count == 2)
        #expect(abs(linGrad.stops[1].color.a - 0.5) < 1e-6)
        #expect(abs(linGrad.start.x - 10) < 1e-3 && abs(linGrad.end.x - 90) < 1e-3)

        // Radial gradient with gradientTransform
        let radGrad = try #require(nodes[1].appearance.fill?.paint.gradient)
        #expect(radGrad.kind == .radial)
        #expect(abs(radGrad.start.x - 60) < 1e-3 && abs(radGrad.start.y - 50) < 1e-3)
        #expect(abs(hypot(radGrad.end.x - radGrad.start.x, radGrad.end.y - radGrad.start.y) - 40) < 1e-3)

        // Symbol via <use> mapped to (10, 10, 20, 20) with inherited fill
        let used = nodes[2]
        let usedBounds = used.geometryBounds
        #expect(abs(usedBounds.minX - 10) < 1e-3 && abs(usedBounds.width - 20) < 1e-3)

        // Cycle detection produced a warning and did not hang
        #expect(result.warnings.contains { $0.lowercased().contains("cyclic") || $0.lowercased().contains("<use>") })
    }

    // MARK: - Transforms, Non-Uniform Stroke Warning, Text, Image, Layers, Filters

    @Test func transformsBakedAndNonUniformStrokeWarns() throws {
        let svg = """
        <svg width="200" height="200">
          <g transform="translate(20, 30)">
            <rect x="0" y="0" width="10" height="10" transform="scale(2, 4)" stroke="black" stroke-width="2" fill="none"/>
          </g>
        </svg>
        """
        let result = try parseSVG(svg)
        let rect = try #require(result.document.layers[0].children.first?.children.first)
        // Geometry is baked: origin (20, 30), size (20, 40)
        #expect(abs(rect.geometryBounds.minX - 20) < 1e-3)
        #expect(abs(rect.geometryBounds.minY - 30) < 1e-3)
        #expect(abs(rect.geometryBounds.width - 20) < 1e-3)
        #expect(abs(rect.geometryBounds.height - 40) < 1e-3)
        // Stroke width approximated by geometric mean scale sqrt(2 * 4) * 2
        let expectedWidth = 2.0 * sqrt(8.0)
        #expect(abs((rect.appearance.stroke?.width ?? 0) - expectedWidth) < 1e-3)
        #expect(result.warnings.contains { $0.lowercased().contains("non-uniform") })

        // Verify all transform functions: matrix, translate, scale, rotate(a cx cy), skewX, skewY
        let t1 = SVGTransform.parse("translate(10, 20) rotate(90, 5, 5)")
        let p = CGPoint(x: 10, y: 5).applying(t1)
        // Rotate (10,5) 90° CW around (5,5) -> (5,10), then translate (10,20) -> (15,30)
        #expect(abs(p.x - 15) < 1e-6 && abs(p.y - 30) < 1e-6)

        let skewX = SVGTransform.parse("skewX(45)")
        let px = CGPoint(x: 0, y: 10).applying(skewX)
        #expect(abs(px.x - 10) < 1e-6 && abs(px.y - 10) < 1e-6)

        let skewY = SVGTransform.parse("skewY(45)")
        let py = CGPoint(x: 10, y: 0).applying(skewY)
        #expect(abs(py.x - 10) < 1e-6 && abs(py.y - 10) < 1e-6)

        let mat = SVGTransform.parse("matrix(2 0 0 3 5 7)")
        let pm = CGPoint(x: 4, y: 5).applying(mat)
        #expect(abs(pm.x - 13) < 1e-6 && abs(pm.y - 22) < 1e-6)
    }

    @Test func textTspanImagesLayersAndSimpleFilters() throws {
        let png = IOTestHelpers.makeTestPNG(width: 4, height: 4)
        let b64 = png.base64EncodedString()
        let svg = """
        <svg width="300" height="200" xmlns:inkscape="http://www.inkscape.org/namespaces/inkscape">
          <defs>
            <filter id="blurF"><feGaussianBlur stdDeviation="3"/></filter>
            <filter id="dsF"><feDropShadow dx="4" dy="6" stdDeviation="2" flood-color="#000000" flood-opacity="0.5"/></filter>
          </defs>
          <g inkscape:groupmode="layer" inkscape:label="Background">
            <rect x="0" y="0" width="300" height="200" fill="#eeeeee" filter="url(#blurF)"/>
          </g>
          <g id="Layer_2" data-name="Foreground">
            <text x="50" y="80" font-family="Helvetica Neue, sans-serif" font-size="24" font-weight="bold" text-anchor="middle" fill="#111111">
              Hello <tspan fill="#ff0000">World</tspan>
            </text>
            <image x="10" y="10" width="20" height="20" href="data:image/png;base64,\(b64)" filter="url(#dsF)"/>
          </g>
        </svg>
        """
        let result = try parseSVG(svg)
        #expect(result.warnings.isEmpty)
        #expect(result.document.layers.count == 2)
        #expect(result.document.layers[0].name == "Background")
        #expect(result.document.layers[1].name == "Foreground")

        // Simple Gaussian blur filter
        let bgRect = result.document.layers[0].children[0]
        #expect(bgRect.appearance.effects == [.gaussianBlur(radius: 3)])

        // Text + tspan
        let textNode = result.document.layers[1].children[0]
        let text = try #require(textNode.text)
        #expect(text.string == "Hello World")
        #expect(text.paragraph.alignment == .center)
        #expect(text.runs.count == 2)
        #expect(text.runs[1].style.fill?.solidColor == RGBAColor(hex: 0xFF0000))
        #expect(abs(text.runs[0].style.size - 24) < 1e-6)

        // Embedded image + drop shadow filter
        let imgNode = result.document.layers[1].children[1]
        let img = try #require(imgNode.image)
        #expect(result.document.assets[img.asset]?.data == png)
        if case .dropShadow(let off, let blur, let col) = imgNode.appearance.effects.first {
            #expect(off == CGPoint(x: 4, y: 6) && abs(blur - 2) < 1e-6 && abs(col.a - 0.5) < 1e-6)
        } else {
            Issue.record("Expected dropShadow effect")
        }
    }

    // MARK: - Unsupported Feature Warnings, Vanishing Artwork Failure, Malformed Input

    @Test func unsupportedFeaturesProducePlainLanguageWarnings() throws {
        let svg = """
        <svg width="200" height="200">
          <defs>
            <filter id="turb"><feTurbulence type="fractalNoise" baseFrequency="0.05"/></filter>
            <mask id="m"><rect width="100" height="100" fill="white"/></mask>
            <pattern id="pat" width="10" height="10"><circle cx="5" cy="5" r="3"/></pattern>
          </defs>
          <rect x="0" y="0" width="100" height="100" fill="red" filter="url(#turb)" mask="url(#m)">
            <animate attributeName="x" from="0" to="50" dur="1s"/>
          </rect>
          <rect x="10" y="10" width="50" height="50" fill="url(#pat) #00ff00"/>
          <foreignObject x="0" y="0" width="50" height="50"><div>Hi</div></foreignObject>
        </svg>
        """
        let result = try parseSVG(svg)
        #expect(result.document.layers[0].children.count == 2)
        #expect(result.warnings.contains { $0.lowercased().contains("filter") })
        #expect(result.warnings.contains { $0.lowercased().contains("mask") })
        #expect(result.warnings.contains { $0.lowercased().contains("pattern") })
        #expect(result.warnings.contains { $0.lowercased().contains("foreignobject") })
        #expect(result.warnings.contains { $0.lowercased().contains("animation") })
    }

    @Test func vanishingArtworkFailsWithClearError() {
        let onlyForeignObject = #"<svg width="100" height="100"><foreignObject width="100" height="100"><p>HTML only</p></foreignObject></svg>"#
        #expect(throws: IOError.self) {
            _ = try parseSVG(onlyForeignObject)
        }

        let onlyExternalImage = #"<svg width="100" height="100"><image width="100" height="100" href="https://example.com/a.png"/></svg>"#
        #expect(throws: IOError.self) {
            _ = try parseSVG(onlyExternalImage)
        }
    }

    @Test func rejectsMalformedXMLNonSVGRootAndDisablesExternalEntities() throws {
        #expect(throws: IOError.self) { _ = try parseSVG("") }
        #expect(throws: IOError.self) { _ = try parseSVG("<svg><rect") }
        #expect(throws: IOError.self) { _ = try parseSVG("<html><body>Not SVG</body></html>") }

        // XXE attempt: external entity must NOT be resolved.
        let xxe = """
        <?xml version="1.0"?>
        <!DOCTYPE svg [
          <!ENTITY secret SYSTEM "file:///etc/hosts">
        ]>
        <svg width="100" height="100">
          <text x="10" y="20">&secret;</text>
        </svg>
        """
        if let res = try? parseSVG(xxe) {
            let allText = res.document.layers.flatMap(\.children).compactMap(\.text?.string).joined()
            #expect(!allText.contains("localhost"))
        }
    }

    // MARK: - Item 3: Text whitespace collapsing on third-party SVG import

    @Test func textWhitespaceCollapsingAcrossTspanBoundaries() throws {
        // Pretty-printed third-party SVG with indentation between tspans must NOT double spaces.
        let prettySVG = """
        <svg width="300" height="100">
          <text x="10" y="40" font-size="18">
            <tspan fill="#ff0000">SVG </tspan>
            <tspan fill="#0000ff">round trip</tspan>
          </text>
        </svg>
        """
        let doc = try parseSVG(prettySVG).document
        let text = try #require(doc.layers[0].children.first?.text)
        #expect(text.string == "SVG round trip")
        #expect(text.runs.count == 2)
        #expect(text.runs[0].text == "SVG ")
        #expect(text.runs[1].text == "round trip")

        // xml:space="preserve" keeps leading, trailing, and consecutive spaces verbatim.
        let preserveSVG = #"<svg width="300" height="100"><text x="10" y="40" xml:space="preserve">  two  spaces  </text></svg>"#
        let preserveDoc = try parseSVG(preserveSVG).document
        let preserveText = try #require(preserveDoc.layers[0].children.first?.text)
        #expect(preserveText.string == "  two  spaces  ")
    }

    // MARK: - Item 4: CSS device-cmyk() import with ColorEngine previews

    @Test func importsCSSDeviceCMYKWithColorEnginePreviews() throws {
        let svg = """
        <svg width="200" height="100" data-vecta-color-mode="cmyk">
          <rect x="0" y="0" width="40" height="40" fill="device-cmyk(0.6 0.4 0.4 1)"/>
          <rect x="50" y="0" width="40" height="40" fill="device-cmyk(0% 100% 100% 0% / 50%)"/>
          <rect x="100" y="0" width="40" height="40" fill="device-cmyk(1 0 0 0, #00aeef)" stroke="device-cmyk(0, 0, 0, 1)" stroke-width="2"/>
          <rect x="150" y="0" width="40" height="40" fill="#ff0000 device-cmyk(0 0.9 0.8 0.1)"/>
        </svg>
        """
        let result = try parseSVG(svg)
        let doc = result.document
        #expect(doc.colorSettings.mode == .cmyk)
        let engine = try ColorEngine(settings: doc.colorSettings)
        let nodes = doc.layers[0].children
        #expect(nodes.count == 4)

        let c0 = try #require(nodes[0].appearance.fill?.paint.solidColor)
        #expect(c0.inks == .cmyk(c: 0.6, m: 0.4, y: 0.4, k: 1))
        let expected0 = try engine.cmyk(cyan: 0.6, magenta: 0.4, yellow: 0.4, black: 1)
        #expect(abs(c0.r - expected0.r) < 1e-6 && abs(c0.g - expected0.g) < 1e-6 && abs(c0.b - expected0.b) < 1e-6)

        let c1 = try #require(nodes[1].appearance.fill?.paint.solidColor)
        #expect(c1.inks == .cmyk(c: 0, m: 1, y: 1, k: 0))
        #expect(abs(c1.a - 0.5) < 1e-6)
        let expected1 = try engine.cmyk(cyan: 0, magenta: 1, yellow: 1, black: 0, alpha: 0.5)
        #expect(abs(c1.r - expected1.r) < 1e-6 && abs(c1.g - expected1.g) < 1e-6 && abs(c1.b - expected1.b) < 1e-6)

        let c2Fill = try #require(nodes[2].appearance.fill?.paint.solidColor)
        let c2Stroke = try #require(nodes[2].appearance.stroke?.paint.solidColor)
        #expect(c2Fill.inks == .cmyk(c: 1, m: 0, y: 0, k: 0))
        #expect(c2Stroke.inks == .cmyk(c: 0, m: 0, y: 0, k: 1))

        let c3 = try #require(nodes[3].appearance.fill?.paint.solidColor)
        #expect(c3.inks == .cmyk(c: 0, m: 0.9, y: 0.8, k: 0.1))
    }

    // MARK: - Item 5: Off-centre radial gradients, markers, textPath

    @Test func offCentreRadialGradientApproximatesAtFocalPointAndWarns() throws {
        let svg = """
        <svg width="100" height="100">
          <defs>
            <radialGradient id="sphere" gradientUnits="userSpaceOnUse" cx="50" cy="50" r="50" fx="30" fy="30">
              <stop offset="0%" stop-color="#ffffff"/>
              <stop offset="100%" stop-color="#000000"/>
            </radialGradient>
          </defs>
          <circle cx="50" cy="50" r="50" fill="url(#sphere)"/>
        </svg>
        """
        let result = try parseSVG(svg)
        let grad = try #require(result.document.layers[0].children.first?.appearance.fill?.paint.gradient)
        #expect(grad.kind == .radial)
        // Center is placed at the off-centre focal point (30, 30), NOT at (50, 50).
        #expect(abs(grad.start.x - 30) < 1e-3 && abs(grad.start.y - 30) < 1e-3)
        // Major radius is r = 50, minor radius fits perpendicular chord sqrt(50^2 - 28.28^2) ≈ 41.23 -> aspectRatio ≈ 0.825.
        let majorR = hypot(grad.end.x - grad.start.x, grad.end.y - grad.start.y)
        #expect(abs(majorR - 50) < 1e-2)
        #expect(grad.aspectRatio > 0.75 && grad.aspectRatio < 0.9)
        // Emits a warning about focal-point approximation.
        #expect(result.warnings.contains { $0.lowercased().contains("focal") || $0.lowercased().contains("fx/fy") })
    }

    @Test func markersMapStandardArrowsAndConvertCustomMarkersToPaths() throws {
        let svg = """
        <svg width="300" height="200">
          <defs>
            <marker id="tri" viewBox="0 0 10 10" refX="10" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">
              <path d="M 0 0 L 10 5 L 0 10 Z" fill="context-stroke"/>
            </marker>
            <marker id="dot" viewBox="0 0 10 10" refX="5" refY="5" markerWidth="4" markerHeight="4" orient="auto">
              <circle cx="5" cy="5" r="4" fill="context-stroke"/>
            </marker>
            <marker id="stealth" viewBox="0 0 10 10" refX="10" refY="5" markerWidth="6" markerHeight="6" orient="auto">
              <path d="M 0 0 L 10 5 L 0 10 L 3 5 Z" fill="#000000"/>
            </marker>
            <marker id="openV" viewBox="0 0 10 10" refX="10" refY="5" markerWidth="6" markerHeight="6" orient="auto">
              <polyline points="0,0 10,5 0,10" fill="none" stroke="context-stroke" stroke-width="1.5"/>
            </marker>
            <marker id="sq" viewBox="0 0 10 10" refX="5" refY="5" markerWidth="4" markerHeight="4" orient="auto">
              <rect x="1" y="1" width="8" height="8" fill="context-stroke"/>
            </marker>
            <marker id="bar" viewBox="0 0 10 10" refX="5" refY="5" markerWidth="4" markerHeight="6" orient="auto">
              <line x1="5" y1="0" x2="5" y2="10" stroke="context-stroke" stroke-width="2"/>
            </marker>
            <marker id="customDiamond" viewBox="0 0 20 20" refX="10" refY="10" markerWidth="10" markerHeight="10"
                    markerUnits="userSpaceOnUse" orient="auto">
              <polygon points="10,0 20,10 10,20 0,10" fill="#ff0000"/>
            </marker>
          </defs>
          <line x1="10" y1="20" x2="100" y2="20" stroke="#000000" stroke-width="2" marker-start="url(#dot)" marker-end="url(#tri)"/>
          <line x1="10" y1="50" x2="100" y2="50" stroke="#000000" stroke-width="2" marker-end="url(#stealth)"/>
          <line x1="10" y1="80" x2="100" y2="80" stroke="#000000" stroke-width="2" marker-end="url(#openV)"/>
          <line x1="10" y1="110" x2="100" y2="110" stroke="#000000" stroke-width="2" marker-start="url(#sq)" marker-end="url(#bar)"/>
          <polyline points="20,150 120,150 120,190" fill="none" stroke="#000000" stroke-width="2"
                    marker-start="url(#customDiamond)" marker-mid="url(#customDiamond)" marker-end="url(#customDiamond)"/>
        </svg>
        """
        let result = try parseSVG(svg)
        let nodes = result.document.layers[0].children
        #expect(nodes.count == 5)

        // Standard markers mapped directly to Stroke Arrowhead cases (no extra nodes).
        #expect(nodes[0].appearance.stroke?.startArrow == .circle)
        #expect(nodes[0].appearance.stroke?.endArrow == .triangle)
        #expect(nodes[1].appearance.stroke?.endArrow == .stealth)
        #expect(nodes[2].appearance.stroke?.endArrow == .openTriangle)
        #expect(nodes[3].appearance.stroke?.startArrow == .square)
        #expect(nodes[3].appearance.stroke?.endArrow == .bar)

        // Custom red diamond marker on start, mid, end converted to ordinary path nodes at exact positions & scale.
        let customGroup = nodes[4]
        #expect(customGroup.isGroup)
        // 1 main polyline + 3 diamond markers (start, mid, end) = 4 children.
        #expect(customGroup.children.count == 4)
        let startMarker = customGroup.children[1]
        let midMarker = customGroup.children[2]
        let endMarker = customGroup.children[3]

        #expect(startMarker.appearance.fill?.paint.solidColor == RGBAColor(hex: 0xFF0000))
        // Start marker centered at (20, 150) with size 10x10 (viewBox 20x20 -> markerWidth 10 = scale 0.5).
        let sb = startMarker.geometryBounds
        #expect(abs(sb.midX - 20) < 0.1 && abs(sb.midY - 150) < 0.1)
        #expect(abs(sb.width - 10) < 0.1 && abs(sb.height - 10) < 0.1)

        // Mid marker centered at corner (120, 150), rotated 45° (bisector of 0° and 90°), so diamond becomes axis-aligned square of side 10/sqrt(2) ≈ 7.07!
        let mb = midMarker.geometryBounds
        #expect(abs(mb.midX - 120) < 0.1 && abs(mb.midY - 150) < 0.1)
        let expectedRotatedSpan = 10.0 / sqrt(2.0)
        #expect(abs(mb.width - expectedRotatedSpan) < 0.2 && abs(mb.height - expectedRotatedSpan) < 0.2)

        // End marker centered at (120, 190), rotated 90°, size 10x10.
        let eb = endMarker.geometryBounds
        #expect(abs(eb.midX - 120) < 0.1 && abs(eb.midY - 190) < 0.1)
        #expect(abs(eb.width - 10) < 0.1 && abs(eb.height - 10) < 0.1)
    }

    @Test func textPathImportsAsTextFrameOnPathModel() throws {
        let svg = """
        <svg width="300" height="200">
          <defs>
            <path id="arcCurve" d="M 10 100 L 210 100"/>
          </defs>
          <text font-family="Helvetica Neue" font-size="18" text-anchor="middle" fill="#112233">
            <textPath href="#arcCurve" startOffset="25%">Curve <tspan fill="#cc0000">Text</tspan></textPath>
          </text>
        </svg>
        """
        let result = try parseSVG(svg)
        #expect(result.warnings.isEmpty)
        let textNode = try #require(result.document.layers[0].children.first)
        let text = try #require(textNode.text)

        #expect(text.string == "Curve Text")
        #expect(text.runs.count == 2)
        #expect(text.runs[0].text == "Curve ")
        #expect(text.runs[1].text == "Text")
        #expect(text.runs[1].style.fill?.solidColor == RGBAColor(hex: 0xCC0000))
        #expect(text.paragraph.alignment == .center)
        #expect(textNode.appearance.fill?.paint.solidColor == RGBAColor(hex: 0x112233))

        guard case .onPath(let path, let offset) = text.frame else {
            Issue.record("Expected TextFrame.onPath, got \(text.frame)")
            return
        }
        // Path length is 200 (M 10 100 L 210 100), so startOffset="25%" = 50 pt.
        #expect(abs(path.length - 200) < 1e-3)
        #expect(abs(offset - 50) < 1e-3)
        #expect(path.subpaths.first?.anchors.first?.point == CGPoint(x: 10, y: 100))
        #expect(path.subpaths.first?.anchors.last?.point == CGPoint(x: 210, y: 100))

        // Export back to SVG and re-import to verify TextFrame.onPath round-trips cleanly.
        let exported = try DocumentIO.data(for: result.document, format: .svg)[0]
        let svgText = String(decoding: exported, as: UTF8.self)
        #expect(svgText.contains("<textPath "))
        let reimported = try DocumentIO.read(exported, format: .svg).document
        let reText = try #require(reimported.layers[0].children.first?.text)
        #expect(reText.string == "Curve Text")
        if case .onPath(let rePath, let reOffset) = reText.frame {
            #expect(abs(rePath.length - 200) < 1e-2)
            #expect(abs(reOffset - 50) < 1e-2)
        } else {
            Issue.record("Expected TextFrame.onPath after SVG round-trip")
        }
    }
}
