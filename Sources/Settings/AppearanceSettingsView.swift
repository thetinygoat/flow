import AppKit
import SwiftUI

struct AppearanceSettingsView: View {
    /// What the stepper allows, and what a size typed into the field is held to.
    static let fontSizes: ClosedRange<Double> = 6...72

    static func clampedFontSize(_ size: Double) -> Double {
        min(max(size, fontSizes.lowerBound), fontSizes.upperBound)
    }

    let store: SettingsStore

    private var theme: Binding<ThemeChoice> {
        Binding(
            get: { ThemeChoice(store.values(for: Option.theme).last) },
            set: { store.setValues($0.value.map { [$0] } ?? [], for: Option.theme) })
    }

    private var fontFamily: Binding<String> {
        let choices = Set(Fonts.monospaced)
        return Binding(
            get: { FontFamilies.font(in: store.values(for: Option.fontFamily), choices: choices) ?? "" },
            set: { family in
                let families = FontFamilies.setting(family.isEmpty ? nil : family, in: store.values(for: Option.fontFamily), choices: choices)
                store.setValues(families, for: Option.fontFamily)
            })
    }

    private var fontSize: Binding<Double> {
        Binding(get: { store.value(Option.fontSize) }, set: { store.set(Option.fontSize, Self.clampedFontSize($0)) })
    }

    var body: some View {
        Form {
            Section("Colors") {
                ThemePicker(
                    title: "Light mode",
                    selection: Binding(
                        get: { theme.wrappedValue.light },
                        set: { light in
                            let choice = theme.wrappedValue
                            theme.wrappedValue = ThemeChoice(light: light, dark: choice.followsAppearance ? choice.dark : light)
                        }), none: "Default")
                ThemePicker(
                    title: "Dark mode",
                    selection: Binding(
                        get: { theme.wrappedValue.followsAppearance ? theme.wrappedValue.dark : nil },
                        set: { dark in
                            let light = theme.wrappedValue.light
                            theme.wrappedValue = ThemeChoice(light: light, dark: dark ?? light)
                        }), none: "Same as light mode")
                ThemePreview(choice: theme.wrappedValue)
            }

            Section("Text") {
                Picker("Font", selection: fontFamily) {
                    Text("Default (JetBrains Mono)").tag("")
                    Divider()
                    ForEach(Fonts.monospaced, id: \.self) { family in
                        Text(family).tag(family)
                    }
                }
                LabeledContent("Size") {
                    HStack {
                        TextField("Size", value: fontSize, format: .number.precision(.fractionLength(0...1)))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 48)
                        Stepper("Size", value: fontSize, in: Self.fontSizes, step: 1)
                            .labelsHidden()
                    }
                }
                Toggle("Thicken text", isOn: store.binding(Option.fontThicken))
            }

            Section {
                Picker("Shape", selection: store.binding(Option.cursorStyle)) {
                    Text("Block").tag("block")
                    Text("Bar").tag("bar")
                    Text("Underline").tag("underline")
                    Text("Hollow block").tag("block_hollow")
                }
                Toggle("Blink", isOn: store.binding(Option.cursorBlink))
                Toggle("Bar at shell prompts", isOn: shellSetsCursor)
            } header: {
                Text("Cursor")
            } footer: {
                Text(
                    "Bar at shell prompts: the shell shows a blinking bar at its prompt instead of this shape. It affects terminals opened after the change; shape and blink apply immediately."
                )
                .settingsFooter()
            }

            Section("Window") {
                LabeledContent("Background opacity") {
                    SavedOnReleaseSlider(title: "Background opacity", value: store.binding(Option.backgroundOpacity), range: 0.2...1)
                }
                LabeledContent("Dim unfocused panes") {
                    SavedOnReleaseSlider(
                        title: "Dim unfocused panes",
                        value: Binding(
                            get: { 1 - store.value(Option.unfocusedSplitOpacity) },
                            set: { store.set(Option.unfocusedSplitOpacity, ((1 - $0) * 100).rounded() / 100) }), range: 0...0.85)
                }
                Toggle(
                    "Show scroll bar",
                    isOn: Binding(
                        get: { store.value(Option.scrollbar) != "never" },
                        set: { store.set(Option.scrollbar, $0 ? "system" : "never") }))
            }
        }
        .formStyle(.grouped)
    }

    /// Shell integration's `cursor` switch, which overrides the shape and
    /// blink at the prompt.
    private var shellSetsCursor: Binding<Bool> {
        Binding(
            get: { store.value(Option.shellIntegrationFeatures).on.contains("cursor") },
            set: { on in
                var features = store.value(Option.shellIntegrationFeatures)
                if on { features.on.insert("cursor") } else { features.on.remove("cursor") }
                store.set(Option.shellIntegrationFeatures, features)
            })
    }
}

