// OWNER: lead (contract).
import Foundation

public struct HistoryEntry: Identifiable, Sendable {
    public let id = UUID()
    public let name: String
    public let document: Document
    /// The selection to restore when history returns to this entry.
    public fileprivate(set) var selection: Selection
    public let date = Date()
}

/// Linear undo history of whole-document snapshots. Snapshots share every untouched node, so each entry
/// costs roughly what its action changed.
public struct History: Sendable {
    public private(set) var entries: [HistoryEntry]
    public private(set) var currentIndex: Int
    public var limit: Int

    public init(initial: Document, selection: Selection = .empty, name: String = "Open", limit: Int = 200) {
        entries = [HistoryEntry(name: name, document: initial, selection: selection)]
        currentIndex = 0
        self.limit = limit
    }

    public var current: HistoryEntry { entries[currentIndex] }
    public var canUndo: Bool { currentIndex > 0 }
    public var canRedo: Bool { currentIndex < entries.count - 1 }
    public var undoName: String? { canUndo ? entries[currentIndex].name : nil }
    public var redoName: String? { canRedo ? entries[currentIndex + 1].name : nil }

    /// Records a new state after `name`, discarding any redo states.
    public mutating func record(_ name: String, _ document: Document, selection: Selection) {
        if canRedo { entries.removeSubrange((currentIndex + 1)...) }
        entries.append(HistoryEntry(name: name, document: document, selection: selection))
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
        currentIndex = entries.count - 1
    }

    /// Replaces the selection stored with the current entry. Selection changes are not history steps, so the
    /// session calls this just before recording an action: undoing that action then brings back what was
    /// selected when it started.
    public mutating func updateCurrentSelection(_ selection: Selection) {
        entries[currentIndex].selection = selection
    }

    public mutating func undo() -> HistoryEntry? {
        guard canUndo else { return nil }
        currentIndex -= 1
        return entries[currentIndex]
    }
    public mutating func redo() -> HistoryEntry? {
        guard canRedo else { return nil }
        currentIndex += 1
        return entries[currentIndex]
    }
    /// Jumps to any entry (History panel click).
    public mutating func jump(to index: Int) -> HistoryEntry {
        currentIndex = clamp(index, 0, entries.count - 1)
        return entries[currentIndex]
    }
}
