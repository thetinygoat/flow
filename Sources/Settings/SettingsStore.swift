import Foundation
import Observation
import SwiftUI

/// The Settings window's view of the config file. Changes show at once and are
/// written shortly after, so dragging a slider saves once rather than at every
/// step.
@MainActor
@Observable
final class SettingsStore {
    let file: URL
    private(set) var document: ConfigDocument
    /// What libghostty could not make sense of in the file, after the last load.
    private(set) var problems: [String] = []
    /// Why the last save failed, until one succeeds.
    private(set) var saveError: String?
    /// Settings this window shows that an included file overrides, so a
    /// change made here would not take effect.
    private(set) var overrides: [String] = []
    /// The files the config includes, which Ghostty reads after it.
    private(set) var includes: [ConfigDocument] = []

    /// Set while the file exists but cannot be read as text. Settings then
    /// leaves it alone, since writing would replace whatever is in it.
    private(set) var readError: String?

    /// Runs after each write, to load the new file into the terminals.
    @ObservationIgnored var onSave: () -> Void = {}
    @ObservationIgnored private var savedText = ""
    @ObservationIgnored private var pendingSave: DispatchWorkItem?
    /// The changes not yet written, kept until a write succeeds and replayed
    /// onto the file whenever it is found changed on disk.
    @ObservationIgnored private var pendingChanges: [(inout ConfigDocument) -> Void] = []
    @ObservationIgnored private var themeCache: (theme: String?, light: [ConfigDocument], dark: [ConfigDocument]) = (nil, [], [])
    /// Whether the dark theme of a light and dark pair is the one in
    /// effect. Its owner keeps it in step with the terminals' appearance.
    var isDark: Bool

    init(file: URL = ConfigFile.url, isDark: Bool = false) {
        self.file = file
        self.isDark = isDark
        document = ConfigDocument("")
        refreshFromDisk()
        findOverrides()
    }

    /// The reason the file is not being saved, if any.
    var fileError: String? {
        if let readError { return "Could not read the config file, so Settings leaves it unchanged: \(readError)" }
        return saveError.map { "Could not save the config file: \($0)" }
    }

    func value<Value>(_ setting: ConfigSetting<Value>) -> Value {
        document[setting.key].flatMap(setting.parse) ?? inherited(setting, isDark: isDark)
    }

    /// What applies when the file leaves an option out: the theme's value,
    /// since a theme file can set any option, or else Ghostty's default.
    private func inherited<Value>(_ setting: ConfigSetting<Value>, isDark: Bool) -> Value {
        themeDocuments(isDark: isDark).lazy.compactMap { $0[setting.key].flatMap(setting.parse) }.first ?? setting.defaultValue
    }

    /// The file of the light or the dark theme, which Ghostty loads before
    /// this file, so a line here wins over it.
    private func themeDocuments(isDark: Bool) -> [ConfigDocument] {
        let theme = document[Option.theme]
        if themeCache.theme != theme {
            let choice = ThemeChoice(theme)
            func documents(_ name: String?) -> [ConfigDocument] {
                [name].compactMap { $0 }.compactMap(Themes.file(named:)).compactMap { url in
                    (try? String(contentsOf: url, encoding: .utf8)).map(ConfigDocument.init)
                }
            }
            themeCache = (theme, documents(choice.light), documents(choice.dark))
        }
        return isDark ? themeCache.dark : themeCache.light
    }

    /// Setting an option to what applies without it, in light and dark
    /// alike, removes it from the file; anything else is written, even
    /// Ghostty's default when a theme sets another value.
    func set<Value>(_ setting: ConfigSetting<Value>, _ value: Value) {
        let removable = value == inherited(setting, isDark: false) && value == inherited(setting, isDark: true)
        update { $0[setting.key] = removable ? nil : setting.format(value) }
    }

    func binding<Value>(_ setting: ConfigSetting<Value>) -> Binding<Value> {
        Binding(get: { self.value(setting) }, set: { self.set(setting, $0) })
    }

