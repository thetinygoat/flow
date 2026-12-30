import Foundation
import GhosttyKit

/// Something a program in the terminal reported that the host may want to
/// show. Ghostty parses the sequences and decides when to report them. Flow
/// only copies what it is given.
enum TerminalEvent: Equatable {
  /// A program asked for a notification, with OSC 9 or OSC 777. OSC 9 has no
  /// title. Each surface suppresses repeats for five seconds and limits
  /// notifications to one per second.
  case notification(Notification)
  /// A program reported its progress or took it down, with OSC 9;4.
  case progress(Progress)
  /// A shell command ended. Shells mark a command's output and its end with
  /// OSC 133, which Ghostty's shell integration sets up. The exit code is nil
  /// when Ghostty has none to give.
  case commandFinished(exitCode: Int?, duration: Duration)
  /// A shell or program reported its working directory, with OSC 7. Ghostty
  /// passes on the path of a local directory only. An empty report gives an
  /// empty path: the directory is no longer known.
  case workingDirectory(String)
  /// A program set or reset one of the terminal's colours, with OSC 4, 10, 11
  /// or 12 or their resets. A reset gives the colour it went back to.
  case color(ColorTarget, RGB)
  /// The renderer started or stopped failing to draw frames.
  case rendererHealthy(Bool)

  struct Notification: Equatable {
    let title: String
    let body: String
  }

  struct Progress: Equatable {
    enum State { case remove, set, error, indeterminate, paused }

    let state: State
    /// From 0 to 100. Nil when the program gave none.
    let percent: Int?
  }

  enum ColorTarget: Equatable {
    case foreground, background, cursor
    case palette(UInt8)
  }

  struct RGB: Equatable {
    let red, green, blue: UInt8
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
        .init(
          title: value.title.map { String(cString: $0) } ?? "",
          body: value.body.map { String(cString: $0) } ?? ""))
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
    case GHOSTTY_ACTION_PWD:
      self = .workingDirectory(action.action.pwd.pwd.map { String(cString: $0) } ?? "")
    case GHOSTTY_ACTION_COLOR_CHANGE:
      let value = action.action.color_change
      guard let target = ColorTarget(value.kind) else { return nil }
      self = .color(target, RGB(red: value.r, green: value.g, blue: value.b))
    case GHOSTTY_ACTION_RENDERER_HEALTH:
      switch action.action.renderer_health {
      case GHOSTTY_RENDERER_HEALTH_HEALTHY: self = .rendererHealthy(true)
      case GHOSTTY_RENDERER_HEALTH_UNHEALTHY: self = .rendererHealthy(false)
      default: return nil
      }
    default: return nil
    }
  }
}

extension TerminalEvent.ColorTarget {
  /// Ghostty gives a palette index from 0 to 255, or a negative named colour.
  fileprivate init?(_ kind: ghostty_action_color_kind_e) {
    switch kind {
    case GHOSTTY_ACTION_COLOR_KIND_FOREGROUND: self = .foreground
    case GHOSTTY_ACTION_COLOR_KIND_BACKGROUND: self = .background
    case GHOSTTY_ACTION_COLOR_KIND_CURSOR: self = .cursor
    default:
      guard let index = UInt8(exactly: kind.rawValue) else { return nil }
      self = .palette(index)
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
