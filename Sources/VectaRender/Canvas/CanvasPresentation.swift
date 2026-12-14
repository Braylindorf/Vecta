import CoreGraphics
import Metal
import PrismColorApple
import PrismColorCore
import PrismColorMetal
import VectaCore

/// How the canvas maps its finished, associated working-RGB composite to a drawable.
public final class CanvasPresentation: @unchecked Sendable {
    public enum Route: Equatable, Sendable {
        case tagged, ownedMetal, ownedCPU(reason: String), colorSyncFallback(reason: String)
    }

    public let route: Route
    public let colorSpace: CGColorSpace
    public let pixelFormat: MTLPixelFormat
    public let conversion: ColorConversion?
    /// Theme colours behind translucent artwork have to participate in encoded working-space blending.
    let backgroundConversion: ColorConversion?
    let reference: ICCConversion?
    private let resources: MetalResources?

    init(profile: ResolvedProfile, device: any MTLDevice, forceCPU: Bool = false) throws {
        if profile.taggedPresentation.equivalent {
            route = .tagged
            colorSpace = profile.colorSpace
            pixelFormat = .bgra8Unorm
            conversion = nil
            backgroundConversion = nil
            resources = nil
            reference = nil
            return
        }
        guard let linear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) else {
            throw RenderError.commandFailure("extended linear Display P3 unavailable")
        }
        colorSpace = linear
        pixelFormat = .rgba16Float
        let transform = try profile.displayConversion()
        conversion = transform
        backgroundConversion = try ColorConversion.make(from: AppleProfile.named(CGColorSpace.sRGB), to: transform.source,
                                                       options: transform.options)
        switch transform.route {
        case .owned(let policy):
            reference = try ICCConversion(from: transform.source.profile, to: transform.destination.profile,
                                          intent: .relativeColorimetric, policy: policy, compensateBlack: true)
            do {
                if forceCPU { throw RenderError.commandFailure("CPU reference requested") }
                switch transform.inspectPlan(linearDisplayP3: true) {
                case .unsupported(let reason): throw RenderError.commandFailure(reason)
                case .recognized(let plan): resources = try MetalResources(MetalProgram(plan), device: device)
                }
                route = .ownedMetal
            } catch {
                resources = nil
                route = .ownedCPU(reason: String(describing: error))
            }
        case .colorSyncFallback(let reason):
            resources = nil
            reference = nil
            route = .colorSyncFallback(reason: reason)
        case .colorSync:
            throw RenderError.commandFailure("unexpected system route for owned display policy")
        }
    }

    /// A gradient handle carries working RGB. Its marker belongs to chrome and bypasses the press proof.
    func workingTint(_ color: RGBAColor) throws -> RGBAColor {
        guard let conversion else { return color }
        let linear: SIMD3<Double>
        if let reference {
            linear = try reference.linearRGB([color.r, color.g, color.b, 0])
        } else {
            let rgb = try conversion.convert([Float(color.r), Float(color.g), Float(color.b)])
            linear = SIMD3(rgb.map { TransferFunction.sRGB.decode(Double($0)) })
        }
        return RGBAColor(r: linear.x, g: linear.y, b: linear.z, a: color.a)
    }

    func encode(_ input: any MTLTexture, to output: any MTLTexture, commands: any MTLCommandBuffer) throws {
        guard let resources, let coverage = input.makeTextureView(pixelFormat: input.pixelFormat, textureType: .type2D,
                levels: 0..<1, slices: 0..<1, swizzle: .init(red: .alpha, green: .alpha, blue: .alpha, alpha: .alpha)),
              let encoder = commands.makeComputeCommandEncoder() else { throw RenderError.commandFailure("managed display resources") }
        encoder.label = "Vecta linear Display P3 presentation"
        encoder.setComputePipelineState(resources.display)
        encoder.setTexture(input, index: 0)
        encoder.setTexture(coverage, index: 1)
        resources.bindTables(to: encoder)
        encoder.setTexture(output, index: 3)
        encoder.dispatchThreads(MTLSize(width: input.width, height: input.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: 8, depth: 1))
        encoder.endEncoding()
    }

    /// Bounded rows of completed, associated half-float artwork. Output stays unclipped until half rounding.
    func convertRows(_ input: any MTLTexture, to output: any MTLTexture) throws {
        guard let conversion else { throw RenderError.commandFailure("missing presentation transform") }
        let width = input.width
        var row = [SIMD4<Float16>](repeating: .zero, count: width)
        var straight = [Float](repeating: 0, count: width * 3)
        for y in 0..<input.height {
            let region = MTLRegionMake2D(0, y, width, 1)
            input.getBytes(&row, bytesPerRow: width * 8, from: region, mipmapLevel: 0)
            if let reference {
                for x in row.indices {
                    let p = SIMD4<Double>(row[x])
                    let rgb = p.w > 0 ? try reference.linearRGB(p / p.w) * p.w : .zero
                    row[x] = SIMD4<Float16>(SIMD4(rgb, p.w))
                }
            } else {
                for x in row.indices {
                    let p = SIMD4<Float>(row[x])
                    for c in 0..<3 { straight[x*3+c] = p.w > 0 ? p[c] / p.w : 0 }
                }
                let encoded = try conversion.convert(straight)
                for x in row.indices {
                    for c in 0..<3 {
                        let v = encoded[3*x+c], u = abs(v)
                        let linear = copysign(u <= 0.04045 ? u/12.92 : pow((u+0.055)/1.055, 2.4), v)
                        row[x][c] = Float16(linear * Float(row[x].w))
                    }
                }
            }
            output.replace(region: region, mipmapLevel: 0, withBytes: &row, bytesPerRow: width * 8)
        }
    }
}
