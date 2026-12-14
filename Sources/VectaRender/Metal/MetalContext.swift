// The process-wide Metal state: device, queue, the shader library (precompiled in the app bundle when it
// matches the source, compiled at run time otherwise), pipeline and stencil states.
import CryptoKit
import Foundation
import Metal
import VectaCore

/// The render pipelines the renderer uses, by shader pairing and output configuration.
enum PipelineKind: CaseIterable, Sendable {
    /// Winding counts into the stencil; no colour.
    case stencilFan
    /// Stencil-only cover quads (clip push and pop).
    case stencilCover
    /// Paint cover quads with premultiplied source-over.
    case cover
    /// Paint cover quads with a blend mode read from the target (programmable blending).
    case coverBlend
    case proofCover, proofCoverBlend
    case image
    case composite
    case compositeBlend
    case hairline
    case handle
    case label
    /// Copies a texture 1:1 into the target.
    case copy
    /// Blends a texture into the target with weight `blendColor` (progressive anti-aliasing).
    case accumulate

    var functions: (vertex: String, fragment: String) {
        switch self {
        case .stencilFan: ("fan_vertex", "stencil_fragment")
        case .stencilCover: ("cover_vertex", "stencil_fragment")
        case .cover: ("cover_vertex", "cover_fragment")
        case .coverBlend: ("cover_vertex", "cover_blend_fragment")
        case .proofCover: ("cover_vertex", "proof_cover_fragment")
        case .proofCoverBlend: ("cover_vertex", "proof_blend_fragment")
        case .image: ("image_vertex", "image_fragment")
        case .composite: ("rect_vertex", "composite_fragment")
        case .compositeBlend: ("rect_vertex", "composite_blend_fragment")
        case .hairline: ("hairline_vertex", "solid_fragment")
        case .handle: ("handle_vertex", "handle_fragment")
        case .label: ("rect_vertex", "texture_fragment")
        case .copy, .accumulate: ("fullscreen_vertex", "copy_fragment")
        }
    }

    enum Blending { case none, premultiplied, weighted }

    var blending: Blending {
        switch self {
        case .stencilFan, .stencilCover, .coverBlend, .proofCoverBlend, .compositeBlend, .copy: .none
        case .accumulate: .weighted
        default: .premultiplied
        }
    }

    var writesColor: Bool { self != .stencilFan && self != .stencilCover }
}

/// The output a pipeline renders into.
struct TargetFormat: Hashable, Sendable {
    var color: MTLPixelFormat
    var sampleCount: Int
    var stencil: Bool

    /// The multisampled passes that draw artwork and chrome.
    static let scene = TargetFormat(color: .bgra8Unorm, sampleCount: MetalContext.sampleCount, stencil: true)
}

/// Stencil states. The 8-bit stencil holds the clip depth in its top three bits and a winding counter
/// (modulo 32) in the low five.
struct StencilStates {
    let fillNonZero: any MTLDepthStencilState
    let fillEvenOdd: any MTLDepthStencilState
    let cover: any MTLDepthStencilState
    let clipPush: any MTLDepthStencilState
    let clipPop: any MTLDepthStencilState
    let clipTest: any MTLDepthStencilState
    let none: any MTLDepthStencilState

    static let clipShift: UInt32 = 5
    static let windingMask: UInt32 = 0x1F
    static let clipMask: UInt32 = 0xE0
    /// Deepest nested clip the stencil can hold.
    static let maxClipDepth = 7

