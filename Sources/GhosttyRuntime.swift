import AppKit
import GhosttyKit

@MainActor
final class GhosttyRuntime {
  enum Failure: Error { case initialization, configuration, application, surface }

  private static let initialized =
    ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS

  // Ghostty may wake on a worker thread while its last window is closing.
  private final class Wakeup {
    weak var runtime: GhosttyRuntime?
  }

  private let wakeup = Wakeup()
  private let config: ghostty_config_t
  let app: ghostty_app_t

  init() throws {
    guard Self.initialized else { throw Failure.initialization }
    guard let config = ghostty_config_new() else { throw Failure.configuration }
    self.config = config
    ghostty_config_finalize(config)
    var callbacks = ghostty_runtime_config_s(
      userdata: Unmanaged.passUnretained(wakeup).toOpaque(),
      supports_selection_clipboard: true,
      wakeup_cb: { data in
        guard let data else { return }
        let wakeup = Unmanaged<Wakeup>.fromOpaque(data).takeUnretainedValue()
        DispatchQueue.main.async {
          if let runtime = wakeup.runtime { ghostty_app_tick(runtime.app) }
        }
      },
      action_cb: { app, target, action in
        MainActor.assumeIsolated {
          guard let app, let data = ghostty_app_userdata(app),
            let runtime = Unmanaged<Wakeup>.fromOpaque(data).takeUnretainedValue().runtime
          else { return false }
          let surface = target.tag == GHOSTTY_TARGET_SURFACE ? target.target.surface : nil
          if action.tag == GHOSTTY_ACTION_RELOAD_CONFIG {
            if let surface {
              ghostty_surface_update_config(surface, runtime.config)
            } else {
              ghostty_app_update_config(app, runtime.config)
            }
            return true
          }
          if action.tag == GHOSTTY_ACTION_QUIT {
            DispatchQueue.main.async { NSApp.terminate(nil) }
            return true
          }
          guard let surface else { return false }
          return TerminalView.from(ghostty_surface_userdata(surface))?.handle(action) ?? false
        }
      },
      read_clipboard_cb: { data, location, state, mimes, count, list in
        MainActor.assumeIsolated {
          TerminalView.from(data)?.readClipboard(
            location, state: state, mimes: mimes, mimeCount: count, list: list)
            ?? GHOSTTY_CLIPBOARD_READ_UNSUPPORTED
        }
      },
      confirm_read_clipboard_cb: { data, confirm, state, request in
        MainActor.assumeIsolated {
          TerminalView.from(data)?.confirmReadClipboard(confirm, state: state, request: request)
        }
      },
      write_clipboard_cb: { data, location, contents, count, confirm in
        MainActor.assumeIsolated {
          TerminalView.from(data)?.writeClipboard(
            location, content: contents, count: count, confirm: confirm)
        }
      },
      close_surface_cb: { data, _ in
        MainActor.assumeIsolated { TerminalView.from(data)?.requestClose() }
      })
    guard let app = ghostty_app_new(&callbacks, config) else {
      ghostty_config_free(config)
      throw Failure.application
    }
    self.app = app
    wakeup.runtime = self
    ghostty_app_set_focus(app, NSApp.isActive)
  }

  deinit {
    ghostty_app_free(app)
    ghostty_config_free(config)
  }
}
