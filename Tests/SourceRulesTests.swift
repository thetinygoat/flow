import XCTest

/// Rules the code is held to, checked on every test run. Each exception names
/// the plan item that removes it, and is an exact count: the test fails when a
/// file breaks a rule more often than listed, and also when it breaks it less,
/// so the list can only shrink.
struct SourceRule {
    var name: String
    var folders: [String]
    var exempt: Set<String> = []
    var allowed: [String: Int] = [:]
    var violations: (String) -> [Int]

    static let all: [SourceRule] = [
        SourceRule(
            name: "Workspace/ and Agent/Shared/ use Foundation only",
            folders: ["Sources/Workspace", "Sources/Agent/Shared"],
            violations: lines(matching: #"^\s*(@preconcurrency\s+)?import\s+(AppKit|SwiftUI|GhosttyKit|Cocoa)\b"#)
        ),
        SourceRule(
            name: "MainActor.assumeIsolated",
            folders: ["Sources", "Tools"],
            // 4.1 leaves it in GhosttyRuntime.swift only.
            allowed: ["Sources/AppDelegate.swift": 6],
            violations: lines(matching: #"MainActor\.assumeIsolated"#)
        ),
        SourceRule(
            name: "Event monitors",
            folders: ["Sources", "Tools"],
            allowed: [
                "Sources/AppDelegate.swift": 1,
                "Sources/Ghostty/TerminalSurfaceView.swift": 1,
                // 2.7 takes the palette to 1.
                "Sources/UI/CommandPaletteView.swift": 2,
                "Sources/UI/SidebarViewController.swift": 1,
            ],
            violations: lines(matching: #"add(Local|Global)MonitorForEvents"#)
        ),
        SourceRule(
            name: "Private AppKit",
            folders: ["Sources", "Tools"],
            allowed: ["Sources/UI/WindowChrome.swift": 5],
            violations: lines(matching: #"NSSelectorFromString|setValue\(.*forKey:"#)
        ),
        SourceRule(
            name: "Process-wide state",
            folders: ["Sources", "Tools"],
            allowed: [
                "Sources/main.swift": 1,
                // 2.3 removes these.
                "Sources/Agent/AgentSocketListener.swift": 2,
            ],
            violations: lines(matching: #"(?<![\w.])(umask|setenv|chdir)\("#)
        ),
        SourceRule(
            name: "Reads that raise",
            folders: ["Sources"],
            // 2.4 removes these.
            allowed: ["Sources/Workspace/GitStatus.swift": 2],
            violations: lines(matching: #"readDataToEndOfFile\(|readData\(ofLength:"#)
        ),
        SourceRule(
            name: "Waiting in deinit",
            folders: ["Sources", "Tools"],
            // FileEvents waits for its own queue by design.
            allowed: ["Sources/Workspace/GitStatus.swift": 1],
            violations: syncInDeinit
        ),
        SourceRule(
            name: "Hand-fired change",
            folders: ["Sources"],
            exempt: ["Sources/Workspace/Workspace.swift"],
            // 3.3 removes these.
            allowed: ["Sources/UI/TerminalWindow.swift": 12],
            violations: lines(matching: #"\.notifyChanged\(\)"#)
        ),
        SourceRule(
            name: "Forced symbols",
            folders: ["Sources", "Tools"],
            // 7.2 removes these.
            allowed: [
                "Sources/UI/MainWindowController.swift": 1,
                "Sources/UI/PaneCardView.swift": 3,
                "Sources/UI/SidebarViewController.swift": 1,
                "Sources/UI/TabBarView.swift": 1,
            ],
            violations: lines(matching: #"NSImage\(systemSymbolName:[^)]*\)!"#)
        ),
        SourceRule(
            name: "Local paths in comments",
            folders: ["Sources", "Tools"],
            violations: comments(matching: #"\.\./|/Users/(?!me/)"#)
        ),
        SourceRule(
            name: "Files over 600 lines",
            folders: ["Sources", "Tools"],
            // 4.5 and 4.4 split the first two; the sidebar when next touched.
            allowed: [
                "Sources/AppDelegate.swift": 1,
                "Sources/Ghostty/TerminalSurfaceView.swift": 1,
                "Sources/UI/SidebarViewController.swift": 1,
            ],
            violations: longerThan(600)
        ),
    ]

    static func lines(matching pattern: String) -> (String) -> [Int] {
        let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
        return { source in
            numberedLines(source).filter { matches(regex, $0.text) }.map(\.number)
        }
    }

    static func comments(matching pattern: String) -> (String) -> [Int] {
        let regex = try? NSRegularExpression(pattern: pattern)
        return { source in
            numberedLines(source).compactMap { line in
                guard let comment = comment(in: line.text), matches(regex, comment) else { return nil }
                return line.number
            }
        }
    }

    static func longerThan(_ limit: Int) -> (String) -> [Int] {
        { source in
            let count = numberedLines(source).count
            return count > limit ? [limit + 1] : []
        }
    }

    static func syncInDeinit(_ source: String) -> [Int] {
        var found: [Int] = []
        var depth: Int?
        for line in numberedLines(source) {
            if depth == nil, line.text.range(of: #"^\s*(override\s+)?deinit\s*\{"#, options: .regularExpression) != nil {
                depth = 0
            }
            guard let current = depth else { continue }
            if line.text.range(of: #"\.sync\b"#, options: .regularExpression) != nil {
                found.append(line.number)
            }
            let opened = line.text.filter { $0 == "{" }.count
            let closed = line.text.filter { $0 == "}" }.count
            let next = current + opened - closed
            depth = next <= 0 ? nil : next
        }
        return found
    }

    private static func numberedLines(_ source: String) -> [(number: Int, text: String)] {
        var lines = source.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines.enumerated().map { ($0.offset + 1, $0.element) }
    }

    private static func matches(_ regex: NSRegularExpression?, _ text: String) -> Bool {
        guard let regex else { return true }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// The text after `//`, skipping the `//` of a URL scheme.
    private static func comment(in line: String) -> String? {
        var search = line.startIndex
        while let range = line.range(of: "//", range: search..<line.endIndex) {
            if range.lowerBound > line.startIndex, line[line.index(before: range.lowerBound)] == ":" {
                search = range.upperBound
                continue
            }
            return String(line[range.upperBound...])
        }
        return nil
    }
}

final class SourceRulesTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    private func sources(in folder: String) throws -> [(path: String, text: String)] {
        let base = Self.root.appendingPathComponent(folder)
        guard let enumerator = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { return [] }
        var files: [(String, String)] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let path = String(url.standardizedFileURL.path.dropFirst(Self.root.standardizedFileURL.path.count + 1))
            files.append((path, try String(contentsOf: url, encoding: .utf8)))
        }
        return files.sorted { $0.0 < $1.0 }
    }

    func testSourcesFollowTheRules() throws {
        for rule in SourceRule.all {
            var counts: [String: Int] = [:]
            for folder in rule.folders {
                for file in try sources(in: folder) where !rule.exempt.contains(file.path) {
                    let lines = rule.violations(file.text)
                    guard !lines.isEmpty else { continue }
                    counts[file.path, default: 0] += lines.count
                    if lines.count > rule.allowed[file.path, default: 0] {
                        for line in lines {
                            XCTFail("\(rule.name): \(file.path):\(line) breaks the rule")
                        }
                    }
                }
            }
            for (path, allowed) in rule.allowed where counts[path, default: 0] < allowed {
                XCTFail("\(rule.name): \(path) is allowed \(allowed) but has \(counts[path, default: 0]); lower its count in SourceRulesTests")
            }
        }
    }

    func testEveryFolderExists() {
        for folder in Set(SourceRule.all.flatMap(\.folders)) {
            var isDirectory: ObjCBool = false
            XCTAssertTrue(FileManager.default.fileExists(atPath: Self.root.appendingPathComponent(folder).path, isDirectory: &isDirectory), folder)
            XCTAssertTrue(isDirectory.boolValue, folder)
        }
    }

    private func rule(_ name: String) -> SourceRule {
        SourceRule.all.first { $0.name.hasPrefix(name) }!
    }

    private func assertCatches(_ name: String, _ source: String, lines expected: [Int], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(rule(name).violations(source), expected, name, file: file, line: line)
    }

    func testLayeringCatchesAppKit() {
        assertCatches("Workspace/", "import Foundation\nimport AppKit\n", lines: [2])
        assertCatches("Workspace/", "@preconcurrency import SwiftUI\n", lines: [1])
        assertCatches("Workspace/", "import Foundation\n// import AppKit\n", lines: [])
    }

    func testIsolationCatchesAssumeIsolated() {
        assertCatches("MainActor", "MainActor.assumeIsolated { go() }\n", lines: [1])
    }

    func testEventMonitorsAreCounted() {
        let source = """
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { $0 }
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { _ in }
            """
        assertCatches("Event monitors", source, lines: [1, 2])
    }

    func testPrivateAppKitIsCaught() {
        assertCatches("Private AppKit", "view.setValue(1, forKey: \"x\")\nlet s = NSSelectorFromString(\"y\")\n", lines: [1, 2])
    }

    func testProcessWideStateIsCaught() {
        assertCatches("Process-wide", "umask(0o077)\nsetenv(\"A\", \"b\", 1)\nchdir(\"/\")\nunsetenv(\"A\")\nfoo.chdir(x)\n", lines: [1, 2, 3])
    }

    func testRaisingReadsAreCaught() {
        assertCatches("Reads that raise", "let d = h.readDataToEndOfFile()\nlet c = h.readData(ofLength: 4)\n", lines: [1, 2])
    }

    func testWaitingInDeinitIsCaught() {
        let source = """
            func stop() {
                queue.sync { }
            }
            deinit {
                if ready {
                    queue.sync { cancel() }
                }
            }
            func later() { queue.sync { } }
            """
        assertCatches("Waiting in deinit", source, lines: [6])
    }

    func testHandFiredChangeIsCaught() {
        assertCatches("Hand-fired", "tab.focus(surface)\nstore.notifyChanged()\n", lines: [2])
    }

    func testForcedSymbolsAreCaught() {
        let source = """
            let i = NSImage(systemSymbolName: "x", accessibilityDescription: nil)!
            let j = NSImage(systemSymbolName: "x", accessibilityDescription: nil)
            """
        assertCatches("Forced symbols", source, lines: [1])
    }

    func testLocalPathsInCommentsAreCaught() {
        let source = """
            // Builds libghostty from ../ghostty
            let url = "https://example.com/a" // see /Users/sam/notes
            /// "/Users/me/Code" becomes "~/Code".
            let path = "../x"
            """
        assertCatches("Local paths", source, lines: [1, 2])
    }

    func testLongFilesAreCaught() {
        assertCatches("Files over", String(repeating: "x\n", count: 601), lines: [601])
        assertCatches("Files over", String(repeating: "x\n", count: 600), lines: [])
    }
}
