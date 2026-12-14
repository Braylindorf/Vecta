import AppKit
import SwiftUI
import VectaCore
import VectaTools

struct LayersPanel: View {
    @Environment(EditorSession.self) private var session

    var body: some View {
        let commit = session.commitRevision
        let selection = session.selectionRevision
        let active = session.activeLayerID
        let primary = session.document.layer(active ?? NodeID(raw: 0))
        VStack(spacing: 0) {
            LayerOutline(session: session, committed: commit, selected: selection, activeLayer: active)
            Divider()
            HStack(spacing: Theme.space1) {
                PanelIcon(symbol: "plus", label: "New Layer", action: session.addPanelLayer)
                PanelIcon(symbol: "folder.badge.plus", label: "New Group",
                          unavailable: session.document.insertionLayer(preferred: active) == nil ? "Unlock or show a layer first." : nil,
                          action: session.addPanelGroup)
                Spacer()
                Menu {
                    if let primary {
                        Button("Layer Options…") { session.dialog = .layerOptions(primary.id) }
                        Button("Duplicate Layer") { session.duplicatePanelLayer(primary.id) }
                        Button("Delete Layer", role: .destructive) { session.deletePanelLayer(primary.id) }
                            .disabled(session.document.layers.count <= 1)
                            .help(session.document.layers.count <= 1 ? "A document needs at least one layer." : "Delete Layer")
                    }
                    Button("Duplicate Objects") { session.run(.duplicate) }
                        .disabled(session.selection.isEmpty)
                        .help(session.selection.isEmpty ? "Select an object to duplicate." : "Duplicate Objects")
                } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("Layer Actions") }
                .menuStyle(.borderlessButton)
                .fixedSize()
                PanelIcon(symbol: "trash", label: session.selection.isEmpty ? "Delete Layer" : "Delete Objects",
                          unavailable: session.selection.isEmpty && (primary == nil || session.document.layers.count <= 1)
                            ? "A document needs at least one layer." : nil) {
                    if session.selection.isEmpty {
                        if let primary { session.deletePanelLayer(primary.id) }
                    } else { session.run(.delete) }
                }
            }
            .padding(.horizontal, Theme.space2)
        }
        .background(Theme.surface)
    }
}

private struct LayerOutline: NSViewRepresentable {
    let session: EditorSession
    let committed: Int
    let selected: Int
    let activeLayer: NodeID?

    func makeCoordinator() -> LayerOutlineController { LayerOutlineController(session: session) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.makeScrollView() }
    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.update(selectionRevision: selected, activeLayer: activeLayer)
    }
}

