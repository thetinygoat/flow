import AppKit

/// Finder's "New Flow Workspace Here" and "New Flow Window Here" services.
/// A selected file opens its folder.
@MainActor
final class ServiceProvider: NSObject {
    private let open: (_ directory: String, _ newWindow: Bool) -> Void

    init(open: @escaping (_ directory: String, _ newWindow: Bool) -> Void) {
        self.open = open
    }

    @objc func openWorkspace(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        open(from: pasteboard, newWindow: false, error: error)
    }

    @objc func openWindow(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        open(from: pasteboard, newWindow: true, error: error)
    }

    private func open(from pasteboard: NSPasteboard, newWindow: Bool, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let urls = files.isEmpty ? pasteboard.string(forType: .string).flatMap(Self.fileURL(fromText:)).map { [$0] } ?? [] : files
        guard !urls.isEmpty else {
            error.pointee = "No folder was selected."
            return
        }
        for directory in Self.directories(for: urls) {
            open(directory, newWindow)
        }
    }

    /// A path selected as text, such as one in a document or a terminal.
    /// Only an absolute or `~` path to something that exists counts, since
    /// there is no folder to resolve a relative one against.
    static func fileURL(fromText text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = NSString(string: trimmed).expandingTildeInPath
        guard path.hasPrefix("/"), !path.contains("\n"), FileManager.default.fileExists(atPath: path) else { return nil }
        return trimmed.hasSuffix("/") ? URL(fileURLWithPath: path, isDirectory: true) : URL(fileURLWithPath: path)
    }

    static func directories(for urls: [URL]) -> [String] {
        var seen = Set<String>()
        return urls.compactMap { url in
            let directory = url.hasDirectoryPath ? url : url.deletingLastPathComponent()
            let path = directory.path(percentEncoded: false)
            return seen.insert(path).inserted ? path : nil
        }
    }
}
