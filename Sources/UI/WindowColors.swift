import AppKit

/// The window's own colours, taken from the terminal's theme so the sidebar
/// and the space around the terminals read as one surface with them.
struct WindowColors {
    /// Tints the frosted backdrop behind the sidebar and around the
    /// terminals: the terminal's own background, translucent enough to keep
    /// some of the desktop's colour and none of its detail.
    let canvas: NSColor
    /// The terminal's own background, which a pane's header shares.
    let pane: NSColor
    let border: NSColor
    let focusedBorder: NSColor
    let hover: NSColor
    let text: NSColor
    let secondaryText: NSColor
    /// Marks a control that is switched on. Themes name no accent of their
    /// own, so it is the first of their colours, blue before the others,
    /// that is both vivid and clear of the background. A theme without one
    /// gets its text colour, which still stands out from the other icons.
    let accent: NSColor
    /// Tints the glass behind a selected row or tab.
    let selection: NSColor
    /// Whether the selection's glass casts a shadow, which a light theme
    /// needs to lift it and a dark one cannot show.
    let selectionCastsShadow: Bool

    static let canvasOpacity: CGFloat = 0.8
    private static let accentContrast: CGFloat = 3
    /// Blue, cyan, magenta, green and yellow, each before its bright twin.
    /// Red is left out, as it reads as an error.
    private static let accentOrder = [4, 12, 6, 14, 5, 13, 2, 10, 3, 11]

    /// `opacity` is the terminals' own, which leaves the backdrop's tint alone.
    init(background: NSColor, foreground: NSColor, accents: [NSColor] = [], opacity: Double) {
        let background = background.usingColorSpace(.sRGB) ?? background
        let foreground = foreground.usingColorSpace(.sRGB) ?? foreground
        let isLight = background.isLight
        // A light theme has nowhere lighter to go, so its panes and its
        // selection can only stand out from a canvas a step darker than they
        // are. A dark theme's stand out by being lighter than the canvas.
        let ground = isLight ? background.reaching(contrast: 1.16, against: background, toward: foreground) : background
        canvas = ground.withAlphaComponent(Self.canvasOpacity)
        pane = background.withAlphaComponent(opacity)
        // Steps away from the background rather than fixed tints, so a card
        // stands out by the same amount whatever the theme's contrast.
        // Only a little apart, so the gap beside a focused pane does not look
        // wider on one side; the header text and dimming carry focus.
        border = background.reaching(contrast: 1.2, against: background, toward: foreground)
        focusedBorder = background.reaching(contrast: 1.3, against: background, toward: foreground)
        let raised = background.reaching(contrast: 1.25, against: background, toward: foreground).withAlphaComponent(opacity)
        hover = foreground.withAlphaComponent(0.05)
        // Untinted glass lightens a dark theme to a mid grey, and fully
        // tinted it sinks into the canvas; half strength leaves a clear step.
        selection = isLight ? background.withAlphaComponent(0.6) : raised.withAlphaComponent(0.5)
        selectionCastsShadow = isLight
        // Themes such as Solarized keep their text close to the background,
        // and the backdrop takes a little more contrast away, so both are
        // pushed out until they stay readable over it.
        text = foreground.reaching(contrast: 5.2, against: background, toward: foreground)
        secondaryText = background.mixed(0.6, with: foreground).reaching(contrast: 3.6, against: background, toward: text)
        let vivid = accents.map { $0.usingColorSpace(.sRGB) ?? $0 }.filter { $0.saturationComponent >= 0.35 }
        // Lightened or darkened on its own rather than toward the text, which
        // would take its colour away and leave it looking like any other icon.
        accent =
            vivid.first { $0.contrast(with: background) >= Self.accentContrast }
            ?? vivid.first.map { $0.reaching(contrast: Self.accentContrast, against: background, toward: $0) }
            ?? text
    }

    init(config: GhosttyConfig) {
        let palette = config.palette
        self.init(
            background: config.backgroundColor, foreground: config.foregroundColor,
            accents: Self.accentOrder.filter(palette.indices.contains).map { palette[$0] }, opacity: config.backgroundOpacity)
    }
}

extension NSColor {
    func mixed(_ fraction: CGFloat, with other: NSColor) -> NSColor {
        blended(withFraction: fraction, of: other) ?? self
    }

