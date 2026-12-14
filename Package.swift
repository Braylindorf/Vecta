// swift-tools-version: 6.2
import PackageDescription

// Vecta — an Apple silicon–native vector illustration app.
// Module graph (arrows = "depends on"):
//   VectaApp → VectaUI → { VectaTools, VectaIO → VectaRender } → VectaCore → VectaGeometry
//   (VectaUI also depends on VectaRender, VectaCore and VectaGeometry directly.)
// VectaCore uses PrismColor, the suite’s colour engine. All other dependencies are Apple frameworks.

let package = Package(
    name: "Vecta",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Vecta", targets: ["VectaApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Braylindorf/PrismColor", exact: "1.0.0"),
    ],
    targets: [
        // Pure path math: the anchor-based path model, flattening, stroking, booleans, fitting, hit testing.
        .target(name: "VectaGeometry"),
        // The value-typed document model, history, selection, viewport, text layout, overlay vocabulary.
        .target(name: "VectaCore", dependencies: [
            "VectaGeometry",
            .product(name: "PrismColorCore", package: "PrismColor"),
            .product(name: "PrismColorApple", package: "PrismColor"),
            .product(name: "PrismColorMetal", package: "PrismColor"),
        ]),
        // Metal canvas renderer and the CoreGraphics reference renderer. Shader sources are Swift strings.
        .target(name: "VectaRender", dependencies: [
            "VectaCore",
            .product(name: "PrismColorCore", package: "PrismColor"),
            .product(name: "PrismColorApple", package: "PrismColor"),
            .product(name: "PrismColorMetal", package: "PrismColor"),
        ]),
        .target(name: "VectaTools", dependencies: ["VectaCore"]),
        .target(name: "VectaIO", dependencies: ["VectaCore", "VectaRender"]),
        .target(
            name: "VectaUI",
            dependencies: ["VectaCore", "VectaRender", "VectaTools", "VectaIO"],
            resources: [.process("Resources")],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .executableTarget(
            name: "VectaApp",
            dependencies: ["VectaUI"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "VectaGeometryTests", dependencies: ["VectaGeometry"]),
        .testTarget(name: "VectaCoreTests", dependencies: ["VectaCore"], resources: [.copy("Fixtures")]),
        .testTarget(name: "VectaRenderTests", dependencies: ["VectaCore", "VectaRender"], resources: [.copy("Fixtures")]),
        .testTarget(name: "VectaToolsTests", dependencies: ["VectaCore", "VectaTools"]),
        .testTarget(name: "VectaIOTests", dependencies: ["VectaCore", "VectaRender", "VectaIO"]),
        // End-to-end: drives EditorSession with the real tools, renderer and file formats.
        .testTarget(name: "VectaIntegrationTests",
                    dependencies: ["VectaCore", "VectaRender", "VectaTools", "VectaIO", "VectaUI"]),
    ]
)
