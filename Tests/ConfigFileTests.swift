import XCTest

final class ConfigFileTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func file(_ name: String, _ contents: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testImportsEveryFileWithSettingsInOrder() throws {
        let xdg = try file("xdg/config", "font-size = 14\n")
        let appSupport = try file("appsupport/config", "theme = Catppuccin Mocha\n")
        let imported = ConfigFile.imported(from: [xdg, appSupport])
        XCTAssertEqual(ConfigDocument(imported).values(for: "font-size"), ["14"])
        XCTAssertLessThan(try XCTUnwrap(imported.range(of: "font-size")).lowerBound, try XCTUnwrap(imported.range(of: "theme")).lowerBound)
    }

    func testSkipsCommentOnlyTemplateAndMissingFiles() throws {
        let template = try file("template", "# This is the configuration file for Ghostty.\n#\n# font-size = 13\n\n")
        let missing = directory.appendingPathComponent("missing")
        XCTAssertEqual(ConfigFile.imported(from: [template, missing]), "")
    }

    func testMakesRelativeIncludesAbsolute() throws {
        let ghostty = try file("ghostty/config", "config-file = ?keys\nconfig-file = /etc/theme\nconfig-file = ~/colors\nconfig-file = ?\"more\"\n")
        let includes = ConfigDocument(ConfigFile.imported(from: [ghostty])).values(for: "config-file")
        XCTAssertEqual(
            includes,
            [
                "?" + directory.appendingPathComponent("ghostty/keys").path, "/etc/theme", "~/colors",
                "?" + directory.appendingPathComponent("ghostty/more").path,
            ])
    }

    func testMakesOtherRelativePathsAbsolute() throws {
        let ghostty = try file("ghostty/config", "custom-shader = shaders/crt.glsl\nbackground-image = /pictures/sky.png\nbell-audio-path = ?ding.wav\n")
        let document = ConfigDocument(ConfigFile.imported(from: [ghostty]))
        XCTAssertEqual(document["custom-shader"], directory.appendingPathComponent("ghostty/shaders/crt.glsl").path)
        XCTAssertEqual(document["background-image"], "/pictures/sky.png")
        XCTAssertEqual(document["bell-audio-path"], "?" + directory.appendingPathComponent("ghostty/ding.wav").path)
    }

    func testDropsAByteOrderMarkSoTheFirstSettingSurvives() throws {
        let ghostty = try file("bom", "\u{FEFF}font-size = 14\n")
        let imported = ConfigFile.imported(from: [ghostty])
        XCTAssertFalse(imported.contains("\u{FEFF}"))
        XCTAssertEqual(ConfigDocument(imported)["font-size"], "14")
    }

    func testImportsAFileThatIsNotUTF8() throws {
        let ghostty = directory.appendingPathComponent("latin1")
        try Data("# caf\u{E9}\nfont-size = 14\n".data(using: .isoLatin1)!).write(to: ghostty)
        XCTAssertEqual(ConfigDocument(ConfigFile.imported(from: [ghostty]))["font-size"], "14")
    }

    func testLibghosttyGetsAFileWithoutFlowsOptionsAsItIs() throws {
        let config = try file("flow/config", "font-size = 14\n")
        var loaded: [URL] = []
        ConfigFile.withGhosttyFile(for: config, flowKeys: ["agent-sound"]) { loaded.append($0) }
        XCTAssertEqual(loaded, [config])
    }

    func testLibghosttyGetsACopyWithoutFlowsOptions() throws {
        let config = try file("flow/config", "agent-sound = Ping\nconfig-file = keys\nfont-size = 14\n")
        var text: String?
        let copy = try XCTUnwrap(
            ConfigFile.withGhosttyFile(for: config, flowKeys: ["agent-sound"]) { text = try? String(contentsOf: $0, encoding: .utf8) })
        XCTAssertEqual(copy.original, config)
        XCTAssertTrue(
            try XCTUnwrap(text).hasPrefix("\nconfig-file = \(directory.appendingPathComponent("flow/keys").path)\nfont-size = 14\n"),
            "the option's line blank, a relative include anchored")
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.copy.path), "only kept while libghostty reads it")
    }

    func testEachReadGetsItsOwnCopy() throws {
        let config = try file("flow/config", "agent-sound = Ping\n")
        var read: [URL] = []
        let first = ConfigFile.withGhosttyFile(for: config, flowKeys: ["agent-sound"]) { read.append($0) }
        let second = ConfigFile.withGhosttyFile(for: config, flowKeys: ["agent-sound"]) { read.append($0) }
        XCTAssertEqual(read.count, 2)
        XCTAssertNotEqual(read[0], read[1], "two Flows reading one config never share a copy")
        XCTAssertEqual([first?.copy, second?.copy], read)
        XCTAssertFalse(read.contains { FileManager.default.fileExists(atPath: $0.path) })
    }

    func testAConfigAtALongPathKeepsFlowsOptionsFromLibghostty() throws {
        XCTAssertTrue(TestGhostty.initialized)
        let deep = (0..<3).map { _ in String(repeating: "d", count: 100) }.joined(separator: "/")
        let config = try file("\(deep)/config", "agent-finished-sound = Glass\nfont-size = 14\n")
        XCTAssertGreaterThan(config.path.count, 300)
        let loaded = try GhosttyConfig(file: config)
        XCTAssertEqual(loaded.diagnostics.filter { $0.contains("agent-finished-sound") }, [])
    }

    func testAMessageAboutTheCopyNamesTheOriginalAndItsLine() throws {
        XCTAssertTrue(TestGhostty.initialized)
        let lines = ["agent-finished-sound = Glass", "", "", "", "", "", "font-size = big"]
        let config = try file("flow/config", lines.joined(separator: "\n") + "\n")
        let loaded = try GhosttyConfig(file: config)
        let message = try XCTUnwrap(loaded.diagnostics.first { $0.contains("font-size") })
        XCTAssertTrue(message.hasPrefix("\(config.path):7:"), message)
    }

    func testAKeyReboundToSomethingElseIsNotUnbound() throws {
        let config = try file("flow/config", "keybind = super+p=toggle_workspace_palette\nkeybind = super+key_p=new_tab\n")
        var text = ""
        ConfigFile.withGhosttyFile(for: config) { text = (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }
        XCTAssertTrue(text.contains("keybind = super+key_p=new_tab"))
        XCTAssertFalse(text.contains("super+p=unbind"), text)
        XCTAssertFalse(text.contains("super+key_p=unbind"), text)
    }

    func testASequenceStartingWithAFlowKeyIsLeftAlone() throws {
        let config = try file("flow/config", "agent-finished-sound = Glass\nkeybind = super+p>n=new_tab\n")
        var text = ""
        ConfigFile.withGhosttyFile(for: config) { text = (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }
        XCTAssertTrue(text.contains("keybind = super+p>n=new_tab"))
        XCTAssertFalse(text.contains("super+p=unbind"), text)
    }

    func testAChainGoesWithTheFlowBindingBeforeIt() throws {
        let lines = ["keybind = super+n=new_window", "keybind = super+o=toggle_workspace_palette", "keybind = chain=goto_split:right"]
        let config = try file("flow/config", lines.joined(separator: "\n") + "\n")
        var text = ""
        ConfigFile.withGhosttyFile(for: config) { text = (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }
        XCTAssertEqual(Array(text.components(separatedBy: "\n").prefix(3)), ["keybind = super+n=new_window", "", ""])
    }

    func testAMessageFromALongPathNamesTheOriginalAndItsLine() throws {
        XCTAssertTrue(TestGhostty.initialized)
        let deep = (0..<3).map { _ in String(repeating: "e", count: 100) }.joined(separator: "/")
        let lines = ["keybind = super+o=toggle_workspace_palette", "agent-finished-sound = Glass", "", "", "", "", "font-size = big"]
        let config = try file("\(deep)/config", lines.joined(separator: "\n") + "\n")
        let message = try XCTUnwrap(try GhosttyConfig(file: config).diagnostics.first { $0.contains("font-size") })
        XCTAssertTrue(message.hasPrefix("\(config.path):7:"), message)
    }

    func testAFlowKeyIsUnboundUnderBothSpellingsAndTheLinesKeepTheirPlaces() throws {
        let config = try file("flow/config", "font-size = 14\nkeybind = super+o=toggle_workspace_palette\nfont-family = Menlo\n")
        var text = ""
        ConfigFile.withGhosttyFile(for: config) { text = (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }
        let lines = text.components(separatedBy: "\n")
        XCTAssertEqual(Array(lines.prefix(3)), ["font-size = 14", "", "font-family = Menlo"])
        XCTAssertTrue(lines.contains("keybind = super+o=unbind"), text)
        XCTAssertTrue(lines.contains("keybind = super+key_o=unbind"), text)
        XCTAssertFalse(lines.contains("keybind = super+p=unbind"), "⌘P is no longer the palette's")
    }

    func testRefusesToReplaceALinkLoop() throws {
        let a = directory.appendingPathComponent("a"), b = directory.appendingPathComponent("b")
        try FileManager.default.createSymbolicLink(atPath: a.path, withDestinationPath: "b")
        try FileManager.default.createSymbolicLink(atPath: b.path, withDestinationPath: "a")
        XCTAssertThrowsError(try ConfigFile.write("x", to: a))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: a.path), "b")
    }

    func testCreatesConfigOnceFromGhosttySettings() throws {
        let ghostty = try file("ghostty/config", "font-size = 14\n")
        let flow = directory.appendingPathComponent("flow/config")
        try ConfigFile.create(at: flow, importing: [ghostty])
        XCTAssertEqual(ConfigDocument(try String(contentsOf: flow, encoding: .utf8))["font-size"], "14")

        try "font-size = 20\n".write(to: ghostty, atomically: true, encoding: .utf8)
        try ConfigFile.create(at: flow, importing: [ghostty])
        XCTAssertEqual(ConfigDocument(try String(contentsOf: flow, encoding: .utf8))["font-size"], "14")
    }

    func testCreatesConfigThroughALinkWhoseTargetIsMissing() throws {
        let target = directory.appendingPathComponent("dotfiles/flow/config")
        let link = directory.appendingPathComponent("flow/config")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../dotfiles/flow/config")
        try ConfigFile.create(at: link, importing: [])
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "../dotfiles/flow/config")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), ConfigFile.header)
    }

    func testCopiesAConfigAsItIs() throws {
        let text = ConfigFile.header + "font-size = 14\n# a note\ntheme = Ayu\n"
        let original = try file("flow/config", text)
        let copy = directory.appendingPathComponent("flow-debug/config")
        try ConfigFile.copy(original, to: copy)
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), text)
    }

    func testCopyKeepsRelativeIncludesPointingAtTheSameFiles() throws {
        let original = try file("flow/config", "config-file = themes/dark\n")
        let copy = directory.appendingPathComponent("flow-debug/config")
        try ConfigFile.copy(original, to: copy)
        let include = try XCTUnwrap(ConfigDocument(try String(contentsOf: copy, encoding: .utf8)).values(for: "config-file").first)
        XCTAssertEqual(
            ConfigPath(include)?.resolved(from: copy.deletingLastPathComponent()).standardizedFileURL,
            directory.appendingPathComponent("flow/themes/dark").standardizedFileURL)
    }

    func testCopiesOnlyOnce() throws {
        let original = try file("flow/config", "font-size = 14\n")
        let copy = directory.appendingPathComponent("flow-debug/config")
        try ConfigFile.copy(original, to: copy)
        try "font-size = 20\n".write(to: original, atomically: true, encoding: .utf8)
        try ConfigFile.copy(original, to: copy)
        XCTAssertEqual(ConfigDocument(try String(contentsOf: copy, encoding: .utf8))["font-size"], "14")
    }

    func testCopyOfAMissingConfigIsTheHeader() throws {
        let copy = directory.appendingPathComponent("flow-debug/config")
        try ConfigFile.copy(directory.appendingPathComponent("flow/config"), to: copy)
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), ConfigFile.header)
    }

    func testCreatesConfigWithOnlyTheHeaderWithoutGhosttySettings() throws {
        let flow = directory.appendingPathComponent("flow/config")
        try ConfigFile.create(at: flow, importing: [directory.appendingPathComponent("missing")])
        XCTAssertEqual(try String(contentsOf: flow, encoding: .utf8), ConfigFile.header)
    }
}
