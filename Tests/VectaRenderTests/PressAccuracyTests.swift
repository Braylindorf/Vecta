import CoreGraphics
import CryptoKit
import Testing
import VectaCore
@testable import VectaRender

@MainActor
@Suite(.enabled(if: MetalTestSupport.context != nil))
struct PressAccuracyTests {
    private static let pressDigests = [
        "35f401731df11a4eba3502af632e51d68bc394bcb7d34632a331c1ba3f4a0bf6", // U.S. Web Coated (SWOP) v2
        "ec41aacd3d0a95e911097443c929848524c8fef645a0f6a18c26dc507576f265", // Coated FOGRA27 (ISO 12647-2:2004)
        "da2b9b593e27cba2563cbc8596071c5c8f2395d3dbb4434538bac2bc9d58ce77", // Coated FOGRA39 (ISO 12647-2:2004)
        "276d6f4fe127f0dc22d6527443e93ca8aec680ca36cbfe0c6d9367b13eff1cfe", // Coated GRACoL 2006 (ISO 12647-2:2004)
        "842bd0543ab1ddd8fe1dd154a3752b461a1589eb39b37a28dee764a319d7b333", // Japan Color 2001 Coated
        "108472bd69acdf4ccca0b84c5d8d6be916107e4c1d9ca57ed27dd6137e9aa7c1", // Japan Color 2001 Uncoated
        "3ad66070209c6721fab7f2506c27e21e24b091bdd491ee0e16ef75964ac26629", // Japan Color 2002 Newspaper
        "662a345063b2853a66ed12dc54215e513e8485cbf4cb7f673971c834979eb25f", // Japan Color 2003 Web Coated
        "5d3cfa03514978003cab345ba5fcabbf6bde5b60074e7e7548edb269bf339653", // Japan Web Coated (Ad)
        "85c54d80a1567ec3b0ae359607a403177753878dba5360442dabe40bb07995fe", // U.S. Sheetfed Coated v2
        "02c58a28b1b72f9ed75fe32fa3336293bfa05156a63943a6ab97321d75a726fb", // U.S. Sheetfed Uncoated v2
        "b1290f5b924dc1d585bdf7edb87a64add4e04fcc32dd092a8804c999d29fa660", // U.S. Web Uncoated v2
        "9af0eb039208b0ae700d3fccd64a657b174db5c617c09ee79ced7cfcb7d4c392", // Uncoated FOGRA29 (ISO 12647-2:2004)
        "acbe6a12aa3850cbfce4afae31c70c8f2edc97000c834d60c91f96b2c502da20", // US Newsprint (SNAP 2007)
        "817f6969bcd38a82f36dc8fe6ee797bec28bcd57c0d23c363bf56f4957cdac93", // Web Coated FOGRA28 (ISO 12647-2:2004)
        "917697ab06d975e8acd45778f54e203582c3f39ede4c6cf5506ca2c53ed0a63c", // Web Coated SWOP 2006 Grade 3 Paper
        "6c2c4a22e0ed102dce8e75105dd9d7d26193f9940ca86efacc57457f31cc0071", // Web Coated SWOP 2006 Grade 5 Paper
        "00b975a74fcb50a1d80d6187d2af692e9355ac45eb8a8948c0b6e17ff8db9407", // Euroscale Coated v2
        "990ff8ae33980a5d51846e17afef684946f659e2f834eb1b8eefa63ecb6ce316", // Euroscale Uncoated v2
        "73202ea802e57a63a0be05ed993fde8e4d51cc436120e6c47815ce785ff42916", // Japan Color 2011 Coated
    ]

    @Test func workingSpaceByPressCondition() throws {
        let wanted = Set(Self.pressDigests)
        var installed = [String: ColorProfile]()
        for item in InstalledProfile.all(.cmyk) {
            guard let data = try? Data(contentsOf: item.url, options: .mappedIfSafe) else { continue }
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            if wanted.contains(digest) { installed[digest] = try ColorProfile.validated(iccData: data, as: .cmyk) }
        }
        print("reference press skips", wanted.subtracting(installed.keys).sorted())
        let asset = try #require(ImageAsset(data: MetalTestSupport.quadrantPNG(size: 64)))
        let colors = [RGBAColor(r: 0.113, g: 0.927, b: 0.217), RGBAColor(r: 0.923, g: 0.057, b: 0.841)]
        let gradient = Gradient(stops: [.init(offset: 0, color: colors[0]), .init(offset: 1, color: colors[1])],
                                start: .init(x: 128, y: 0), end: .init(x: 192, y: 0))
        func difference(_ got: [Int], _ color: RGBAColor) -> Int {
            zip(got, MetalColorTests.bytes(color)).map { abs($0 - $1) }.max() ?? 0
        }
        for space: ColorProfile in [.sRGB, .displayP3, .adobeRGB] {
            for press in [.genericCMYK] + installed.sorted(by: { $0.key < $1.key }).map(\.value) {
                let settings = ColorSettings(rgbProfile: space, cmykProfile: press)
                let engine = try ColorEngine(settings: settings)
                var doc = MetalColorTests.swatches(colors.map(Paint.solid) + [.gradient(gradient)], settings: settings)
                doc.assets[asset.id] = asset
                var image = Node(content: .image(ImageContent(asset: asset.id, size: CGSize(width: 64, height: 64))))
                image.apply(.init(translationX: 192, y: 0))
                doc.layers[0].children.append(image)
                let plain = try MetalColorTests.render(doc, width: 256)
                let proof = try MetalColorTests.render(doc, proof: true, width: 256)
                var solid = 0, texel = 0, ramp = 0, interpolation = 0.0
                for (i, ref) in try engine.proofs(colors).enumerated() {
                    solid = max(solid, difference(try MetalColorTests.raw(proof, i*64+32, 32), ref))
                }
                for (x, y) in [(208, 16), (240, 16), (208, 48)] {
                    let rgb = try MetalColorTests.raw(plain, x, y).map { Double($0)/255 }
                    let ref = try engine.proof(RGBAColor(r: rgb[0], g: rgb[1], b: rgb[2]))
                    texel = max(texel, difference(try MetalColorTests.raw(proof, x, y), ref))
                }
                for x in 1..<63 {
                    let ref = try engine.proof(gradient.color(at: (Double(x)+0.5)/64))
                    ramp = max(ramp, difference(try MetalColorTests.raw(proof, x+128, 32), ref))
                }
                let n = GradientRamps.width
                let exact = try engine.proofs((0...(4*(n-1))).map { gradient.color(at: Double($0)/Double(4*(n-1))) })
                for i in 0..<(exact.count-1) {
                    let lo = exact[i/4*4], hi = exact[i/4*4+4], t = Double(i%4)/4
                    for (a,b,c) in [(lo.r,hi.r,exact[i].r),(lo.g,hi.g,exact[i].g),(lo.b,hi.b,exact[i].b)] {
                        interpolation = max(interpolation, abs(Double(Float16(a))*(1-t)+Double(Float16(b))*t-c)*255)
                    }
                }
                print("press accuracy", space.name, press.name, solid, texel, ramp, interpolation)
                #expect(solid <= 1 && texel <= 1 && ramp <= 2)
                #expect(interpolation < 2)
            }
        }
    }
}
