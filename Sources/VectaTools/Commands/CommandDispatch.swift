// Implementation of DocumentCommands. Dispatches every EditCommand case to its family implementation.
import VectaCore

enum CommandDispatch {
    static func availability(
        of command: EditCommand,
        document: Document,
        selection: Selection,
        environment: CommandEnvironment
    ) -> (enabled: Bool, reason: String?) {
        switch command {
        case .selectAll, .deselect, .selectInverse, .selectSameFill, .selectSameStroke, .selectSameAppearance:
            return SelectCommands.availability(of: command, document: document, selection: selection, environment: environment)

        case .delete, .duplicate, .bringToFront, .bringForward, .sendBackward, .sendToBack,
             .group, .ungroup, .lock, .unlockAll, .hide, .showAll:
            return ArrangeCommands.availability(of: command, document: document, selection: selection, environment: environment)

        case .move, .rotate, .scale, .reflect, .shear, .transformAgain:
            return TransformCommands.availability(of: command, document: document, selection: selection, environment: environment)

        case .align, .distribute:
            return AlignCommands.availability(of: command, document: document, selection: selection, environment: environment)

        case .join, .average, .reversePath, .closePath, .outlineStroke, .offsetPath, .simplify, .addAnchorPoints, .cleanUp:
            return PathCommands.availability(of: command, document: document, selection: selection, environment: environment)

        case .makeCompoundPath, .releaseCompoundPath, .makeClippingMask, .releaseClippingMask:
            return CompoundAndClipCommands.availability(of: command, document: document, selection: selection, environment: environment)

        case .pathfinder(let op):
            return PathfinderCommands.availability(of: op, document: document, selection: selection, environment: environment)

        case .expand, .createOutlines:
            return ExpandCommands.availability(of: command, document: document, selection: selection, environment: environment)

        case .convertAnchorsToCorner, .convertAnchorsToSmooth, .deleteSelectedAnchors, .cutPathAtSelectedAnchors:
            return AnchorCommands.availability(of: command, document: document, selection: selection, environment: environment)
        }
    }

    static func perform(
        _ command: EditCommand,
        document: inout Document,
        selection: inout Selection,
        environment: CommandEnvironment
    ) -> String? {
        switch command {
        case .selectAll, .deselect, .selectInverse, .selectSameFill, .selectSameStroke, .selectSameAppearance:
            return SelectCommands.perform(command, document: &document, selection: &selection, environment: environment)

        case .delete, .duplicate, .bringToFront, .bringForward, .sendBackward, .sendToBack,
             .group, .ungroup, .lock, .unlockAll, .hide, .showAll:
            return ArrangeCommands.perform(command, document: &document, selection: &selection, environment: environment)

        case .move, .rotate, .scale, .reflect, .shear, .transformAgain:
            return TransformCommands.perform(command, document: &document, selection: &selection, environment: environment)

        case .align, .distribute:
            return AlignCommands.perform(command, document: &document, selection: &selection, environment: environment)

        case .join, .average, .reversePath, .closePath, .outlineStroke, .offsetPath, .simplify, .addAnchorPoints, .cleanUp:
            return PathCommands.perform(command, document: &document, selection: &selection, environment: environment)

        case .makeCompoundPath, .releaseCompoundPath, .makeClippingMask, .releaseClippingMask:
            return CompoundAndClipCommands.perform(command, document: &document, selection: &selection, environment: environment)

        case .pathfinder(let op):
            return PathfinderCommands.perform(op, document: &document, selection: &selection, environment: environment)

        case .expand, .createOutlines:
            return ExpandCommands.perform(command, document: &document, selection: &selection, environment: environment)

        case .convertAnchorsToCorner, .convertAnchorsToSmooth, .deleteSelectedAnchors, .cutPathAtSelectedAnchors:
            return AnchorCommands.perform(command, document: &document, selection: &selection, environment: environment)
        }
    }
}
