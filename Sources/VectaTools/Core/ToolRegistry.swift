// OWNER: lead (contract). Creates tool instances by ID.
import VectaCore

@MainActor
public enum ToolRegistry {
    /// A new instance of the tool. Tools that are not built yet fall back to a tool that does nothing.
    public static func make(_ id: ToolID) -> any Tool {
        ToolFactory.make(id) ?? PlaceholderTool(id: id)
    }
    /// Whether a real implementation exists (the palette disables the rest).
    public static func isAvailable(_ id: ToolID) -> Bool { ToolFactory.make(id) != nil }
}

@MainActor
final class PlaceholderTool: Tool {
    let id: ToolID
    init(id: ToolID) { self.id = id }
    func pointerDown(_ event: ToolEvent, _ context: any ToolContext) {
        context.showMessage("The \(id.title) tool is not available yet.")
    }
}
