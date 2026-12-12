import AppKit

/// The one mark for what the agents in a group of terminals are doing: a
/// spinner while they work, and a badge once one of them wants a look.
final class AgentMarkView: NSView {
    static let size: CGFloat = 14
    private static let badgeSize: CGFloat = 11
    private static let lineWidth: CGFloat = 2
    private static let spinKey = "spin"
    /// A muted blue-green, calm enough to sit on many rows at once.
    private static let badgeColor = NSColor(srgbRed: 0.29, green: 0.58, blue: 0.68, alpha: 1)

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

    private let badge = NSGlassEffectView()
    private let spinner = CALayer()
    private let track = CAShapeLayer()
    private let light = CAGradientLayer()
    private var motionObserver: Any?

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
        addSubview(badge)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.size),
            heightAnchor.constraint(equalToConstant: Self.size),
            badge.widthAnchor.constraint(equalToConstant: Self.badgeSize),
            badge.heightAnchor.constraint(equalToConstant: Self.badgeSize),
            badge.centerXAnchor.constraint(equalTo: centerXAnchor),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        motionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.updateSpin()
        }
        update()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        motionObserver.map(NSWorkspace.shared.notificationCenter.removeObserver)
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
        badge.isHidden = indicator?.wantsLook != true
        badge.tintColor = Self.badgeColor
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

    /// With reduced motion the ring shows with its light at rest.
    private func updateSpin() {
        let spins = indicator == .working && window != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard spins else {
            light.removeAnimation(forKey: Self.spinKey)
            return
        }
        guard light.animation(forKey: Self.spinKey) == nil else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = -2 * CGFloat.pi
        spin.duration = 1
        spin.repeatCount = .infinity
        light.add(spin, forKey: Self.spinKey)
    }
}
