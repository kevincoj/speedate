import AppKit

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

    func show(_ style: Style, _ title: String, detail: String?, actions: [Action], autoHide: TimeInterval? = nil) {
        hideWork?.cancel()
        self.actions = actions
        shownTitle = title
        shownDetail = detail ?? ""

        let background = NSVisualEffectView()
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
            let b = NSButton(title: a.title, target: self, action: #selector(tapped(_:)))
            b.tag = i
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            b.setContentHuggingPriority(.required, for: .horizontal)
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
            return b
        }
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

        if let autoHide {
            let work = DispatchWorkItem { [weak self] in self?.hide() }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + autoHide, execute: work)
        }
    }

    func hide() {
        hideWork?.cancel()
        panel.orderOut(nil)
    }

    @objc private func tapped(_ sender: NSButton) {
        guard actions.indices.contains(sender.tag) else { return }
        let action = actions[sender.tag]
        hide()
        action.handler()
    }

    @objc private func closeTapped() { hide() }
}
