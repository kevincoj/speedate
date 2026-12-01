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

    private let panel: NSPanel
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

    func show(_ style: Style, _ title: String, detail: String?, actions: [Action], autoHide: TimeInterval? = nil) {
        hideWork?.cancel()
        self.actions = actions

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

        let top = NSStackView(views: [icon, textStack])
        top.alignment = .top
        top.spacing = 8

        var rows: [NSView] = [top]
        if !actions.isEmpty {
            let buttons = actions.enumerated().map { i, a -> NSButton in
                let b = NSButton(title: a.title, target: self, action: #selector(tapped(_:)))
                b.tag = i
                b.bezelStyle = .rounded
                b.controlSize = .small
                return b
            }
            let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")!, target: self, action: #selector(closeTapped))
            close.isBordered = false
            let buttonRow = NSStackView(views: [NSView()] + buttons + (style == .failure ? [close] : []))
            buttonRow.spacing = 6
            rows.append(buttonRow)
        }
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .trailing
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            background.widthAnchor.constraint(equalToConstant: 320),
            top.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24),
        ])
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
