import AppKit

/// In full screen AppKit shows the window buttons in a bar of their own,
/// which slides down over the top of the window when the menu bar does. A
/// window with a toolbar gets a bar that can be left clear: the window
/// buttons then come down on a capsule of their own, over the window, which
/// stays as it is.
@MainActor
final class FullScreenTitlebar: NSObject, NSToolbarDelegate {
    private static let toolbarID = NSToolbar.Identifier("flow.fullScreenToolbar")
    private static let placeholderID = NSToolbarItem.Identifier("flow.fullScreenPlaceholder")
    static let capsuleHeight: CGFloat = 28

    private weak var window: NSWindow?
    private let placeholder = PlaceholderView()
    let capsule = NSVisualEffectView()
    private(set) weak var bar: NSWindow?
    private var savedStyle: NSWindow.ToolbarStyle?
    private var hiddenViews: [NSView] = []

    init(window: NSWindow) {
        self.window = window
        super.init()
        capsule.material = .popover
        capsule.blendingMode = .withinWindow
        capsule.state = .active
        capsule.wantsLayer = true
        capsule.layer?.masksToBounds = true
        capsule.layer?.cornerCurve = .continuous
        capsule.layer?.cornerRadius = Self.capsuleHeight / 2
        placeholder.onWindowChange = { [weak self] in self?.placeholderDidMove() }
    }

    /// Before the transition, so the toolbar goes to the full-screen bar
    /// with the window buttons.
    func enter() {
        guard let window, window.toolbar == nil else { return }
        let toolbar = NSToolbar(identifier: Self.toolbarID)
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        savedStyle = window.toolbarStyle
        window.toolbarStyle = .unifiedCompact
        window.toolbar = toolbar
    }

    func exit() {
        detach()
        guard let window, window.toolbar?.identifier == Self.toolbarID else { return }
        window.toolbar = nil
        if let savedStyle { window.toolbarStyle = savedStyle }
        savedStyle = nil
    }

    /// Finds the full-screen bar when AppKit makes one.
    private func placeholderDidMove() {
        guard let bar = placeholder.window, bar !== window else { return }
        attach(to: bar)
    }

    func attach(to bar: NSWindow) {
        if self.bar !== bar {
            detach()
            self.bar = bar
            NotificationCenter.default.addObserver(self, selector: #selector(barDidMove), name: NSWindow.didMoveNotification, object: bar)
        }
        barDidMove()
    }

    private func detach() {
        capsule.removeFromSuperview()
        for view in hiddenViews {
            view.alphaValue = 1
            view.isHidden = false
        }
        hiddenViews = []
        guard let bar else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didMoveNotification, object: bar)
        bar.ignoresMouseEvents = false
        self.bar = nil
    }

    /// The bar is at the top of the window while the menu bar is hidden,
    /// with the window buttons faded out.
    var isShowingButtons: Bool {
        guard let window, let bar else { return false }
        return window.frame.maxY - bar.frame.maxY > 1
    }

    /// While the buttons are faded out the bar lets clicks through to the
    /// window, the buttons' own place included.
    @objc func barDidMove() {
        guard let bar else { return }
        clearBackground(of: bar)
        let showing = isShowingButtons
        bar.ignoresMouseEvents = !showing
        placeCapsule()
        capsule.isHidden = !showing
    }

    /// Behind the window buttons, as far past them on every side as half the
    /// capsule's height is past theirs.
    private func placeCapsule() {
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window?.standardWindowButton($0) }
        guard let first = buttons.first, let superview = first.superview, first.window === bar else {
            capsule.removeFromSuperview()
            return
        }
        let union = buttons.map(\.frame).reduce(NSRect.null) { $0.union($1) }
        let pad = (Self.capsuleHeight - union.height) / 2
        if capsule.superview !== superview {
            capsule.removeFromSuperview()
            superview.addSubview(capsule, positioned: .below, relativeTo: first)
        }
        capsule.frame = union.insetBy(dx: -pad, dy: -pad)
    }

    /// Keeps the bar clear, so only the capsule shows, each time AppKit
    /// draws its backdrop again. The window's own title bar is lent to the
    /// bar, so what is hidden here is shown again on the way out.
    private func clearBackground(of bar: NSWindow) {
        bar.isOpaque = false
        bar.backgroundColor = .clear
        guard let content = bar.contentView else { return }
        if content.responds(to: NSSelectorFromString("setNeedsOpaqueBackstop:")) {
            content.setValue(false, forKey: "needsOpaqueBackstop")
        }
        var views = content.superview.map { [$0] } ?? [content]
        while let view = views.popLast() {
            let name = String(describing: type(of: view))
            if name == "NSTitlebarBackgroundView" || name == "_NSTitlebarDecorationView" {
                if !view.isHidden { hiddenViews.append(view) }
                view.alphaValue = 0
                view.isHidden = true
            } else {
                views.append(contentsOf: view.subviews)
            }
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.placeholderID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.placeholderID]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard itemIdentifier == Self.placeholderID else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.view = placeholder
        item.isBordered = false
        return item
    }
}

/// Draws nothing and says where the toolbar is.
private final class PlaceholderView: NSView {
    var onWindowChange: (() -> Void)?

    override var intrinsicContentSize: NSSize { NSSize(width: 1, height: 1) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?()
    }
}
