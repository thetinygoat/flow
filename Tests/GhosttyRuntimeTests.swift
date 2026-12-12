import AppKit
import XCTest

@MainActor
final class GhosttyRuntimeTests: XCTestCase {
    private var directory: URL!
    private var appearance: NSAppearance?

    override func setUpWithError() throws {
        appearance = NSApplication.shared.appearance
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        NSApplication.shared.appearance = appearance
        try FileManager.default.removeItem(at: directory)
    }

    private func themePair() throws -> String {
        let light = directory.appendingPathComponent("light")
        let dark = directory.appendingPathComponent("dark")
        try "background = #ffffff\n".write(to: light, atomically: true, encoding: .utf8)
        try "background = #000000\n".write(to: dark, atomically: true, encoding: .utf8)
        return "theme = light:\(light.path),dark:\(dark.path)\n"
    }

    func testALaunchInDarkModeTakesTheDarkThemesColors() throws {
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        let runtime = try TestGhostty.runtime(config: themePair())
        XCTAssertTrue(runtime.isDark)
        XCTAssertEqual(runtime.config.windowAppearance?.name, .darkAqua)
    }

    func testTheThemeFollowsTheAppearanceOnceRunning() throws {
        NSApplication.shared.appearance = NSAppearance(named: .aqua)
        let runtime = try TestGhostty.runtime(config: themePair())
        XCTAssertEqual(runtime.config.windowAppearance?.name, .aqua)
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        XCTAssertEqual(runtime.config.windowAppearance?.name, .darkAqua)
        NSApplication.shared.appearance = NSAppearance(named: .aqua)
        XCTAssertEqual(runtime.config.windowAppearance?.name, .aqua)
    }
}
