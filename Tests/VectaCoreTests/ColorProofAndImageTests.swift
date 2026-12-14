import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import VectaCore

@Suite struct ColorProofAndImageTests {
    @Test func softProofTableIsPackedForAMetal3DTexture() throws {
        let engine = try ColorFixtures.engine()
        let table = try engine.softProofTable()
        #expect(table.gridSize == 33)
        #expect(table.rgba16.count == 33 * 33 * 33 * 4)
        #expect(table.bytesPerRow == 33 * 8 && table.bytesPerImage == 33 * 33 * 8)
        #expect(table.rgba32Float.count == table.rgba16.count)
        #expect(stride(from: 3, to: table.rgba16.count, by: 4).allSatisfy { table.rgba16[$0] == 65535 })
        // Red varies fastest: entry 1 is (1/32, 0, 0) proofed.
        let entry1 = try engine.proof(RGBAColor(r: 1.0 / 32, g: 0, b: 0))
        #expect(abs(Double(table.rgba16[4]) / 65535 - entry1.r) < 1e-4)
        // Grid points look up exactly to the engine's proof; points between them interpolate closely.
        for (r, g, b) in [(0.0, 0.0, 0.0), (1.0, 1.0, 1.0), (0.5, 0.25, 0.75), (0.125, 0.875, 0.375)] {
            let proof = try engine.proof(RGBAColor(r: r, g: g, b: b))
            let looked = table.lookup(r: r, g: g, b: b)
            #expect(abs(looked.r - proof.r) < 1e-4 && abs(looked.g - proof.g) < 1e-4 && abs(looked.b - proof.b) < 1e-4)
        }
        let between = RGBAColor(r: 0.41, g: 0.53, b: 0.29)
        let proof = try engine.proof(between)
        let looked = table.lookup(r: between.r, g: between.g, b: between.b)
        let delta = try engine.lab(proof).distance(to: engine.lab(RGBAColor(r: looked.r, g: looked.g, b: looked.b)))
        #expect(delta < 1.0)
        // White proofs to paper; an in-gamut colour barely moves; sRGB blue moves a long way.
        #expect(min(table.lookup(r: 1, g: 1, b: 1).r, table.lookup(r: 1, g: 1, b: 1).b) > 0.99)
        let blue = table.lookup(r: 0, g: 0, b: 1)
        #expect(blue.r > 0.1)
        #expect(try engine.softProofTable() == table)
        #expect(try engine.softProofTable(gridSize: 17).rgba16.count == 17 * 17 * 17 * 4)
        #expect(engine.canvasColorSpace.name == CGColorSpace.sRGB)
        let p3 = try ColorEngine(settings: ColorSettings(rgbProfile: .displayP3))
        #expect(p3.canvasColorSpace.name == CGColorSpace.displayP3)
    }

    @Test func proofsKeepInkColoursAndAlpha() throws {
        let engine = try ColorFixtures.engine()
        let ink = try engine.cmyk(cyan: 0.3, magenta: 0, yellow: 0, black: 0)
        #expect(try engine.proof(ink) == ink)
        let rgb = RGBAColor(hex: 0x00FF00, a: 0.25)
        let proofed = try engine.proof(rgb)
        #expect(proofed.inks == nil && proofed.a == 0.25 && proofed.g < 0.95)
    }

    func encode(_ image: CGImage, as type: UTType) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func placedImagesReportTheirColourModelAndProfile() throws {
        let cmykSpace = try ColorProfile.genericCMYK.resolved().colorSpace
        let cmykContext = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                                 space: cmykSpace, bitmapInfo: CGImageAlphaInfo.none.rawValue))
        cmykContext.setFillColor(CGColor(colorSpace: cmykSpace, components: [0, 0, 0, 1, 1])!)
        cmykContext.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let cmykTIFF = try encode(try #require(cmykContext.makeImage()), as: .tiff)
        let cmykInfo = try #require(ImageAsset(data: cmykTIFF)).colorInfo
        #expect(cmykInfo.model == .cmyk && cmykInfo.isCMYK)
        #expect(cmykInfo.profileName == "Generic CMYK Profile")
        #expect(cmykInfo.embeddedProfile?.colorModel == .cmyk)
        #expect(try cmykInfo.embeddedProfile?.resolved().colorModel == .cmyk)
        #expect(cmykInfo.bitsPerComponent == 8)

        let rgbSpace = try ColorProfile.displayP3.resolved().colorSpace
        let rgbContext = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                                space: rgbSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        rgbContext.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 0.5))
        rgbContext.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let png = try encode(try #require(rgbContext.makeImage()), as: .png)
        let rgbInfo = try #require(ImageAsset(data: png)).colorInfo
        #expect(rgbInfo.model == .rgb && !rgbInfo.isCMYK)
        #expect(rgbInfo.profileName == "Display P3")
        #expect(rgbInfo.hasAlpha)

        let grayContext = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 4,
                                                 space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
                                                 bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let grayImage = try #require(grayContext.makeImage())
        let grayInfo = try #require(ImageAsset(data: try encode(grayImage, as: .jpeg))).colorInfo
        #expect(grayInfo.model == .gray)
    }
}
