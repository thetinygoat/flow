import Foundation

/// An option in the config file, Ghostty's or Flow's own, with its default so
/// an option the file leaves out shows what is in effect.
struct ConfigSetting<Value: Equatable> {
    let key: String
    let defaultValue: Value
    let parse: (String) -> Value?
    let format: (Value) -> String
}

extension ConfigSetting where Value == Bool {
    init(_ key: String, default defaultValue: Bool) {
        self.init(key: key, defaultValue: defaultValue, parse: ConfigBool.parse, format: { String($0) })
    }
}

/// The spellings Ghostty accepts for true and false.
enum ConfigBool {
    static func parse(_ text: String) -> Bool? {
        if ["1", "t", "T", "true"].contains(text) { return true }
        if ["0", "f", "F", "false"].contains(text) { return false }
        return nil
    }
}

extension ConfigSetting where Value == Double {
    /// Ghostty reads numbers with a decimal point whatever the user's locale.
    init(_ key: String, default defaultValue: Double) {
        self.init(
            key: key, defaultValue: defaultValue, parse: { Double($0) },
            format: {
                $0.formatted(.number.grouping(.never).precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US_POSIX")))
            })
    }
}

extension ConfigSetting where Value == String {
    init(_ key: String, default defaultValue: String) {
        self.init(key: key, defaultValue: defaultValue, parse: { $0 }, format: { $0 })
    }
}

extension ConfigSetting where Value == String {
    /// An option with a fixed set of values. Ghostty's other spellings of
    /// true and false read as `true` and `false`.
    init(_ key: String, default defaultValue: String, choices: Set<String>) {
        self.init(
            key: key, defaultValue: defaultValue,
            parse: { text in
                let value = ConfigBool.parse(text).map(String.init) ?? text
                return choices.contains(value) ? value : nil
            }, format: { $0 })
    }
}

extension ConfigSetting where Value == Duration {
    /// Ghostty writes durations as numbers with units, such as `1m 30s`.
    init(_ key: String, default defaultValue: Duration) {
        self.init(key: key, defaultValue: defaultValue, parse: ConfigDuration.parse, format: ConfigDuration.format)
    }
}

enum ConfigDuration {
    /// Longer suffixes first, so `ms` is not read as minutes.
    private static let units: [(suffix: String, duration: Duration)] = [
        ("ms", .milliseconds(1)), ("µs", .microseconds(1)), ("us", .microseconds(1)), ("ns", .nanoseconds(1)),
        ("y", .seconds(365 * 86400)), ("w", .seconds(7 * 86400)), ("d", .seconds(86400)),
        ("h", .seconds(3600)), ("m", .seconds(60)), ("s", .seconds(1)),
    ]

    static func parse(_ text: String) -> Duration? {
        var remaining = Substring(text.filter { !$0.isWhitespace })
        guard !remaining.isEmpty else { return nil }
        if remaining == "0" { return .zero }
        var total = Duration.zero
        while !remaining.isEmpty {
            let digits = remaining.prefix(while: \.isNumber)
            remaining = remaining.dropFirst(digits.count)
            guard let amount = Int(digits),
                let unit = units.first(where: { remaining.hasPrefix($0.suffix) })
            else { return nil }
            remaining = remaining.dropFirst(unit.suffix.count)
            guard seconds(total) + Double(amount) * seconds(unit.duration) <= maximumSeconds else { return nil }
            total += unit.duration * amount
        }
        return total
    }

    /// About 30 million years: far beyond any useful duration, small enough
    /// that `format` can count it in milliseconds, and exact as a `Double`.
    private static let maximumSeconds: Double = 1e15

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    static func format(_ duration: Duration) -> String {
        let (seconds, attoseconds) = duration.components
        guard attoseconds == 0 else { return "\(seconds * 1000 + attoseconds / 1_000_000_000_000_000)ms" }
        return seconds % 60 == 0 && seconds > 0 ? "\(seconds / 60)m" : "\(seconds)s"
    }
}

/// A Ghostty option made of named switches, such as `no-cursor,sudo`. Ghostty
/// starts from its defaults and each name turns a switch on, or off with a
/// `no-` prefix; a boolean on its own sets them all.
struct ConfigFlags: Equatable {
    let names: [String]
    var on: Set<String>

    func parse(_ text: String) -> ConfigFlags? {
        var flags = self
        if let all = ConfigBool.parse(text) {
            flags.on = all ? Set(names) : []
            return flags
        }
        for part in text.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            let negated = part.hasPrefix("no-")
            let name = negated ? String(part.dropFirst(3)) : part
            guard names.contains(name) else { return nil }
            if negated { flags.on.remove(name) } else { flags.on.insert(name) }
        }
        return flags
    }

