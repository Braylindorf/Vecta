import VectaCore
import VectaTools

extension EditorSession {
    /// Applies a dialog command to its original snapshot and shows the result without advancing history.
    func previewPanelCommand(_ command: EditCommand, in original: Document, selection originalSelection: Selection)
        -> (Document, Selection)? {
        var preview = original
        var selection = originalSelection
        let environment = CommandEnvironment(activeLayerID: activeLayerID, isolatedGroup: isolatedGroup, options: options)
        guard DocumentCommands.perform(command, document: &preview, selection: &selection, environment: environment) != nil else { return nil }
        document = preview
        return (preview, selection)
    }
}
