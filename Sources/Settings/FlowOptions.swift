import Foundation

/// The keys of Flow's own options. Each option is made from one, so none
/// can be left out of `FlowOption.keys` and reach libghostty.
enum FlowKey: String, CaseIterable {
    case secureKeyboardEntry = "secure-keyboard-entry"
    case needsInputNotification = "agent-needs-input-notification"
    case needsInputSound = "agent-needs-input-sound"
    case finishedNotification = "agent-finished-notification"
    case finishedSound = "agent-finished-sound"
    case telemetry
}

/// Flow's own options in the config file, for what Ghostty has no option for.
/// libghostty never sees them.
enum FlowOption {
    static let secureKeyboardEntry = ConfigSetting<Bool>(FlowKey.secureKeyboardEntry.rawValue, default: false)
    static let needsInputNotification = ConfigSetting<Bool>(FlowKey.needsInputNotification.rawValue, default: true)
    static let needsInputSound = sound(.needsInputSound, default: "Ping")
    static let finishedNotification = ConfigSetting<Bool>(FlowKey.finishedNotification.rawValue, default: true)
    static let finishedSound = sound(.finishedSound, default: "Glass")
    /// A misspelled value reads as off, since whoever wrote it was turning
    /// telemetry off.
    static let telemetry = ConfigSetting<Bool>(
        key: FlowKey.telemetry.rawValue, defaultValue: true,
        parse: { $0.isEmpty ? nil : ConfigBool.parse($0) ?? false },
        format: { String($0) })

    static let keys = Set(FlowKey.allCases.map(\.rawValue))

    /// A sound's name, or `none` for silence, which reads as no name. An empty
    /// value goes back to the default, as it does for Ghostty's options.
    private static func sound(_ key: FlowKey, default defaultValue: String) -> ConfigSetting<String> {
        ConfigSetting(
            key: key.rawValue, defaultValue: defaultValue,
            parse: { $0.isEmpty ? nil : $0 == "none" ? "" : $0 },
            format: { $0.isEmpty ? "none" : $0 })
    }

    /// The alert sounds macOS offers and the user's own, the places
    /// `NSSound(named:)` looks.
    static let sounds: [String] = {
        let directories = [
            URL(fileURLWithPath: "/System/Library/Sounds"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Sounds"),
        ]
        let names = directories.flatMap { directory in
            ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
                .filter { !$0.lastPathComponent.hasPrefix(".") }
                .map { $0.deletingPathExtension().lastPathComponent }
        }
        return Array(Set(names)).sorted()
    }()

    /// Earlier versions of Flow kept these options in the user defaults. Each
    /// value someone set moves to the config file, unless the file sets the
    /// option already, and leaves the defaults only once the file is written,
    /// so a write that fails is tried again at the next launch.
    static func moveFromDefaults(_ defaults: UserDefaults, domain: String, to file: URL) {
        let stored = defaults.persistentDomain(forName: domain) ?? [:]
        func move<Value>(_ option: ConfigSetting<Value>, from name: String) -> (name: String, key: String, value: String?)? {
            guard let value = stored[name] else { return nil }
            let changed = (value as? Value).flatMap { $0 == option.defaultValue ? nil : option.format($0) }
            return (name, option.key, changed)
        }
        let moves = [
            move(secureKeyboardEntry, from: "SecureKeyboardEntry"),
            move(needsInputNotification, from: "AgentNeedsInputNotification"),
            move(needsInputSound, from: "AgentNeedsInputSound"),
            move(finishedNotification, from: "AgentFinishedNotification"),
            move(finishedSound, from: "AgentFinishedSound"),
        ].compactMap { $0 }
        guard !moves.isEmpty else { return }

        let text: String
        if FileManager.default.fileExists(atPath: file.path) {
            guard let existing = try? String(contentsOf: file, encoding: .utf8) else { return }
            text = existing
        } else {
            text = ConfigFile.header
        }
        var document = ConfigDocument(text)
        for move in moves where document[move.key] == nil {
            document[move.key] = move.value
        }
        if document != ConfigDocument(text) {
            do {
                try ConfigFile.write(document.text, to: file)
            } catch {
                logger.error("could not move settings to \(file.path, privacy: .public): \(error, privacy: .public)")
                return
            }
        }
        moves.forEach { defaults.removeObject(forKey: $0.name) }
    }
}

/// Flow's options as the config file set them when it was last loaded.
struct FlowOptions {
    private let document: ConfigDocument
    /// The keys of the commands Settings can change.
    let bindings: KeyBindings

    init(_ document: ConfigDocument = ConfigDocument(""), includes: [ConfigDocument] = []) {
        self.document = document
        bindings = KeyBindings(document: document, includes: includes)
    }

    init(file: URL) {
        self.init(file: file, text: ConfigFile.read(file))
    }

    /// `text` is the file's, read by the caller; nil when it could not be.
    init(file: URL, text: String?) {
        let document = ConfigDocument(text ?? "")
        self.init(document, includes: ConfigFile.includes(of: document, at: file).map(\.document))
    }

    func value<Value>(_ option: ConfigSetting<Value>) -> Value {
        document[option.key].flatMap(option.parse) ?? option.defaultValue
    }
}
