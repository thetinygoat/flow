import AppKit
import XCTest

@MainActor
final class WindowMaterialTests: XCTestCase {
  private let dark = NSColor(srgbRed: 0.11, green: 0.125, blue: 0.12, alpha: 1)
  private let light = NSColor(srgbRed: 0.98, green: 0.97, blue: 0.95, alpha: 1)

  private func window() -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
      styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    return window
  }

  /// Red, green and blue in thousandths, so a comparison ignores float noise.
  private func thousandths(_ color: CGColor) throws -> [CGFloat] {
    try XCTUnwrap(color.components).dropLast().map { ($0 * 1000).rounded() }
  }

  private func parts(_ backing: WindowMaterial) throws -> (NSVisualEffectView, NSView) {
    XCTAssertEqual(backing.subviews.count, 2)
    return (try XCTUnwrap(backing.subviews.first as? NSVisualEffectView), backing.subviews[1])
  }

  func testUsesTheSystemWindowMaterialFromBehindTheWindow() throws {
    let (material, tint) = try parts(WindowMaterial(color: dark))
    XCTAssertEqual(material.material, .windowBackground)
    XCTAssertEqual(material.blendingMode, .behindWindow)
    // AppKit, not Flow, draws the inactive look.
    XCTAssertEqual(material.state, .followsWindowActiveState)
    XCTAssertFalse(material.isHidden)
    XCTAssertNil(material.maskImage)
    XCTAssertFalse(tint is NSVisualEffectView)
    XCTAssertTrue(tint.subviews.isEmpty)
  }

  func testTintIsTheThemeColourAtAFixedStrength() throws {
    let backing = WindowMaterial(color: dark)
    let (_, tint) = try parts(backing)
    let first = try XCTUnwrap(tint.layer?.backgroundColor)
    XCTAssertEqual(try thousandths(first), [110, 125, 120])
    XCTAssertGreaterThan(first.alpha, 0.5)
    XCTAssertLessThan(first.alpha, 1)

    // The colour's own alpha doesn't change how much material shows.
    backing.color = light.withAlphaComponent(0.2)
    let second = try XCTUnwrap(tint.layer?.backgroundColor)
    XCTAssertEqual(second.alpha, first.alpha)
    XCTAssertEqual(try thousandths(second), [980, 970, 950])
  }

  func testMaterialIsDrawnForTheThemeNotTheSystem() throws {
    let backing = WindowMaterial(color: dark)
    let (material, _) = try parts(backing)
    XCTAssertEqual(material.appearance?.name, .darkAqua)
    backing.color = light
    XCTAssertEqual(material.appearance?.name, .aqua)

    XCTAssertEqual(WindowMaterial.appearance(for: .black).name, .darkAqua)
    XCTAssertEqual(WindowMaterial.appearance(for: .white).name, .aqua)
    XCTAssertEqual(WindowMaterial.luminance(.black), 0, accuracy: 0.001)
    XCTAssertEqual(WindowMaterial.luminance(.white), 1, accuracy: 0.001)
    // Mid grey reads as light: black text is the more legible on it.
    let grey = NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1)
    XCTAssertEqual(WindowMaterial.luminance(grey), 0.214, accuracy: 0.001)
    XCTAssertEqual(WindowMaterial.appearance(for: grey).name, .aqua)
  }

  func testMakesItsWindowSeeThroughAndRestoresItOnLeaving() throws {
    let window = window()
    defer { window.close() }
    let content = try XCTUnwrap(window.contentView)
    let before = try XCTUnwrap(window.backgroundColor)
    XCTAssertTrue(window.isOpaque)

    let backing = WindowMaterial(color: dark)
    backing.frame = content.bounds
    content.addSubview(backing, positioned: .below, relativeTo: nil)
    XCTAssertFalse(window.isOpaque)
    let background = try XCTUnwrap(window.backgroundColor?.usingColorSpace(.sRGB))
    XCTAssertGreaterThan(background.alphaComponent, 0)
    XCTAssertLessThan(background.alphaComponent, 0.01)
    // The window as a whole is never faded.
    XCTAssertEqual(window.alphaValue, 1)

    // A theme change keeps the window's own state.
    backing.color = light
    XCTAssertFalse(window.isOpaque)

    backing.removeFromSuperview()
    XCTAssertTrue(window.isOpaque)
    XCTAssertEqual(window.backgroundColor, before)
  }

  func testMovingToAnotherWindowRestoresTheFirst() throws {
    let (first, second) = (window(), window())
    defer {
      first.close()
      second.close()
    }
    let backing = WindowMaterial(color: dark)
    try XCTUnwrap(first.contentView).addSubview(backing)
    XCTAssertFalse(first.isOpaque)
    try XCTUnwrap(second.contentView).addSubview(backing)
    XCTAssertTrue(first.isOpaque)
    XCTAssertFalse(second.isOpaque)
  }

  func testWindowAndBackingDoNotKeepEachOtherAlive() throws {
    weak var released: NSWindow?
    weak var backing: WindowMaterial?
    try autoreleasepool {
      let window = window()
      let view = WindowMaterial(color: dark)
      try XCTUnwrap(window.contentView).addSubview(view)
      (released, backing) = (window, view)
      window.close()
    }
    XCTAssertNil(released)
    XCTAssertNil(backing)
  }

  func testFillsItsContainerAndTakesNoClicks() throws {
    let window = window()
    defer { window.close() }
    let content = try XCTUnwrap(window.contentView)
    let backing = WindowMaterial(color: dark)
    backing.frame = content.bounds
    let above = NSView(frame: NSRect(x: 10, y: 10, width: 50, height: 50))
    content.addSubview(above)
    content.addSubview(backing, positioned: .below, relativeTo: nil)
    XCTAssertTrue(content.subviews.first === backing)

    window.setContentSize(NSSize(width: 640, height: 480))
    XCTAssertEqual(backing.frame, content.bounds)
    for part in backing.subviews { XCTAssertEqual(part.frame, backing.bounds) }

    XCTAssertNil(backing.hitTest(NSPoint(x: 200, y: 200)))
    XCTAssertTrue(content.hitTest(NSPoint(x: 20, y: 20)) === above)
    XCTAssertTrue(content.hitTest(NSPoint(x: 200, y: 200)) === content)
  }
}
