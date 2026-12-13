import AppKit

/// The one mark for what the agents in a group of terminals are doing: a
/// spinner while they work, and a badge once one of them wants a look.
final class AgentMarkView: NSView {
    static let size: CGFloat = 14
    private static let badgeSize: CGFloat = 11
    private static let lineWidth: CGFloat = 2
    private static let spinKey = "spin"
    /// The light goes round in steps. While anything on screen animates
    /// smoothly, WindowServer composites every frame of the display, and
    /// blurs what lies behind each frosted window again for each one. In one
    /// frosted window on a 60 Hz display a smooth spin took it 21% of the
    /// GPU, and these six frames a second 3%.
    static let spinSteps = 12
    static let spinPeriod: CFTimeInterval = 2
    /// A muted coral, calm enough to sit on many rows at once.
    private static let badgeColor = NSColor(srgbRed: 0.85, green: 0.50, blue: 0.45, alpha: 1)

    var indicator: AgentIndicator? {
        didSet {
            guard indicator != oldValue else { return }
            setAccessibilityLabel(label)
            toolTip = label
            update()
        }
    }

    var colors: WindowColors? {
        didSet { update() }
    }

    /// Made the first time it shows, since most rows never show it.
    private var badge: NSGlassEffectView?
    private let spinner = CALayer()
    private let track = CAShapeLayer()
    private let light = CAGradientLayer()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.image)

        let bounds = CGRect(x: 0, y: 0, width: Self.size, height: Self.size)
        let ring = CGPath(ellipseIn: bounds.insetBy(dx: Self.lineWidth / 2, dy: Self.lineWidth / 2), transform: nil)
        spinner.frame = bounds
        track.frame = bounds
        track.path = ring
        track.fillColor = nil
        track.lineWidth = Self.lineWidth
        // A light that fades out behind itself as it runs round the ring.
        light.frame = bounds
        light.type = .conic
        light.startPoint = CGPoint(x: 0.5, y: 0.5)
        light.endPoint = CGPoint(x: 0.5, y: 0)
        light.locations = [0.3, 1]
        let mask = CAShapeLayer()
        mask.frame = bounds
        mask.path = ring
        mask.fillColor = nil
        mask.strokeColor = NSColor.black.cgColor
        mask.lineWidth = Self.lineWidth
        light.mask = mask
        spinner.addSublayer(track)
        spinner.addSublayer(light)
        layer?.addSublayer(spinner)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.size),
            heightAnchor.constraint(equalToConstant: Self.size),
        ])
        ReduceMotion.shared.marks.add(self)
        update()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func makeBadge() -> NSGlassEffectView {
        if let badge { return badge }
        let badge = NSGlassEffectView()
        badge.cornerRadius = Self.badgeSize / 2
        // Glass this small has nothing behind it to bend, so on its own it
        // reads as a flat disc. The light across its top is what makes it a bead.
        let shine = CAGradientLayer()
        shine.frame = CGRect(x: 2, y: Self.badgeSize / 2 - 0.5, width: Self.badgeSize - 4, height: Self.badgeSize / 2 - 1)
        shine.cornerRadius = shine.frame.height / 2
        shine.colors = [NSColor.white.withAlphaComponent(0).cgColor, NSColor.white.withAlphaComponent(0.7).cgColor]
        let content = NSView(frame: CGRect(x: 0, y: 0, width: Self.badgeSize, height: Self.badgeSize))
        content.wantsLayer = true
        content.layer?.addSublayer(shine)
        badge.contentView = content
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.tintColor = Self.badgeColor
        addSubview(badge)
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: Self.badgeSize),
            badge.heightAnchor.constraint(equalToConstant: Self.badgeSize),
            badge.centerXAnchor.constraint(equalTo: centerXAnchor),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        self.badge = badge
        return badge
    }

    private var label: String? {
        switch indicator {
        case .working: "Working"
        case .waiting: "Waiting for input"
        case .done: "Finished"
        case nil: nil
        }
    }

    private func update() {
        let text = colors?.text ?? .labelColor
        if indicator?.wantsLook == true {
            makeBadge().isHidden = false
        } else {
            badge?.isHidden = true
        }
        spinner.isHidden = indicator != .working
        effectiveAppearance.performAsCurrentDrawingAppearance {
            track.strokeColor = text.withAlphaComponent(0.18).cgColor
            light.colors = [text.withAlphaComponent(0).cgColor, text.cgColor]
        }
        updateSpin()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        update()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateSpin()
    }

    override func viewDidHide() {
        super.viewDidHide()
        updateSpin()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateSpin()
    }

    var spin: CAAnimation? { light.animation(forKey: Self.spinKey) }
    var isSpinning: Bool { spin != nil }

    /// With reduced motion the ring shows with its light at rest. Hidden, it
    /// does not run at all.
    fileprivate func updateSpin() {
        let spins =
            indicator == .working && window != nil && !isHiddenOrHasHiddenAncestor
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard spins else {
            light.removeAnimation(forKey: Self.spinKey)
            return
        }
        guard spin == nil else { return }
        let spin = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        spin.values = (0..<Self.spinSteps).map { -2 * CGFloat.pi * CGFloat($0) / CGFloat(Self.spinSteps) }
        spin.calculationMode = .discrete
        spin.duration = Self.spinPeriod
        spin.repeatCount = .infinity
        // Every mark steps at the same moments, so many of them ask for no
        // more frames than one.
        let now = light.convertTime(CACurrentMediaTime(), from: nil)
        spin.beginTime = (now / Self.spinPeriod).rounded(.down) * Self.spinPeriod
        light.add(spin, forKey: Self.spinKey)
    }
}

/// One observer of the Reduce Motion setting for every mark. NSWorkspace
/// posts the notification on the main thread, which the marks need.
@MainActor
private final class ReduceMotion: NSObject {
    static let shared = ReduceMotion()
    let marks = NSHashTable<AgentMarkView>.weakObjects()

    override private init() {
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(changed), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    @objc private func changed() {
        marks.allObjects.forEach { $0.updateSpin() }
    }
}