    /// The first colour on the way from this one to `target`, and on past it
    /// to black or white, whichever stands further from `background`, that
    /// stands out from `background` by the given contrast ratio.
    func reaching(contrast ratio: CGFloat, against background: NSColor, toward target: NSColor) -> NSColor {
        let extreme: NSColor = background.contrast(with: .white) > background.contrast(with: .black) ? .white : .black
        let steps = 64
        for step in 0...(2 * steps) {
            let t = CGFloat(step) / CGFloat(steps)
            let color = t <= 1 ? mixed(t, with: target) : target.mixed(t - 1, with: extreme)
            if color.contrast(with: background) >= ratio { return color }
        }
        return extreme
    }

    /// The WCAG contrast ratio, from 1 for the same colour to 21.
    /// Whether black text reads better on it than white. The window's
    /// appearance and its colours both go by this.
    var isLight: Bool {
        contrast(with: .black) > contrast(with: .white)
    }

    func contrast(with other: NSColor) -> CGFloat {
        let (a, b) = (relativeLuminance, other.relativeLuminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private var relativeLuminance: CGFloat {
        guard let rgb = usingColorSpace(.sRGB) else { return 0 }
        func linear(_ c: CGFloat) -> CGFloat { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }
}

/// The window's frosted glass: whatever lies behind, blurred and tinted. Laid
/// behind the window it frosts the desktop; within it, the panes under the
/// command palette, which so reads as the same glass as the window.
final class FrostedView: NSVisualEffectView {
    private let tint = FillView()

    var tintColor: NSColor {
        get { tint.color }
        set { tint.color = newValue }
    }

    init(blendingMode: NSVisualEffectView.BlendingMode) {
        super.init(frame: .zero)
        material = .underWindowBackground
        self.blendingMode = blendingMode
        // Stays frosted while the window is in the background, as the
        // terminals in it do not change either.
        state = .active
        tint.frame = bounds
        tint.autoresizingMask = [.width, .height]
        addSubview(tint)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

/// A view filled with one colour.
final class FillView: NSView {
    var color: NSColor = .clear {
        didSet { needsDisplay = true }
    }
    /// A hairline is one device pixel tall on any display.
    private let isHairline: Bool

    init(hairline: Bool = false) {
        isHairline = hairline
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = color.cgColor
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: isHairline ? hairlineWidth : NSView.noIntrinsicMetric)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if isHairline { invalidateIntrinsicContentSize() }
    }
}

/// A list row whose selection is a pane of glass, `inset` in from the row's
/// edges.
class GlassRowView: NSTableRowView {
    var colors: WindowColors? {
        didSet { glass.colors = colors }
    }

    private let inset: NSEdgeInsets
    private let glass: SelectionGlass

    init(inset: NSEdgeInsets, cornerRadius: CGFloat) {
        self.inset = inset
        glass = SelectionGlass(cornerRadius: cornerRadius)
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isSelected: Bool {
        didSet { glass.show(isSelected, in: self) }
    }

    override func layout() {
        super.layout()
        glass.frame = NSRect(
            x: bounds.minX + inset.left, y: bounds.minY + inset.top,
            width: max(0, bounds.width - inset.left - inset.right), height: max(0, bounds.height - inset.top - inset.bottom))
    }

    override func drawSelection(in dirtyRect: NSRect) {}

    var selectionFrame: NSRect? { glass.superview === self ? glass.frame : nil }
}

/// The glass behind a selected row or tab. It sits under whatever the row
/// shows and is only in the view tree while the row is selected, so the rows
/// that aren't cost nothing.
final class SelectionGlass: NSGlassEffectView {
    var colors: WindowColors? {
        didSet {
            tintColor = colors?.selection
            shadow = colors?.selectionCastsShadow == true ? Self.lift : nil
        }
    }

    private static let lift: NSShadow = {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
        shadow.shadowBlurRadius = 3.5
        shadow.shadowOffset = NSSize(width: 0, height: -1.5)
        return shadow
    }()

    init(cornerRadius: CGFloat) {
        super.init(frame: .zero)
        self.cornerRadius = cornerRadius
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ shows: Bool, in view: NSView) {
        if shows, superview !== view {
            view.addSubview(self, positioned: .below, relativeTo: nil)
            view.needsLayout = true
        } else if !shows {
            removeFromSuperview()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