    /// Only the switches that differ from `defaults`, which is all Ghostty needs.
    func format(from defaults: ConfigFlags) -> String {
        names.filter { on.contains($0) != defaults.on.contains($0) }
            .map { on.contains($0) ? $0 : "no-" + $0 }
            .joined(separator: ",")
    }
}

extension ConfigSetting where Value == ConfigFlags {
    init(_ key: String, default defaultValue: ConfigFlags) {
        self.init(key: key, defaultValue: defaultValue, parse: defaultValue.parse, format: { $0.format(from: defaultValue) })
    }
}

/// The keys of the options the Settings window shows, in the order it
/// lists the ones an included file sets. Each option is made from one.
enum OptionKey: String, CaseIterable {
    case fontFamily = "font-family"
    case theme
    case fontSize = "font-size"
    case fontThicken = "font-thicken"
    case cursorStyle = "cursor-style"
    case cursorBlink = "cursor-style-blink"
    case backgroundOpacity = "background-opacity"
    case unfocusedSplitOpacity = "unfocused-split-opacity"
    case scrollbar
    case command
    case confirmClose = "confirm-close-surface"
    case copyOnSelect = "copy-on-select"
    case shellIntegrationFeatures = "shell-integration-features"
    case mouseHideWhileTyping = "mouse-hide-while-typing"
    case autoSecureInput = "macos-auto-secure-input"
    case notifyOnCommandFinish = "notify-on-command-finish"
    case notifyOnCommandFinishAction = "notify-on-command-finish-action"
    case notifyOnCommandFinishAfter = "notify-on-command-finish-after"
}

/// The options the Settings window shows.
enum Option {
    static let fontFamily = OptionKey.fontFamily.rawValue
    static let theme = OptionKey.theme.rawValue
    static let fontSize = ConfigSetting<Double>(OptionKey.fontSize.rawValue, default: 13)
    static let fontThicken = ConfigSetting<Bool>(OptionKey.fontThicken.rawValue, default: false)
    static let cursorStyle = ConfigSetting<String>(
        OptionKey.cursorStyle.rawValue, default: "block", choices: ["block", "bar", "underline", "block_hollow"])
    static let cursorBlink = ConfigSetting<Bool>(OptionKey.cursorBlink.rawValue, default: true)
    static let backgroundOpacity = ConfigSetting<Double>(OptionKey.backgroundOpacity.rawValue, default: 1)
    static let unfocusedSplitOpacity = ConfigSetting<Double>(OptionKey.unfocusedSplitOpacity.rawValue, default: 0.7)
    static let scrollbar = ConfigSetting<String>(OptionKey.scrollbar.rawValue, default: "system", choices: ["system", "never"])
    static let command = ConfigSetting<String>(OptionKey.command.rawValue, default: "")
    static let confirmClose = ConfigSetting<String>(OptionKey.confirmClose.rawValue, default: "true", choices: ["false", "true", "always"])
    /// `true` copies to the system clipboard on macOS, like `clipboard` and `both`.
    static let copyOnSelect = ConfigSetting<String>(
        OptionKey.copyOnSelect.rawValue, default: "none", choices: ["false", "true", "none", "primary", "clipboard", "both"])
    /// The `cursor` switch has the shell set a blinking bar at its prompt,
    /// which overrides `cursor-style` and `cursor-style-blink` there.
    static let shellIntegrationFeatures = ConfigSetting<ConfigFlags>(
        OptionKey.shellIntegrationFeatures.rawValue,
        default: ConfigFlags(
            names: ["cursor", "sudo", "title", "ssh-env", "ssh-terminfo", "path"], on: ["cursor", "title", "path"]))
    static let mouseHideWhileTyping = ConfigSetting<Bool>(OptionKey.mouseHideWhileTyping.rawValue, default: false)
    static let autoSecureInput = ConfigSetting<Bool>(OptionKey.autoSecureInput.rawValue, default: true)
    static let notifyOnCommandFinish = ConfigSetting<CommandFinish.When>(
        key: OptionKey.notifyOnCommandFinish.rawValue, defaultValue: .never, parse: CommandFinish.When.init(rawValue:), format: \.rawValue)
    static let notifyOnCommandFinishAction = ConfigSetting<CommandFinish.Actions>(
        key: OptionKey.notifyOnCommandFinishAction.rawValue, defaultValue: .bell, parse: CommandFinish.Actions.init(config:), format: \.config)
    static let notifyOnCommandFinishAfter = ConfigSetting<Duration>(OptionKey.notifyOnCommandFinishAfter.rawValue, default: .seconds(5))

    static let keys = OptionKey.allCases.map(\.rawValue)
}
