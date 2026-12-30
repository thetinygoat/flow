import AppKit

/// The frosted backing of a Flow window: the system's own window material,
/// blurring what is behind the window, with the theme's background laid over
/// it at a fixed strength. It shows wherever the views above it draw nothing,
/// such as the title bar and the gaps around terminals.
///
/// Add it as the backmost subview of the window's content. While it is in a
/// window it sets that window's background colour and opacity, and puts them
/// back when it leaves.
///
/// The blur is AppKit's. Nothing here filters or samples pixels, and neither
/// the blur nor the strength of the tint is a setting.
@MainActor
final class WindowMaterial: NSView {
  /// The theme's background colour. Its own alpha is ignored.
  var color: NSColor {
    didSet { if color != oldValue { apply() } }
  }

  /// How much of the theme's background covers the material.
  private static let tintOpacity: CGFloat = 0.8

  /// Almost clear rather than clear, so the window still has a background for
  /// its shadow and for clicks where no view draws.
  private static let clear = NSColor(white: 0, alpha: 0.001)

  private let material = NSVisualEffectView()
  private let tint = NSView()
  /// The window's own background and opacity, to put back on leaving it. The
  /// window owns this view, so the view keeps no reference to the window.
  private var original: (color: NSColor?, opaque: Bool)?

  init(color: NSColor) {
    self.color = color
    super.init(frame: .zero)
    autoresizingMask = [.width, .height]
    wantsLayer = true

    // The material a window is made of, taken from behind the window. It
    // follows the window: AppKit dulls it when the window is not active.
    material.material = .windowBackground
    material.blendingMode = .behindWindow
    material.state = .followsWindowActiveState
    tint.wantsLayer = true
    for view in [material, tint] {
      view.frame = bounds
      view.autoresizingMask = [.width, .height]
      addSubview(view)
    }
    apply()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// Dark or light AppKit drawing for a theme colour, whatever the system is
  /// set to. The material is drawn with it, and a window can use it so its
  /// controls match the theme.
  static func appearance(for color: NSColor) -> NSAppearance {
    let dark = luminance(color) < 0.179
    return NSAppearance(named: dark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()
  }

  /// Relative luminance in sRGB, from 0 for black to 1 for white. Black and
  /// white text contrast equally with a colour at about 0.179.
  static func luminance(_ color: NSColor) -> CGFloat {
    guard let color = color.usingColorSpace(.sRGB) else { return 0 }
    func linear(_ value: CGFloat) -> CGFloat {
      value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
      + 0.0722 * linear(color.blueComponent)
  }

  // A backing takes no clicks. They belong to the views above it.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    // Still the window being left.
    guard let original, let window, window !== newWindow else { return }
    window.backgroundColor = original.color
    window.isOpaque = original.opaque
    window.invalidateShadow()
    self.original = nil
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    apply()
  }

  private func apply() {
    material.appearance = Self.appearance(for: color)
    tint.layer?.backgroundColor = color.withAlphaComponent(Self.tintOpacity).cgColor

    guard let window else { return }
    if original == nil {
      original = (window.backgroundColor, window.isOpaque)
    }
    window.backgroundColor = Self.clear
    window.isOpaque = false
    // The shadow follows the window's shape, which opacity changes.
    window.invalidateShadow()
  }
}
