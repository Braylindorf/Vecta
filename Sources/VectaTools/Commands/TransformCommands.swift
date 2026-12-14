import CoreGraphics
import Foundation
import VectaCore

/// Affine transform commands: move, rotate, scale, reflect, shear, and transformAgain.
enum TransformCommands {
    private static let epsilon = 1e-12

    static func availability(
        of command: EditCommand,
        document: Document,
        selection: Selection,
        environment: CommandEnvironment
    ) -> (enabled: Bool, reason: String?) {
        if case .transformAgain = command {
            guard let last = environment.lastTransform, isRepeatableTransform(last) else {
                return (false, "No transform to repeat.")
            }
            return availability(of: last, document: document, selection: selection, environment: environment)
        }

        let ids = CommandHelpers.editableTopLevel(document, selection)
        guard !ids.isEmpty else {
            return selection.isEmpty
                ? (false, "Select an object first.")
                : (false, "Selected objects are locked or hidden.")
        }

        switch command {
        case .move(let dx, let dy, let copy):
            if !copy && abs(dx) < epsilon && abs(dy) < epsilon {
                return (false, "Move distance is zero.")
            }
            return (true, nil)

        case .rotate(let degrees, _, let copy):
            let mod = degrees.truncatingRemainder(dividingBy: 360)
            if !copy && (abs(mod) < epsilon || abs(abs(mod) - 360) < epsilon) {
                return (false, "Rotation angle is zero.")
            }
            return (true, nil)

        case .scale(let x, let y, _, let copy):
            if abs(x) < 1e-9 || abs(y) < 1e-9 {
                return (false, "Scale factor cannot be zero.")
            }
            if !copy && abs(x - 1) < epsilon && abs(y - 1) < epsilon {
                return (false, "Scale is unchanged.")
            }
            return (true, nil)

        case .reflect:
            return (true, nil)

        case .shear(let degrees, _, _, let copy):
            let radians = degrees * .pi / 180
            if abs(cos(radians)) < 1e-6 {
                return (false, "Shear angle cannot be 90 degrees.")
            }
            if !copy && abs(tan(radians)) < epsilon {
                return (false, "Shear angle is zero.")
            }
            return (true, nil)

        default:
            return (false, "Unsupported command.")
        }
    }

    static func perform(
        _ command: EditCommand,
        document: inout Document,
        selection: inout Selection,
        environment: CommandEnvironment
    ) -> String? {
        if case .transformAgain = command {
            guard let last = environment.lastTransform, isRepeatableTransform(last) else { return nil }
            guard perform(last, document: &document, selection: &selection, environment: environment) != nil else {
                return nil
            }
            return command.title
        }

        guard availability(of: command, document: document, selection: selection, environment: environment).enabled else {
            return nil
        }

        let ids = CommandHelpers.editableTopLevel(document, selection)
        guard !ids.isEmpty else { return nil }

        let bounds = document.geometryBounds(of: ids)
        let defaultPivot = bounds.isNull ? .zero : bounds.center

        let transform: CGAffineTransform
        let shouldCopy: Bool

        switch command {
        case .move(let dx, let dy, let copy):
            transform = CGAffineTransform(translationX: dx, y: dy)
            shouldCopy = copy

        case .rotate(let degrees, let pivot, let copy):
            // Document coordinates have y pointing down, so positive rotationAngle rotates clockwise on screen.
            let radians = degrees * .pi / 180
            transform = CGAffineTransform(rotationAngle: radians).around(pivot ?? defaultPivot)
            shouldCopy = copy

        case .scale(let x, let y, let pivot, let copy):
            transform = CGAffineTransform(scaleX: x, y: y).around(pivot ?? defaultPivot)
            shouldCopy = copy

        case .reflect(let axis, let pivot, let copy):
            // Illustrator convention: Horizontal reflects across the horizontal axis (flips top-to-bottom);
            // Vertical reflects across the vertical axis (flips left-to-right).
            let raw: CGAffineTransform = switch axis {
            case .horizontal: CGAffineTransform(scaleX: 1, y: -1)
            case .vertical: CGAffineTransform(scaleX: -1, y: 1)
            }
            transform = raw.around(pivot ?? defaultPivot)
            shouldCopy = copy

        case .shear(let degrees, let axis, let pivot, let copy):
            let s = tan(degrees * .pi / 180)
            let raw: CGAffineTransform = switch axis {
            case .horizontal: CGAffineTransform(a: 1, b: 0, c: s, d: 1, tx: 0, ty: 0)
            case .vertical: CGAffineTransform(a: 1, b: s, c: 0, d: 1, tx: 0, ty: 0)
            }
            transform = raw.around(pivot ?? defaultPivot)
            shouldCopy = copy

        default:
            return nil
        }

        let targets: [NodeID]
        if shouldCopy {
            targets = ArrangeCommands.duplicateNodes(ids, in: &document)
            guard !targets.isEmpty else { return nil }
            selection.set(targets)
        } else {
            targets = ids
        }

        if !transform.isIdentity {
            let scaleStrokes = environment.options.scaleStrokes
            CommandHelpers.batchUpdateNodes(&document, ids: Set(targets)) { node in
                node.apply(transform, scaleStrokes: scaleStrokes)
            }
        }
        return command.title
    }

    private static func isRepeatableTransform(_ command: EditCommand) -> Bool {
        switch command {
        case .move, .rotate, .scale, .reflect, .shear: true
        default: false
        }
    }
}