    func values(for key: String) -> [String] {
        document.values(for: key)
    }

    func setValues(_ values: [String], for key: String) {
        update { $0.setValues(values, for: key) }
    }

    /// Picks up edits made to the file elsewhere, unless a change made here is
    /// about to be written.
    func reload(problems: [String]) {
        self.problems = problems
        guard pendingSave == nil else { return }
        refreshFromDisk()
        // A change held back by a file that could not be read or written
        // goes out once the file is usable again.
        if readError == nil, !pendingChanges.isEmpty {
            scheduleSave()
        }
    }

    /// Writes any unsaved change now, retrying one that failed. True when the
    /// file was written, which has also reloaded it.
    @discardableResult
    func saveNow() -> Bool {
        pendingSave?.cancel()
        pendingSave = nil
        guard !pendingChanges.isEmpty else { return false }
        return save()
    }

    /// Writes unsaved changes first, so a reload reads them. Writing them
    /// reloads through `onSave`; otherwise `reload` runs. Either way the
    /// config is read once.
    func saveBeforeReload(_ reload: () -> Void) {
        if !saveNow() { reload() }
    }

    /// Any change to the document, saved like the others.
    func update(_ change: @escaping (inout ConfigDocument) -> Void) {
        if pendingSave == nil {
            refreshFromDisk()
        }
        change(&document)
        pendingChanges.append(change)
        scheduleSave()
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingSave = nil
            self?.save()
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// Shows the file as it is on disk, with the unsaved changes on top.
    private func refreshFromDisk() {
        let text: String
        do {
            text = try Self.read(file)
            readError = nil
        } catch {
            readError = error.localizedDescription
            return
        }
        guard text != savedText else { return }
        savedText = text
        var latest = ConfigDocument(text)
        pendingChanges.forEach { $0(&latest) }
        document = latest
        findOverrides()
    }

    @discardableResult
    private func save() -> Bool {
        refreshFromDisk()
        guard readError == nil else { return false }
        let text = document.text
        guard text != savedText else {
            pendingChanges = []
            saveError = nil
            return false
        }
        do {
            try ConfigFile.write(text, to: file)
        } catch {
            saveError = error.localizedDescription
            logger.error("could not save \(self.file.path, privacy: .public): \(error, privacy: .public)")
            return false
        }
        savedText = text
        pendingChanges = []
        saveError = nil
        findOverrides()
        onSave()
        return true
    }

    /// Included font families are added as fallbacks rather than replacing
    /// the ones set here, so they are not reported.
    private func findOverrides() {
        let included = ConfigFile.includes(of: document, at: file)
        includes = included.map(\.document)
        overrides = included.flatMap { include in
            let path = include.url.path.abbreviatingHome
            let shown = Option.keys.filter { $0 != Option.fontFamily && !include.document.values(for: $0).isEmpty }.map { key in
                "\(key) is set in \(path), which overrides the value in this window"
            }
            // libghostty never sees these from the main file, and reports them from an included one.
            let flowOptions = FlowKey.allCases.map(\.rawValue).filter { !include.document.values(for: $0).isEmpty }.map { key in
                "\(key) is set in \(path), where it has no effect: Flow reads its own options from the main config file only"
            }
            let flowBindings = include.document.values(for: "keybind").compactMap { Keybind($0)?.command }.map { command in
                "\(path) binds a key to \(command.action), which leaves the key doing nothing: Flow reads its own shortcuts from the main config file only"
            }
            return shown + flowOptions + flowBindings
        }
    }

    /// A missing file reads as a new one, so a change recreates it with the
    /// header. One that exists but is not UTF-8 text, or cannot be opened, is
    /// an error rather than an empty file.
    private static func read(_ file: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: file.path) else { return ConfigFile.header }
        return try String(contentsOf: file, encoding: .utf8)
    }
}
