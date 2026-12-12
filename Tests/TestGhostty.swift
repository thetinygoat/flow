import AppKit
import GhosttyKit
import XCTest

enum TestGhostty {
    static let initialized: Bool = ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS

    /// A runtime reading an empty config, for views that need terminals but
    /// never start them.
    @MainActor
    static func runtime(config text: String = "") throws -> GhosttyRuntime {
        _ = NSApplication.shared
        XCTAssertTrue(initialized)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = directory.appendingPathComponent("config")
        try ("shell-integration = none\n" + text).write(to: config, atomically: true, encoding: .utf8)
        return try GhosttyRuntime(configFile: config)
    }
}
