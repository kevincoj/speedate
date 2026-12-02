import AppKit
import Carbon.HIToolbox

/// A small message under the menu bar icon: "Added ✓ · Undo" (fades) or "Couldn't add · Retry · Edit" (stays).
/// It never takes keyboard focus away from what you're doing.
@MainActor
final class BubbleController {
    enum Style { case success, failure }

    struct Action {
        let title: String
        let handler: () -> Void
        init(_ title: String, _ handler: @escaping () -> Void) {
            self.title = title
            self.handler = handler
        }
    }

    /// Where to show it: the menu bar icon's frame on screen.
    var anchor: (() -> NSRect?)?

    /// A bubble background that runs `onClick` when clicked anywhere but its buttons (they handle their own clicks).
    private final class Body: NSVisualEffectView {
        var onClick: (() -> Void)?
        override func mouseDown(with event: NSEvent) {
            if let onClick { onClick() } else { super.mouseDown(with: event) }
        }
        override func resetCursorRects() {
            if onClick != nil { addCursorRect(bounds, cursor: .pointingHand) }
        }
    }
    /// What clicking the bubble's body does (open the event), if anything.
    private var opens: (() -> Void)?

    private(set) var panel: NSPanel
    private var hideWork: DispatchWorkItem?
    private var actions: [Action] = []

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 60),
                        styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isReleasedWhenClosed = false
    }

    /// Self-check: what the bubble says, and pressing one of its buttons.
    private(set) var shownTitle = ""
    private(set) var shownDetail = ""
    var actionTitles: [String] { actions.map(\.title) }
    func press(_ title: String) { actions.first { $0.title == title }?.handler() }
    var opensOnClick: Bool { opens != nil }
    /// Self-check: as if the bubble's body were clicked.
    func clickBody() { bodyClicked() }

    // MARK: Keys
    // While the bubble shows: ⌘Z = Undo, ⌘R = Retry, ⌘E = Edit. They're system-wide shortcuts (the bubble never takes
    // focus), switched on only while it's visible, and paused while one of Speedate's own windows is in front
    // (the list uses ⌘E for its full edit, and the popup's text boxes use ⌘Z).
    private static let keys: [(action: String, label: String, keyCode: Int)] = [
        ("Undo", "⌘Z", kVK_ANSI_Z), ("Retry", "⌘R", kVK_ANSI_R), ("Edit", "⌘E", kVK_ANSI_E),
    ]
    private var hotKeys: [(label: String, key: HotKey)] = []
    private var keyWatch: [NSObjectProtocol] = []
    /// True while one of Speedate's own windows (popup, list, Settings) has the keyboard.
    var speedateWindowInFront: () -> Bool = {
        guard let key = NSApp.keyWindow else { return false }
        return key.isVisible
    }
    /// The bubble's keys that work right now, e.g. ["⌘R", "⌘E"] (self-check).
    var activeKeys: [String] { hotKeys.map(\.label) }
    /// Self-check: as if that key were pressed (the same path the shortcut takes).
    func pressKey(_ label: String) {
        guard let entry = Self.keys.first(where: { $0.label == label }), activeKeys.contains(label) else { return }
        run(entry.action)
    }

    private func run(_ title: String) {
        guard let action = actions.first(where: { $0.title == title }) else { return }
        hide()
        action.handler()
    }

    /// Switches the keys on or off to match: bubble visible, no Speedate window in front.
    func refreshKeys() {
        let wanted = panel.isVisible && !speedateWindowInFront() ? keysForActions : []
        guard wanted.map(\.label) != activeKeys else { return }
        hotKeys = wanted.compactMap { k in
            HotKey(keyCode: UInt32(k.keyCode), modifiers: UInt32(cmdKey)) { [weak self] in
                Task { @MainActor in self?.run(k.action) }
            }.map { (k.label, $0) }
        }
    }

    private func watchKeyWindows() {
        guard keyWatch.isEmpty else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            keyWatch.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // After the change settles (a closing window resigns before the key window is updated).
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.refreshKeys() } }
            })
        }
    }

    /// ⌘Z only on a bubble that fades by itself ("Added ✓", 4 s): one that stays (e.g. "Added 2 of 3 · 1 waiting")
    /// would otherwise hold ⌘Z in every app until it's closed.
    private var fades = false
    /// A bubble that stays (failed) holds its keys only this long; then they're released and only clicks work.
    static let failureKeyLifetime: TimeInterval = 10
    var keyLifetime = failureKeyLifetime
    private var keysExpired = false
    private var keyExpiry: DispatchWorkItem?
    private var buttons: [NSButton] = []
    private var keysForActions: [(action: String, label: String, keyCode: Int)] {
        guard !keysExpired else { return [] }
        return Self.keys.filter { k in (k.action != "Undo" || fades) && actions.contains { $0.title == k.action } }
    }

    private func buttonTitle(_ action: String) -> String {
        keysForActions.first { $0.action == action }.map { "\(action)  \($0.label)" } ?? action
    }

    func show(_ style: Style, _ title: String, detail: String?, actions: [Action], autoHide: TimeInterval? = nil,
              opens: (() -> Void)? = nil) {
        hideWork?.cancel()
        self.opens = opens
        self.actions = actions
        fades = autoHide != nil
        keysExpired = false
        keyExpiry?.cancel()
        shownTitle = title
        shownDetail = detail ?? ""

        let background = Body()
        if opens != nil {
            background.onClick = { [weak self] in self?.bodyClicked() }
            background.toolTip = "Click to open in your calendar"
        }
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 10

        let icon = NSImageView(image: NSImage(systemSymbolName: style == .success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                              accessibilityDescription: nil)!)
        icon.contentTintColor = style == .success ? .systemGreen : .systemOrange

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        titleLabel.lineBreakMode = .byTruncatingTail
        var texts: [NSView] = [titleLabel]
        if let detail, !detail.isEmpty {
            let d = NSTextField(wrappingLabelWithString: detail)
            d.textColor = .secondaryLabelColor
            d.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            d.preferredMaxLayoutWidth = 260
            texts.append(d)
        }
        let textStack = NSStackView(views: texts)
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2

        let buttons = actions.enumerated().map { i, a -> NSButton in
            let b = NSButton(title: self.buttonTitle(a.title), target: self, action: #selector(tapped(_:)))
            b.tag = i
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            b.setContentHuggingPriority(.required, for: .horizontal)
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
            return b
        }
        self.buttons = buttons
        var trailing: [NSView] = buttons.count == 1 ? buttons : []  // one action (Undo) sits on the title's line
        if style == .failure {
            let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")!, target: self, action: #selector(closeTapped))
            close.isBordered = false
            close.setContentHuggingPriority(.required, for: .horizontal)
            trailing.append(close)
        }
        let trailingStack = NSStackView(views: trailing)
        trailingStack.spacing = 6

        [icon, textStack, trailingStack].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview($0)
        }
        let padX: CGFloat = 10, padY: CGFloat = 8, gap: CGFloat = 8
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var constraints = [
            background.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
            background.widthAnchor.constraint(greaterThanOrEqualToConstant: 240),
            icon.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: padX),
            icon.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            textStack.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: gap),
            textStack.topAnchor.constraint(equalTo: background.topAnchor, constant: padY),
            trailingStack.leadingAnchor.constraint(greaterThanOrEqualTo: textStack.trailingAnchor, constant: gap),
            trailingStack.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -padX),
            trailingStack.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),  // centered on the title line
        ]
        if buttons.count > 1 {
            // Several actions: their own line, starting where the text starts.
            let row = NSStackView(views: buttons)
            row.spacing = 6
            row.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(row)
            constraints += [
                row.leadingAnchor.constraint(equalTo: textStack.leadingAnchor),
                row.trailingAnchor.constraint(lessThanOrEqualTo: background.trailingAnchor, constant: -padX),
                row.topAnchor.constraint(equalTo: textStack.bottomAnchor, constant: 6),
                row.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -padY),
            ]
        } else {
            constraints.append(textStack.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -padY))
        }
        NSLayoutConstraint.activate(constraints)
        panel.contentView = background
        panel.layoutIfNeeded()
        let size = background.fittingSize
        panel.setContentSize(size)

        // Just under the menu bar icon, kept on screen.
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let icon_ = anchor?() ?? NSRect(x: screen.maxX - 200, y: screen.maxY, width: 0, height: 0)
        var x = icon_.midX - size.width / 2
        x = min(max(x, screen.minX + 8), screen.maxX - size.width - 8)
        panel.setFrameOrigin(NSPoint(x: x, y: icon_.minY - size.height - 6))
        panel.orderFrontRegardless()
        watchKeyWindows()
        refreshKeys()

        if autoHide == nil {
            let expiry = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.keysExpired = true
                self.refreshKeys()
                for b in self.buttons { b.title = self.actions.indices.contains(b.tag) ? self.actions[b.tag].title : b.title }
            }
            keyExpiry = expiry
            DispatchQueue.main.asyncAfter(deadline: .now() + keyLifetime, execute: expiry)
        }
        if let autoHide {
            let work = DispatchWorkItem { [weak self] in self?.hide() }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + autoHide, execute: work)
        }
    }

    func hide() {
        hideWork?.cancel()
        keyExpiry?.cancel()
        panel.orderOut(nil)
        refreshKeys()
    }

    @objc private func tapped(_ sender: NSButton) {
        guard actions.indices.contains(sender.tag) else { return }
        run(actions[sender.tag].title)
    }

    @objc private func closeTapped() { hide() }

    private func bodyClicked() {
        guard let opens else { return }
        hide()
        opens()
    }
}
