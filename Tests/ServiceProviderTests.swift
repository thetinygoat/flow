import AppKit
import XCTest

final class ServiceProviderTests: XCTestCase {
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
        let result = opened { $0.setString("/tmp/project/README.md", forType: .string) }
        XCTAssertEqual(result.directories, ["/tmp/project/"])
        XCTAssertNil(result.error)
    }

    func testAHomePathSelectedAsTextOpensIt() {
        let result = opened { $0.setString(" ~/project/\n", forType: .string) }
        XCTAssertEqual(result.directories, [NSHomeDirectory() + "/project/"])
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
