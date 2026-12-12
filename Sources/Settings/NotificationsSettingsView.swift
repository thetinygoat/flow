import AppKit
import SwiftUI

struct NotificationsSettingsView: View {
    let store: SettingsStore

    private var commandActions: Binding<CommandFinish.Actions> { store.binding(Option.notifyOnCommandFinishAction) }

    var body: some View {
        Form {
            Section("Agent needs input") {
                Toggle("Notification", isOn: store.binding(FlowOption.needsInputNotification))
                SoundPicker(selection: store.binding(FlowOption.needsInputSound))
            }

            Section {
                Toggle("Notification", isOn: store.binding(FlowOption.finishedNotification))
                SoundPicker(selection: store.binding(FlowOption.finishedSound))
            } header: {
                Text("Agent finished")
            } footer: {
                Text("Agent alerts are only for terminals that are not visible.")
                    .settingsFooter()
            }

            Section {
                Picker("Notify", selection: store.binding(Option.notifyOnCommandFinish)) {
                    Text("Never").tag(CommandFinish.When.never)
                    Text("When the terminal is not visible").tag(CommandFinish.When.unfocused)
                    Text("Always").tag(CommandFinish.When.always)
                }
                Group {
                    LabeledContent("Minimum duration") {
                        Stepper(
                            value: Binding(
                                get: { Int(store.value(Option.notifyOnCommandFinishAfter).components.seconds) },
                                set: { store.set(Option.notifyOnCommandFinishAfter, .seconds($0)) }), in: 1...3600
                        ) {
                            Text(store.value(Option.notifyOnCommandFinishAfter).formatted(.units(allowed: [.minutes, .seconds, .milliseconds], width: .wide)))
                        }
                    }
                    Toggle("Notification", isOn: action(.notify))
                    Toggle("Bell", isOn: action(.bell))
                }
                .disabled(store.value(Option.notifyOnCommandFinish) == .never)
            } header: {
                Text("Command finished")
            }
        }
        .formStyle(.grouped)
    }

    private func action(_ action: CommandFinish.Actions) -> Binding<Bool> {
        Binding(
            get: { commandActions.wrappedValue.contains(action) },
            set: { on in
                var actions = commandActions.wrappedValue
                if on { actions.insert(action) } else { actions.remove(action) }
                commandActions.wrappedValue = actions
            })
    }
}

/// The macOS alert sounds, played as they are picked. A sound changed in
/// the config file while Settings is open is not played.
struct SoundPicker: View {
    @Binding var selection: String
    var play: (String) -> Void = { NSSound(named: $0)?.play() }

    static func picking(_ selection: Binding<String>, play: @escaping (String) -> Void) -> Binding<String> {
        Binding(
            get: { selection.wrappedValue },
            set: { sound in
                guard sound != selection.wrappedValue else { return }
                selection.wrappedValue = sound
                play(sound)
            })
    }

    var body: some View {
        Picker("Sound", selection: Self.picking($selection, play: play)) {
            Text("None").tag("")
            Divider()
            ForEach(FlowOption.sounds, id: \.self) { name in
                Text(name).tag(name)
            }
        }
    }
}
