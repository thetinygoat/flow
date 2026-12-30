import Foundation
import GhosttyKit

/// Something a program in the terminal reported that the host may want to
/// show. Ghostty parses the sequences and decides when to report them. Flow
/// only copies what it is given.
enum TerminalEvent: Equatable {
  /// A program asked for a notification, with OSC 9 or OSC 777. OSC 9 has no
  /// title. Ghostty drops a repeat within five seconds and any notification
  /// within a second of the last.
  case notification(title: String, body: String)
  /// A program reported its progress or took it down, with OSC 9;4.
  case progress(Progress)
  /// A shell command ended. Shells mark a command's output and its end with
  /// OSC 133, which Ghostty's shell integration sets up. The exit code is nil
  /// when Ghostty has none to give.
  case commandFinished(exitCode: Int?, duration: Duration)

  struct Progress: Equatable {
    enum State { case remove, set, error, indeterminate, paused }

    let state: State
    /// From 0 to 100. Nil when the program gave none.
    let percent: Int?
  }
}

extension TerminalEvent {
  /// Nil for every other action. Ghostty lends the strings only until its
  /// callback returns, so they are copied here.
  init?(_ action: ghostty_action_s) {
    switch action.tag {
    case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
      let value = action.action.desktop_notification
      self = .notification(
        title: value.title.map { String(cString: $0) } ?? "",
        body: value.body.map { String(cString: $0) } ?? "")
    case GHOSTTY_ACTION_PROGRESS_REPORT:
      let value = action.action.progress_report
      guard let state = Progress.State(value.state) else { return nil }
      self = .progress(
        Progress(state: state, percent: value.progress < 0 ? nil : Int(value.progress)))
    case GHOSTTY_ACTION_COMMAND_FINISHED:
      let value = action.action.command_finished
      self = .commandFinished(
        exitCode: value.exit_code < 0 ? nil : Int(value.exit_code),
        duration: .nanoseconds(value.duration))
    default: return nil
    }
  }
}

extension TerminalEvent.Progress.State {
  fileprivate init?(_ state: ghostty_action_progress_report_state_e) {
    switch state {
    case GHOSTTY_PROGRESS_STATE_REMOVE: self = .remove
    case GHOSTTY_PROGRESS_STATE_SET: self = .set
    case GHOSTTY_PROGRESS_STATE_ERROR: self = .error
    case GHOSTTY_PROGRESS_STATE_INDETERMINATE: self = .indeterminate
    case GHOSTTY_PROGRESS_STATE_PAUSE: self = .paused
    default: return nil
    }
  }
}
