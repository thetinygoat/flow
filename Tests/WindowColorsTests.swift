import AppKit
import XCTest

final class WindowColorsTests: XCTestCase {
    func testTheCanvasIsTheTerminalBackgroundSeenThroughFrost() throws {
        let background = NSColor(srgbRed: 0.05, green: 0.06, blue: 0.08, alpha: 1)
        let colors = WindowColors(background: background, foreground: .white, opacity: 1)
        let canvas = try XCTUnwrap(colors.canvas.usingColorSpace(.sRGB))
        XCTAssertEqual(canvas.redComponent, 0.05, accuracy: 0.001)
        XCTAssertEqual(canvas.blueComponent, 0.08, accuracy: 0.001)
        XCTAssertLessThan(canvas.alphaComponent, 1)
    }

    func testTheTerminalsOpacityLeavesTheCanvasAlone() {
        let opaque = WindowColors(background: .black, foreground: .white, opacity: 1)
        let translucent = WindowColors(background: .black, foreground: .white, opacity: 0.8)
        XCTAssertEqual(opaque.canvas.alphaComponent, translucent.canvas.alphaComponent)
    }

    /// Near-black, mid-tone dark (Solarized Dark), mid-tone light (Solarized
    /// Light) and near-white backgrounds, with each theme's own foreground.
    static let themes: [(background: NSColor, foreground: NSColor)] = [
        (rgb(0x0b0e14), rgb(0xbfbdb6)),
        (rgb(0x002b36), rgb(0x839496)),
        (rgb(0xfdf6e3), rgb(0x657b83)),
        (rgb(0xffffff), rgb(0x1f2328)),
    ]

    static func rgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }

    func testTextStaysReadableOnEveryBackground() {
        for theme in Self.themes {
            let colors = WindowColors(background: theme.background, foreground: theme.foreground, opacity: 1)
            XCTAssertGreaterThanOrEqual(colors.text.contrast(with: theme.background), 4.5)
            XCTAssertGreaterThanOrEqual(colors.secondaryText.contrast(with: theme.background), 3)
            XCTAssertLessThan(colors.secondaryText.contrast(with: theme.background), colors.text.contrast(with: theme.background))
        }
    }

    func testTextThatIsAlreadyReadableKeepsTheThemesColour() throws {
        let foreground = Self.rgb(0xbfbdb6)
        let colors = WindowColors(background: Self.rgb(0x0b0e14), foreground: foreground, opacity: 1)
        let text = try XCTUnwrap(colors.text.usingColorSpace(.sRGB))
        XCTAssertEqual(text.redComponent, foreground.redComponent, accuracy: 0.001)
    }

    func testCardBordersStandOutOnEveryBackgroundAndMoreSoWhenFocused() {
        for theme in Self.themes {
            let colors = WindowColors(background: theme.background, foreground: theme.foreground, opacity: 1)
            let border = colors.border.contrast(with: theme.background)
            let focused = colors.focusedBorder.contrast(with: theme.background)
            XCTAssertGreaterThanOrEqual(border, 1.15)
            XCTAssertLessThan(border, 1.3)
            XCTAssertGreaterThan(focused, border)
            XCTAssertLessThan(focused / border, 1.15)
        }
    }

    func testTheSelectedRowIsASubtleStepOnEveryDarkBackground() {
        for theme in Self.themes where !theme.background.isLight {
            let colors = WindowColors(background: theme.background, foreground: theme.foreground, opacity: 1)
            let step = colors.selection.withAlphaComponent(1).contrast(with: theme.background)
            XCTAssertGreaterThanOrEqual(step, 1.2)
            XCTAssertLessThan(step, 1.35)
        }
    }

    func testTheWindowAndItsColoursAgreeOnAMidGreyBackground() throws {
        XCTAssertTrue(TestGhostty.initialized)
        for grey in [0x777777, 0x808080, 0x999999] {
            let background = Self.rgb(grey)
            let colors = WindowColors(background: background, foreground: Self.rgb(0x000000), opacity: 1)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try String(format: "background = #%06x\n", grey).write(to: file, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: file) }
            let appearance = try GhosttyConfig(file: file).windowAppearance?.name
            XCTAssertEqual(appearance == .aqua, colors.selectionCastsShadow, String(format: "#%06x", grey))
        }
    }

    func testAccentIsTheFirstVividColourClearOfTheBackground() {
        let black = Self.rgb(0x000000)
        func accent(_ colors: [Int], on background: NSColor = black) -> NSColor {
            WindowColors(background: background, foreground: .white, accents: colors.map(Self.rgb), opacity: 1).accent
        }
        XCTAssertEqual(accent([0x53bdfa, 0x73d0ff]), Self.rgb(0x53bdfa), "readable as it is")
        XCTAssertEqual(accent([0x0000ee, 0x5c5cff]), Self.rgb(0x5c5cff), "the plain blue is too dark to see")
        XCTAssertEqual(accent([0x888888, 0x999999, 0x2aa198]), Self.rgb(0x2aa198), "a grey blue is no accent")

        let dark = accent([0x0000aa])
        XCTAssertGreaterThanOrEqual(dark.contrast(with: black), 3)
        let rgb = dark.usingColorSpace(.sRGB)!
        XCTAssertGreaterThan(rgb.blueComponent, rgb.redComponent + 0.2, "lightened, and still blue")

        XCTAssertEqual(
            accent([0x888888, 0xaaaaaa]), WindowColors(background: black, foreground: .white, opacity: 1).text,
            "a theme without colours")
    }
}