/// A percentage slider that moves its own copy of the value and saves it
/// once, when the drag ends. Saving at every step would rebuild the whole
/// pane, theme and font menus included, many times a second.
private struct SavedOnReleaseSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    /// Values are saved and shown to the whole percent.
    private let step = 0.01
    @State private var draft: Double?

    var body: some View {
        HStack {
            AppKitSlider(title: title, value: draft ?? value, range: range) { newValue, finished in
                draft = newValue
                guard finished else { return }
                value = (newValue / step).rounded() * step
                draft = nil
            }
            Text((((draft ?? value) / step).rounded() * step).formatted(.percent.precision(.fractionLength(0))))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
        }
    }
}

/// An AppKit slider, which draws no tick marks. It reports each value while
/// dragging, and says when a change is finished: the mouse was released, or
/// the value was set from the keyboard or accessibility.
private struct AppKitSlider: NSViewRepresentable {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let onChange: (Double, _ finished: Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(
            value: value, minValue: range.lowerBound, maxValue: range.upperBound,
            target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        slider.isContinuous = true
        slider.setAccessibilityLabel(title)
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.onChange = onChange
        slider.minValue = range.lowerBound
        slider.maxValue = range.upperBound
        if slider.doubleValue != value {
            slider.doubleValue = value
        }
    }

    final class Coordinator: NSObject {
        var onChange: (Double, Bool) -> Void = { _, _ in }

        @objc func changed(_ slider: NSSlider) {
            let dragging = [.leftMouseDown, .leftMouseDragged].contains(NSApp.currentEvent?.type)
            onChange(slider.doubleValue, !dragging)
        }
    }
}

/// A theme picker whose first choice, nil, is named by `none`. Its menu is
/// AppKit's, built once: a SwiftUI picker remakes all of its hundreds of
/// items whenever the pane changes, which stalls the window after each pick.
private struct ThemePicker: View {
    let title: String
    @Binding var selection: String?
    let none: String

    var body: some View {
        LabeledContent(title) {
            ThemePopUpButton(title: title, selection: selection, none: none) { selection = $0 }
                .fixedSize()
        }
    }
}

private struct ThemePopUpButton: NSViewRepresentable {
    let title: String
    let selection: String?
    let none: String
    let onPick: (String?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.target = context.coordinator
        button.action = #selector(Coordinator.picked(_:))
        button.setAccessibilityLabel(title)
        button.menu?.addItem(NSMenuItem(title: none, action: nil, keyEquivalent: ""))
        button.menu?.addItem(.separator())
        for name in Themes.names {
            button.menu?.addItem(Self.item(for: name))
        }
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.onPick = onPick
        if let unlisted = coordinator.unlisted, unlisted.representedObject as? String != selection {
            button.menu?.removeItem(unlisted)
            coordinator.unlisted = nil
        }
        guard let selection else {
            button.selectItem(at: 0)
            return
        }
        if let item = button.itemArray.first(where: { $0.representedObject as? String == selection }) {
            button.select(item)
            return
        }
        // A theme the file names that is not one of Themes.names, such as a
        // path, is still shown as the choice.
        let item = Self.item(for: selection)
        button.menu?.insertItem(item, at: 2)
        coordinator.unlisted = item
        button.select(item)
    }

    private static func item(for theme: String) -> NSMenuItem {
        let item = NSMenuItem(title: theme, action: nil, keyEquivalent: "")
        item.representedObject = theme
        return item
    }

    final class Coordinator: NSObject {
        var onPick: (String?) -> Void = { _ in }
        var unlisted: NSMenuItem?

        @objc func picked(_ button: NSPopUpButton) {
            onPick(button.selectedItem?.representedObject as? String)
        }
    }
}

/// A few lines of a prompt and a listing in the chosen colors.
private struct ThemePreview: View {
    let choice: ThemeChoice

    var body: some View {
        HStack(spacing: 12) {
            if choice.followsAppearance {
                sample(choice.light, label: "Light")
                sample(choice.dark, label: "Dark")
            } else {
                sample(choice.light, label: nil)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func sample(_ theme: String?, label: String?) -> some View {
        if let colors = Themes.colors(of: theme) {
            VStack(alignment: .leading, spacing: 2) {
                line([("~/flow ", colors.palette[4]), ("main ", colors.palette[5]), ("$ ", colors.foreground), ("ls", colors.foreground)])
                line([("Sources ", colors.palette[4]), ("README.md ", colors.foreground), ("build.sh", colors.palette[2])])
                line([("✓ ", colors.palette[2]), ("12 passed ", colors.foreground), ("✗ ", colors.palette[1]), ("1 failed", colors.palette[3])])
                HStack(spacing: 3) {
                    ForEach(0..<8, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 2).fill(Color(nsColor: colors.palette[index])).frame(width: 14, height: 8)
                    }
                    Spacer()
                    if let label {
                        Text(label).font(.caption2).foregroundStyle(Color(nsColor: colors.foreground).opacity(0.6))
                    }
                }
                .frame(height: 14)
                .padding(.top, 4)
            }
            .font(.system(size: 11, design: .monospaced))
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: colors.background), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
        }
    }

    private func line(_ runs: [(String, NSColor)]) -> Text {
        runs.reduce(Text("")) { text, run in Text("\(text)\(Text(run.0).foregroundColor(Color(nsColor: run.1)))") }
    }
}
