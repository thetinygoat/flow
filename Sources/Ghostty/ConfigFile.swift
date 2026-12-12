import AppKit
import UniformTypeIdentifiers

/// Flow's config file. It uses Ghostty's syntax, so every Ghostty option works
/// in it, but Flow reads only this file and not Ghostty's own config.
enum ConfigFile {
    /// `~/.config/flow/config` (`flow-debug` for a debug build), or the file
    /// named by the FLOW_CONFIG environment variable.
    /// FLOW_CONFIG names a file for a one-off run, such as a test, which
    /// Flow uses as it is.
    static var isOverridden: Bool {
        ProcessInfo.processInfo.environment["FLOW_CONFIG"] != nil
    }

    static var url: URL {
        if let override = ProcessInfo.processInfo.environment["FLOW_CONFIG"] {
            return URL(fileURLWithPath: override)
        }
        return configHome.appendingPathComponent(AppFolder.name, isDirectory: true).appendingPathComponent("config")
    }

    /// The installed Flow's config, which a debug build starts from so it
    /// looks the same.
    private static var installedURL: URL {
        configHome.appendingPathComponent("flow", isDirectory: true).appendingPathComponent("config")
    }

    /// Ghostty's config files, in the order Ghostty loads them.
    static var ghosttyFiles: [URL] {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.mitchellh.ghostty", isDirectory: true)
        let xdg = configHome.appendingPathComponent("ghostty", isDirectory: true)
        return [
            xdg.appendingPathComponent("config"),
            xdg.appendingPathComponent("config.ghostty"),
            appSupport.appendingPathComponent("config"),
            appSupport.appendingPathComponent("config.ghostty"),
        ]
    }

    /// Where XDG_CONFIG_HOME points, or `~/.config`.
    static var configHome: URL {
        ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config", isDirectory: true)
    }

    // MARK: Flow's options

    /// Options Flow reads itself. libghostty has none of them and would
    /// report each one as unknown, so it never sees them.
    static let flowKeys = FlowOption.keys

    static let ghosttyCopies = FileManager.default.temporaryDirectory.appendingPathComponent("flow-config", isDirectory: true)

    /// The copy libghostty read in place of a config file.
    struct GhosttyCopy: Equatable {
        var copy: URL
        var original: URL

        /// libghostty's messages start with the path of the file they are
        /// about, which should be the one the user wrote.
        func namingOriginal(_ message: String) -> String {
            let prefix = copy.path + ":"
            guard message.hasPrefix(prefix) else { return message }
            return original.path + ":" + message.dropFirst(prefix.count)
        }
    }

    /// Hands libghostty the file, or a copy when it sets one of Flow's
    /// options or binds one of Flow's actions, and returns that copy. In the
    /// copy those lines are blank, so the lines keep their numbers, and every
    /// key a Flow command ends up with is unbound at the end, so no binding
    /// of Ghostty's runs before Flow's menu. The copy's relative paths still
    /// lead to the original's files. A file that is not UTF-8 text goes as
    /// it is, since Flow cannot read its options.
    @discardableResult
    static func withGhosttyFile(for url: URL, flowKeys: Set<String> = flowKeys, _ load: (URL) -> Void) -> GhosttyCopy? {
        withGhosttyFile(for: url, text: read(url), flowKeys: flowKeys, load)
    }

    /// `text` is the file's, read by the caller; nil when it could not be.
    @discardableResult
    static func withGhosttyFile(for url: URL, text: String?, flowKeys: Set<String> = flowKeys, _ load: (URL) -> Void) -> GhosttyCopy? {
        guard let text else {
            load(url)
            return nil
        }
        var document = ConfigDocument(text)
        let bindings = KeyBindings(document: document)
        // A `chain=` line adds to the binding before it, so it goes with a
        // blanked one rather than joining the binding before that.
        var chainsToBlanked = false
        let blanked = document.blankEntries { key, value in
            guard key == "keybind" else { return flowKeys.contains(key) }
            if value.trimmingCharacters(in: .whitespaces).hasPrefix("chain=") { return chainsToBlanked }
            chainsToBlanked = Keybind(value)?.command != nil
            return chainsToBlanked
        }
        guard blanked else {
            load(url)
            return nil
        }
        for command in KeyboardShortcuts.changeable {
            bindings.shortcut(for: command.action)?.ghosttySpellings.forEach { document.append("keybind", "\($0)=unbind") }
        }
        document.anchorPaths(at: url.deletingLastPathComponent())
        // Its own name, so two Flows reading one file never share a copy.
        let copy = ghosttyCopies.appendingPathComponent(UUID().uuidString)
        removeStaleCopies()
        do {
            try FileManager.default.createDirectory(at: ghosttyCopies, withIntermediateDirectories: true)
            try document.text.write(to: copy, atomically: true, encoding: .utf8)
        } catch {
            logger.error("could not copy \(url.path, privacy: .public) for libghostty: \(error, privacy: .public)")
            load(url)
            return nil
        }
        load(copy)
        try? FileManager.default.removeItem(at: copy)
        return GhosttyCopy(copy: copy, original: url)
    }

