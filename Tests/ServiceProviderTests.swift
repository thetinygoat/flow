import AppKit
import XCTest

@MainActor
final class ServiceProviderTests: XCTestCase {
    private var existing: String!

    override func setUpWithError() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data().write(to: directory.appendingPathComponent("README.md"))
        existing = directory.path
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(atPath: existing)
    }

    func testFoldersOpenAsThemselves() {
        let urls = [URL(fileURLWithPath: "/tmp/project", isDirectory: true)]
        XCTAssertEqual(ServiceProvider.directories(for: urls), ["/tmp/project/"])
    }

    func testFilesOpenTheirFolder() {
        let urls = [URL(fileURLWithPath: "/tmp/project/README.md", isDirectory: false)]
        XCTAssertEqual(ServiceProvider.directories(for: urls), ["/tmp/project/"])
    }

    func testDuplicatesOpenOnce() {
        let urls = [
            URL(fileURLWithPath: "/tmp/project/a.txt", isDirectory: false),
            URL(fileURLWithPath: "/tmp/project/b.txt", isDirectory: false),
            URL(fileURLWithPath: "/tmp/other", isDirectory: true),
        ]
        XCTAssertEqual(ServiceProvider.directories(for: urls), ["/tmp/project/", "/tmp/other/"])
    }

    private func opened(_ write: (NSPasteboard) -> Void) -> (directories: [String], error: String?) {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        write(pasteboard)
        var directories: [String] = []
        let provider = ServiceProvider { directory, _ in directories.append(directory) }
        var error: NSString = ""
        provider.openWorkspace(pasteboard, userData: nil, error: &error)
        return (directories, error.length == 0 ? nil : error as String)
    }

    func testAPathSelectedAsTextOpensIt() {
        let result = opened { $0.setString(self.existing + "/README.md", forType: .string) }
        XCTAssertEqual(result.directories, [existing + "/"])
        XCTAssertNil(result.error)
    }

    func testAHomePathSelectedAsTextOpensIt() {
        let result = opened { $0.setString(" ~/\n", forType: .string) }
        XCTAssertEqual(result.directories, [NSHomeDirectory() + "/"])
    }

    func testAPathToNothingOpensNothing() {
        let result = opened { $0.setString(self.existing + "/missing/README.md", forType: .string) }
        XCTAssertEqual(result.directories, [])
        XCTAssertNotNil(result.error)
    }

    func testAWebLinkOpensNothing() {
        let result = opened { $0.setString("https://example.com/docs/page", forType: .string) }
        XCTAssertEqual(result.directories, [])
        XCTAssertNotNil(result.error)
    }

    func testSelectedFilesOpenTheirFolder() {
        let result = opened { $0.writeObjects([URL(fileURLWithPath: "/tmp/project/a.txt", isDirectory: false) as NSURL]) }
        XCTAssertEqual(result.directories, ["/tmp/project/"])
    }
}