    init(device: any MTLDevice) throws {
        func state(_ label: String, _ front: MTLStencilDescriptor?, _ back: MTLStencilDescriptor? = nil) throws -> any MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.label = label
            d.depthCompareFunction = .always
            d.isDepthWriteEnabled = false
            if let front { d.frontFaceStencil = front; d.backFaceStencil = back ?? front }
            guard let s = device.makeDepthStencilState(descriptor: d) else { throw RenderError.allocation("a stencil state") }
            return s
        }
        func stencil(_ compare: MTLCompareFunction, _ pass: MTLStencilOperation, read: UInt32, write: UInt32) -> MTLStencilDescriptor {
            let s = MTLStencilDescriptor()
            s.stencilCompareFunction = compare
            s.stencilFailureOperation = .keep
            s.depthFailureOperation = .keep
            s.depthStencilPassOperation = pass
            s.readMask = read
            s.writeMask = write
            return s
        }
        // Fills only count where the clip depth equals the reference, so pixels outside the clip stay clean.
        fillNonZero = try state("fill non-zero", stencil(.equal, .incrementWrap, read: Self.clipMask, write: Self.windingMask),
                                stencil(.equal, .decrementWrap, read: Self.clipMask, write: Self.windingMask))
        fillEvenOdd = try state("fill even-odd", stencil(.equal, .invert, read: Self.clipMask, write: 0x01))
        // Passes where the winding is non-zero (0 < winding) and clears it.
        cover = try state("cover", stencil(.less, .zero, read: Self.windingMask, write: Self.windingMask))
        // Same test; writes the next clip depth (the reference) and clears the winding.
        clipPush = try state("clip push", stencil(.less, .replace, read: Self.windingMask, write: 0xFF))
        // Where the clip depth equals the reference (depth + 1), steps it back down by one.
        clipPop = try state("clip pop", stencil(.equal, .decrementClamp, read: Self.clipMask, write: Self.clipMask))
        clipTest = try state("clip test", stencil(.equal, .keep, read: Self.clipMask, write: 0))
        none = try state("none", nil)
    }

    static func reference(depth: Int) -> UInt32 { UInt32(depth) << clipShift }
}

/// Shared Metal state. Thread-safe: pipelines are created lazily under a lock.
final class MetalContext: @unchecked Sendable {
    static let sampleCount = 4

    /// The process-wide context, or the reason Metal rendering is unavailable.
    static let shared: Result<MetalContext, RenderError> = {
        do { return .success(try MetalContext()) } catch let error as RenderError { return .failure(error) } catch {
            return .failure(.shaderCompile("\(error)"))
        }
    }()

    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let library: any MTLLibrary
    let stencil: StencilStates
    let geometryHeap: GeometryHeap
    let ramps: GradientRamps
    let usesBundledLibrary: Bool

    /// The bundled library's file names in the app's Resources: the metallib, and a manifest of two SHA-256
    /// hex digests (of `ShaderSource.complete` as UTF-8, then of the metallib) separated by whitespace.
    static let bundledLibraryName = "VectaShaders.metallib"
    static let bundledManifestName = "VectaShaders.sha256"
    /// Runtime compile settings; an offline compile must match them (`-std=metal3.1 -fmetal-math-mode=safe`).
    static let languageVersion = MTLLanguageVersion.version3_1

    private let lock = NSLock()
    private var renderPipelines: [PipelineKey: any MTLRenderPipelineState] = [:]
    private var computePipelines: [String: any MTLComputePipelineState] = [:]

    struct PipelineKey: Hashable { var kind: PipelineKind; var format: TargetFormat }