    /// Copies left behind by a Flow that stopped while libghostty read one.
    /// A copy lives only for the read, so one a minute old is stale.
    private static func removeStaleCopies() {
        let old = Date().addingTimeInterval(-60)
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: ghosttyCopies, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files {
            guard let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, modified < old
            else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// The file's text, or nil when it is missing or not UTF-8.
    static func read(_ url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    static let header = """
        # Flow settings. The Settings window rewrites the lines it manages; all
        # other lines are preserved. All Ghostty options are supported.

        """

    /// Earlier versions of Flow read Ghostty's config, so the first time Flow
    /// makes its own it copies those settings over and nothing changes for
    /// people who set Flow up through Ghostty. A debug build copies the
    /// installed Flow's instead.
    static func createIfMissing() {
        guard !isOverridden else { return }
        do {
            if AppFolder.isDebugBuild {
                try copy(installedURL, to: url)
            } else {
                try create(at: url, importing: ghosttyFiles)
            }
        } catch {
            logger.error("could not create \(url.path, privacy: .public): \(error, privacy: .public)")
        }
    }

    static func create(at url: URL, importing ghosttyFiles: [URL]) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try write(header + imported(from: ghosttyFiles), to: url)
    }

    /// The copy's relative paths still lead to the files the original's did.
    /// Without an original, the copy starts as the header alone.
    static func copy(_ original: URL, to url: URL) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        guard let text = try? String(contentsOf: original, encoding: .utf8) else { return try write(header, to: url) }
        var document = ConfigDocument(text)
        document.anchorPaths(at: original.deletingLastPathComponent())
        try write(document.text, to: url)
    }

    /// Writes through symlinks, including one whose target does not exist
    /// yet, so a config kept with someone's dotfiles stays a link to them.
    static func write(_ text: String, to url: URL) throws {
        let target = writeTarget(for: url)
        // Writing to a link that still points on, as in a loop, would replace
        // it with a plain file.
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: target.path)) != nil {
            throw CocoaError(
                .fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path, NSLocalizedDescriptionKey: "Too many symbolic links lead to \(url.path)"])
        }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: target, atomically: true, encoding: .utf8)
    }

    static func writeTarget(for url: URL) -> URL {
        var url = url
        for _ in 0..<16 {
            guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) else { break }
            url = URL(fileURLWithPath: destination, relativeTo: url.deletingLastPathComponent()).standardizedFileURL
        }
        return url
    }

    /// The settings in the given files, each under a note of where it came
    /// from. Files holding only comments, such as the template Ghostty writes
    /// on its first launch, are left out.
    ///
    /// libghostty reads bytes rather than UTF-8, so a file with other text in
    /// it, usually in a comment, is still imported, with that text replaced.
    static func imported(from files: [URL]) -> String {
        files.compactMap { file -> String? in
            guard let data = try? Data(contentsOf: file) else { return nil }
            // Ghostty skips a byte order mark only at the very start of a
            // file, and these files are combined below a header.
            var text = String(decoding: data, as: UTF8.self)
            if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
            var document = ConfigDocument(text)
            guard !document.isEmpty else { return nil }
            document.anchorPaths(at: file.deletingLastPathComponent())
            return "\n# Imported from \(file.path.abbreviatingHome)\n" + document.text
        }.joined()
    }
}

extension ConfigFile {
    /// The files a config includes through `config-file`, and theirs in turn.
    /// Ghostty loads them after the file that names them, so their settings win.
    static func includes(of document: ConfigDocument, at url: URL) -> [(url: URL, document: ConfigDocument)] {
        var found: [(url: URL, document: ConfigDocument)] = []
        var seen: Set<String> = [url.standardizedFileURL.path]
        func visit(_ document: ConfigDocument, in directory: URL) {
            // An empty value clears the includes named before it.
            let values = document.values(for: "config-file")
            let current = values.lastIndex(of: "").map { values[($0 + 1)...] } ?? values[...]
            for value in current {
                guard let include = ConfigPath(value)?.resolved(from: directory),
                    seen.insert(include.standardizedFileURL.path).inserted,
                    let text = try? String(contentsOf: include, encoding: .utf8)
                else { continue }
                let included = ConfigDocument(text)
                found.append((include, included))
                visit(included, in: include.deletingLastPathComponent())
            }
        }
        visit(document, in: url.deletingLastPathComponent())
        return found
    }

    /// Opens the config file in the user's text editor, creating it first if
    /// it was removed.
    static func openInEditor() {
        let url = url
        if !FileManager.default.fileExists(atPath: url.path) {
            try? write(header, to: url)
        }
        // The file has no extension, so it is opened as plain text rather
        // than with whatever claims extensionless files.
        NSWorkspace.shared.openAsPlainText(url)
    }
}

extension NSWorkspace {
    /// In the user's plain-text editor, or as the file's type says when
    /// there is none.
    func openAsPlainText(_ url: URL) {
        guard let editor = urlForApplication(toOpen: .plainText) else {
            open(url)
            return
        }
        open([url], withApplicationAt: editor, configuration: OpenConfiguration())
    }
}
