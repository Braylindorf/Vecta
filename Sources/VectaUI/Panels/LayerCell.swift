import AppKit
import VectaCore

final class LayerCell: NSTableCellView, NSTextFieldDelegate {
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let visibility = NSButton()
    private let lock = NSButton()
    private var toggleVisibility: (() -> Void)?
    private var toggleLock: (() -> Void)?
    private var rename: ((String) -> Void)?
    private var savedTitle = ""
    private(set) var rowID: NodeID?
    private(set) var nodeRevision: UInt64?

    init() {
        super.init(frame: .zero)
        icon.imageScaling = .scaleProportionallyUpOrDown
        title.font = Theme.NS.textBody
        title.alignment = .left
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        title.focusRingType = .exterior
        title.delegate = self
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)

        for (button, action) in [(visibility, #selector(changeVisibility)), (lock, #selector(changeLock))] {
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.target = self
            button.action = action
            button.setButtonType(.momentaryChange)
        }
        let stack = NSStackView(views: [icon, title, visibility, lock])
        stack.alignment = .centerY
        stack.distribution = .fill
        stack.spacing = Theme.space1
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.space1),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.space1),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: Theme.space4),
            icon.heightAnchor.constraint(equalToConstant: Theme.space4),
            visibility.widthAnchor.constraint(equalToConstant: Theme.hitMin),
            visibility.heightAnchor.constraint(equalToConstant: Theme.rowHeight),
            lock.widthAnchor.constraint(equalToConstant: Theme.hitMin),
            lock.heightAnchor.constraint(equalToConstant: Theme.rowHeight)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(row: LayerRows.Row, active: Bool, toggleVisibility: @escaping () -> Void,
                   toggleLock: @escaping () -> Void, rename: @escaping (String) -> Void) {
        let sameArtwork = rowID == row.id && nodeRevision == row.node?.revision && icon.image?.isTemplate == false
        rowID = row.id
        nodeRevision = row.node?.revision
        let state = row.state
        savedTitle = state.title
        if !title.isEditable { title.stringValue = state.title }
        title.font = row.isLayer ? Theme.NS.textHeading : Theme.NS.textBody
        title.textColor = state.visible ? (active ? Theme.NS.accent : Theme.NS.fg) : Theme.NS.muted
        if !sameArtwork {
            icon.image = NSImage(systemSymbolName: state.symbol, accessibilityDescription: nil)
            icon.contentTintColor = NSColor(cgColor: state.color.cgColor)
        }

        let visibilityTitle = state.visible ? "Hide \(state.title)" : "Show \(state.title)"
        visibility.image = NSImage(systemSymbolName: state.visible ? "eye" : "eye.slash", accessibilityDescription: visibilityTitle)
        visibility.contentTintColor = state.visible ? Theme.NS.fg : Theme.NS.muted
        visibility.toolTip = visibilityTitle
        visibility.setAccessibilityLabel(visibilityTitle)

        let lockTitle = state.locked ? "Unlock \(state.title)" : "Lock \(state.title)"
        lock.image = NSImage(systemSymbolName: state.locked ? "lock" : "lock.open", accessibilityDescription: lockTitle)
        lock.contentTintColor = state.locked ? Theme.NS.fg : Theme.NS.muted
        lock.toolTip = lockTitle
        lock.setAccessibilityLabel(lockTitle)

        self.toggleVisibility = toggleVisibility
        self.toggleLock = toggleLock
        self.rename = rename
        setAccessibilityLabel(state.title)
    }

    func showThumbnail(_ image: CGImage) {
        icon.image = NSImage(cgImage: image, size: CGSize(width: Theme.space4, height: Theme.space4))
    }

    func startRenaming() {
        title.isEditable = true
        title.isSelectable = true
        title.isBordered = true
        title.selectText(nil)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard title.isEditable else { return }
        let movement = (notification.userInfo?["NSTextMovement"] as? NSNumber)?.intValue
        let next = title.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        title.isEditable = false
        title.isSelectable = false
        title.isBordered = false
        if movement == NSTextMovement.cancel.rawValue || next.isEmpty { title.stringValue = savedTitle }
        else if next != savedTitle { rename?(next) }
    }

    @objc private func changeVisibility() { toggleVisibility?() }
    @objc private func changeLock() { toggleLock?() }
}