    init() throws {
        // Programmable blending and memoryless MSAA need an Apple GPU.
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7),
              let queue = device.makeCommandQueue() else { throw RenderError.noDevice }
        self.device = device
        self.queue = queue
        queue.label = "Vecta render"
        if let bundled = Self.bundledLibrary(device: device, resources: Bundle.main.resourceURL) {
            library = bundled
            usesBundledLibrary = true
        } else {
            let options = MTLCompileOptions()
            options.mathMode = .safe
            options.languageVersion = Self.languageVersion
            do {
                library = try device.makeLibrary(source: ShaderSource.complete, options: options)
            } catch {
                throw RenderError.shaderCompile("\(error)")
            }
            usesBundledLibrary = false
        }
        stencil = try StencilStates(device: device)
        geometryHeap = GeometryHeap(device: device)
        ramps = try GradientRamps(device: device)
    }

    /// The precompiled library in `resources`, when its manifest matches both the current shader source and
    /// the metallib's bytes; nil (compile at run time) otherwise.
    static func bundledLibrary(device: any MTLDevice, resources: URL?) -> (any MTLLibrary)? {
        guard let resources,
              let manifest = try? String(contentsOf: resources.appendingPathComponent(bundledManifestName), encoding: .utf8)
        else { return nil }
        let hashes = manifest.split(whereSeparator: \.isWhitespace)
        guard hashes.count == 2, hashes[0] == sha256(Data(ShaderSource.complete.utf8)),
              let bytes = try? Data(contentsOf: resources.appendingPathComponent(bundledLibraryName)),
              hashes[1] == sha256(bytes),
              let library = try? device.makeLibrary(data: bytes.withUnsafeBytes { DispatchData(bytes: $0) })
        else { return nil }
        library.label = "Vecta bundled shaders"
        return library
    }

    static func sha256(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    func pipeline(_ kind: PipelineKind, _ format: TargetFormat = .scene) throws -> any MTLRenderPipelineState {
        let key = PipelineKey(kind: kind, format: format)
        lock.lock(); defer { lock.unlock() }
        if let p = renderPipelines[key] { return p }
        let names = kind.functions
        guard let v = library.makeFunction(name: names.vertex), let f = library.makeFunction(name: names.fragment) else {
            throw RenderError.shaderCompile("missing function \(names)")
        }
        let d = MTLRenderPipelineDescriptor()
        d.label = "\(kind)"
        d.vertexFunction = v
        d.fragmentFunction = f
        d.rasterSampleCount = format.sampleCount
        if format.stencil { d.stencilAttachmentPixelFormat = .stencil8 }
        let a = d.colorAttachments[0]!
        a.pixelFormat = format.color
        a.writeMask = kind.writesColor ? .all : []
        switch kind.blending {
        case .none: a.isBlendingEnabled = false
        case .premultiplied:
            a.isBlendingEnabled = true
            a.rgbBlendOperation = .add; a.alphaBlendOperation = .add
            a.sourceRGBBlendFactor = .one; a.sourceAlphaBlendFactor = .one
            a.destinationRGBBlendFactor = .oneMinusSourceAlpha; a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        case .weighted:
            a.isBlendingEnabled = true
            a.rgbBlendOperation = .add; a.alphaBlendOperation = .add
            a.sourceRGBBlendFactor = .blendColor; a.sourceAlphaBlendFactor = .blendAlpha
            a.destinationRGBBlendFactor = .oneMinusBlendColor; a.destinationAlphaBlendFactor = .oneMinusBlendAlpha
        }
        do {
            let p = try device.makeRenderPipelineState(descriptor: d)
            renderPipelines[key] = p
            return p
        } catch {
            throw RenderError.shaderCompile("\(kind): \(error)")
        }
    }

    func compute(_ name: String) throws -> any MTLComputePipelineState {
        lock.lock(); defer { lock.unlock() }
        if let p = computePipelines[name] { return p }
        guard let f = library.makeFunction(name: name) else { throw RenderError.shaderCompile("missing kernel \(name)") }
        do {
            let p = try device.makeComputePipelineState(function: f)
            computePipelines[name] = p
            return p
        } catch {
            throw RenderError.shaderCompile("\(name): \(error)")
        }
    }

    static let computeKernels = ["blur_pass", "downsample_box", "effect_compose"]

    /// Builds every pipeline the renderer can use, so shader errors surface at once (tests call this).
    func prepareAllPipelines() throws {
        for kind in PipelineKind.allCases where kind != .accumulate { _ = try pipeline(kind) }
        for format in [MTLPixelFormat.rgba16Float, .rgba32Float] {
            _ = try pipeline(.accumulate, TargetFormat(color: format, sampleCount: 1, stencil: false))
        }
        _ = try pipeline(.copy, TargetFormat(color: .rgba8Unorm, sampleCount: 1, stencil: false))
        for name in Self.computeKernels { _ = try compute(name) }
    }
}