private final class LayerOutlineController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private let session: EditorSession
    private let rows = LayerRows()
    private let thumbnails = LayerThumbnails()
    private let outline = LayerOutlineView()
    private var syncing = false
    private var expanded: Set<NodeID> = []
    private var activeLayer: NodeID?
    private var selectionRevision: Int?
    /// Thumbnails are drawn in this space; assigning another profile redraws them without changing any node.
    private var workingSpace: ColorProfile?
    private var moving: [NodeID] = []
    private let dragType = NSPasteboard.PasteboardType("com.bsuite.vecta.layer-outline-row")

    init(session: EditorSession) { self.session = session }

    func makeScrollView() -> NSScrollView {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Layer"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.indentationPerLevel = Theme.space3
        outline.headerView = nil
        outline.rowHeight = Theme.rowHeight
        outline.intercellSpacing = .zero
        outline.style = .plain
        outline.backgroundColor = Theme.NS.stage
        outline.allowsMultipleSelection = true
        outline.usesAlternatingRowBackgroundColors = false
        outline.delegate = self
        outline.dataSource = self
        outline.setAccessibilityLabel("Layers and Objects")
        outline.doubleAction = #selector(renameClickedRow)
        outline.target = self
        outline.rename = { [weak self] in
            guard let self else { return }
            rename(row: outline.selectedRow)
        }
        outline.registerForDraggedTypes([dragType])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func update(selectionRevision: Int, activeLayer nextActive: NodeID?) {
        let first = self.selectionRevision == nil
        let changed = rows.update(session)
        syncing = true
        defer { syncing = false }
        if changed.rootsChanged || !changed.structure.isEmpty {
            if first, let firstRow = rows.roots.first { expanded.insert(firstRow.id) }
            let previous = expanded
            if changed.rootsChanged || changed.structure.count > 1 {
                outline.reloadData()
                for root in rows.roots { restoreExpansion(root, ids: previous) }
            } else {
                for id in changed.structure {
                    if let row = rows.byID[id], outline.row(forItem: row) >= 0 {
                        outline.reloadItem(row, reloadChildren: true)
                        restoreExpansion(row, ids: previous)
                    }
                }
            }
            expanded = previous.intersection(rows.byID.keys)
        }
        let lastActive = activeLayer
        activeLayer = nextActive
        var refresh = changed.rows
        let space = session.committedDocument.colorSettings.rgbProfile
        if space != workingSpace {
            if workingSpace != nil { refresh.formUnion(rows.byID.keys) }
            workingSpace = space
        }
        if lastActive != nextActive {
            if let lastActive { refresh.insert(lastActive) }
            if let nextActive { refresh.insert(nextActive) }
        }
        for id in refresh {
            guard let row = rows.byID[id] else { continue }
            let index = outline.row(forItem: row)
            guard index >= 0, let cell = outline.view(atColumn: 0, row: index, makeIfNecessary: false) as? LayerCell else { continue }
            configure(cell, row: row)
        }
        if self.selectionRevision != selectionRevision || lastActive != nextActive || changed.rootsChanged || !changed.structure.isEmpty {
            self.selectionRevision = selectionRevision
            syncSelection()
        }
    }

    private func restoreExpansion(_ row: LayerRows.Row, ids: Set<NodeID>) {
        guard ids.contains(row.id) else { return }
        outline.expandItem(row)
        for child in row.children where child.isExpandable { restoreExpansion(child, ids: ids) }
    }

    private func syncSelection() {
        var selected = session.selection.nodes.compactMap { rows.byID[$0] }
        if selected.isEmpty, let activeLayer, let row = rows.byID[activeLayer] { selected = [row] }
        for row in selected {
            var ancestors: [LayerRows.Row] = []
            var parent = row.parent
            while let ancestor = parent { ancestors.append(ancestor); parent = ancestor.parent }
            for ancestor in ancestors.reversed() { if !outline.isItemExpanded(ancestor) { outline.expandItem(ancestor) } }
        }
        let indices = IndexSet(selected.map { outline.row(forItem: $0) }.filter { $0 >= 0 })
        if indices != outline.selectedRowIndexes { outline.selectRowIndexes(indices, byExtendingSelection: false) }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        ((item as? LayerRows.Row)?.children ?? rows.roots).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        ((item as? LayerRows.Row)?.children ?? rows.roots)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? LayerRows.Row)?.isExpandable == true
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("VectorLayerRow")
        let row = outlineView.makeView(withIdentifier: id, owner: self) as? LayerOutlineRow ?? LayerOutlineRow()
        row.identifier = id
        return row
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let row = item as? LayerRows.Row else { return nil }
        let id = NSUserInterfaceItemIdentifier("LayerCell")
        let cell = outlineView.makeView(withIdentifier: id, owner: self) as? LayerCell ?? LayerCell()
        cell.identifier = id
        configure(cell, row: row)
        return cell
    }

    private func configure(_ cell: LayerCell, row: LayerRows.Row) {
        let id = row.id
        cell.configure(row: row, active: id == activeLayer,
                       toggleVisibility: { [weak self] in self?.session.togglePanelRow(id, lock: false) },
                       toggleLock: { [weak self] in self?.session.togglePanelRow(id, lock: true) },
                       rename: { [weak self] in self?.session.renamePanelRow(id, to: $0) })
        cell.menu = rowMenu(row)
        guard let node = row.node else { return }
        let pixels = Theme.space4 * (outline.window?.backingScaleFactor ?? 2)
        thumbnails.image(for: node, assets: session.committedDocument.assets,
                         workingSpace: session.committedDocument.colorSettings.rgbProfile, pixels: pixels) { [weak cell] image in
            guard let cell, cell.rowID == id, cell.nodeRevision == node.revision, let image else { return }
            cell.showThumbnail(image)
        }
    }

    private func rowMenu(_ row: LayerRows.Row) -> NSMenu {
        let menu = NSMenu()
        func item(_ title: String, _ action: Selector) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = row
            return item
        }
        menu.addItem(item("Rename", #selector(renameFromMenu(_:))))
        if row.isLayer {
            menu.addItem(item("Layer Options…", #selector(optionsFromMenu(_:))))
            menu.addItem(item("Duplicate Layer", #selector(duplicateFromMenu(_:))))
        }
        return menu
    }

    @objc private func renameFromMenu(_ item: NSMenuItem) {
        if let row = item.representedObject as? LayerRows.Row { rename(row: outline.row(forItem: row)) }
    }

    @objc private func optionsFromMenu(_ item: NSMenuItem) {
        if let row = item.representedObject as? LayerRows.Row { session.dialog = .layerOptions(row.id) }
    }

    @objc private func duplicateFromMenu(_ item: NSMenuItem) {
        if let row = item.representedObject as? LayerRows.Row { session.duplicatePanelLayer(row.id) }
    }

    @objc private func renameClickedRow() { rename(row: outline.clickedRow) }

    private func rename(row: Int) {
        guard row >= 0, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? LayerCell else { return }
        cell.startRenaming()
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !syncing else { return }
        let picked = outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? LayerRows.Row }
        let clicked = outline.clickedRow >= 0 ? outline.item(atRow: outline.clickedRow) as? LayerRows.Row : nil
        let valid = picked.filter { !$0.isLayer && session.document.isEditable($0.id) }.map(\.id)
        let validSet = Set(valid)
        var order = session.selection.nodes.filter(validSet.contains)
        let prior = Set(order)
        order += valid.filter { !prior.contains($0) }
        if let clicked, validSet.contains(clicked.id) {
            order.removeAll { $0 == clicked.id }
            order.append(clicked.id)
        }
        if let row = clicked ?? picked.last {
            session.activeLayerID = row.isLayer ? row.id : session.document.layer(containing: row.id)?.id
        }
        if order != session.selection.nodes { session.selection = Selection(nodes: order) }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        if let row = notification.userInfo?["NSObject"] as? LayerRows.Row { expanded.insert(row.id) }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        if !syncing, let row = notification.userInfo?["NSObject"] as? LayerRows.Row { expanded.remove(row.id) }
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let row = item as? LayerRows.Row else { return nil }
        let writer = NSPasteboardItem()
        writer.setString(String(row.id.raw), forType: dragType)
        return writer
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
                     willBeginAt screenPoint: NSPoint, forItems draggedItems: [Any]) {
        moving = draggedItems.compactMap { ($0 as? LayerRows.Row)?.id }
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
                     endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        moving = []
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo,
                     proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard info.draggingSource as? NSOutlineView === outline,
              let point = drop(item: item, index: index), session.canDropPanelRows(moving, at: point) else { return [] }
        return .move
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo,
                     item: Any?, childIndex index: Int) -> Bool {
        guard info.draggingSource as? NSOutlineView === outline, let point = drop(item: item, index: index) else { return false }
        return session.movePanelRows(moving, to: point)
    }

    private func drop(item: Any?, index: Int) -> LayerDrop? {
        let row = item as? LayerRows.Row
        if let row, !row.isExpandable { return nil }
        return LayerDrop(parent: row?.id, index: max(0, index))
    }
}

private final class LayerOutlineView: NSOutlineView {
    override func layout() {
        super.layout()
        if let viewport = enclosingScrollView?.contentView.bounds.width,
           let column = outlineTableColumn, abs(column.width - viewport) > Theme.controlLine {
            column.width = viewport
        }
    }

    var rename: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "\r" && selectedRow >= 0 { rename?() }
        else { super.keyDown(with: event) }
    }
}

private final class LayerOutlineRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        Theme.NS.selectedTint.setFill()
        dirtyRect.intersection(bounds).fill()
    }
}
