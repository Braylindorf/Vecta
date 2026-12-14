import CoreGraphics
import VectaCore

/// Enumerates paint resources that can contribute to a pass, including pixels sampled by a layer effect.
struct VisiblePaint {
    let matrices: [CGAffineTransform]
    func visit(_ scene: LayerScene, in viewport: CGRect,
               path: (PathChunk) -> Void, image: (ImageItem) -> Void, effect: (RGBAColor) -> Void = { _ in }) {
        var index = 0
        while index < scene.ops.count {
            switch scene.ops[index] {
            case .paths(let chunk, let slot, _):
                if chunk.bounds.applying(matrices[slot]).intersects(viewport) { path(chunk) }
            case .image(let item, let slot, _):
                if item.bounds.applying(matrices[slot]).intersects(viewport) { image(item) }
            case .layer(let item, let slot, _):
                let reach = ceil(item.reach * matrices[slot].meanScale) + 1
                let area = viewport.insetBy(dx: -reach, dy: -reach)
                if item.bounds?.applying(matrices[slot]).intersects(area) != false {
                    for entry in item.effects {
                        switch entry {
                        case .dropShadow(_, _, let color), .innerShadow(_, _, let color), .outerGlow(_, let color): effect(color)
                        default: break
                        }
                    }
                    visit(item.scene, in: area, path: path, image: image, effect: effect)
                }
            case .clipPush(let chunk, let slot, _, let skip):
                if chunk?.bounds.applying(matrices[slot]).intersects(viewport) != true { index += skip }
            default: break
            }
            index += 1
        }
    }
}
