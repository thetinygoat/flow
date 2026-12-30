import AppKit
import GhosttyKit

extension TerminalView {
  func readClipboard(
    _ location: ghostty_clipboard_e,
    state: UnsafeMutableRawPointer?,
    mimes: UnsafePointer<UnsafePointer<CChar>?>?,
    mimeCount: Int,
    list: Bool
  ) -> ghostty_clipboard_read_result_e {
    guard let surface, let pasteboard = NSPasteboard.flow(location) else {
      return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED
    }
    var seen = Set<String>()
    let contents = (0..<mimeCount)
      .compactMap { mimes?[$0].map { String(cString: $0) } }
      .filter { seen.insert($0).inserted }
      .compactMap { mime in
        pasteboard.ghosttyData(forMime: mime).map { ClipboardContent(mime: mime, data: $0) }
      }
    guard !contents.isEmpty || list else { return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }
    let available = list ? pasteboard.ghosttyAvailableMimes() : []
    ClipboardContent.complete(surface, state: state, contents: contents, available: available)
    return GHOSTTY_CLIPBOARD_READ_STARTED
  }

  func confirmReadClipboard(
    _ confirm: UnsafePointer<ghostty_clipboard_confirm_s>?,
    state: UnsafeMutableRawPointer?,
    request: ghostty_clipboard_request_e
  ) {
    guard let surface else { return }
    guard let state, let confirm = confirm?.pointee else {
      return ghostty_surface_deny_clipboard_request(surface, state)
    }
    let contents = ClipboardContent.copy(confirm.contents, count: confirm.contents_len)
    let available = (0..<confirm.available_len).compactMap {
      confirm.available?[$0].map { String(cString: $0) }
    }
    let kind: ClipboardConfirmation.Request =
      switch request {
      case GHOSTTY_CLIPBOARD_REQUEST_PASTE: .paste
      case GHOSTTY_CLIPBOARD_REQUEST_OSC_52_WRITE, GHOSTTY_CLIPBOARD_REQUEST_KITTY_WRITE: .write
      default: .read
      }
    pendingClipboardRequests.insert(state)
    ClipboardConfirmation.ask(kind, contents: ClipboardContent.summary(contents), in: self) {
      [weak self] allowed in
      guard let self, let surface = self.surface else { return }
      if self.pendingClipboardRequests.remove(state) == nil { return }
      if allowed {
        ClipboardContent.complete(
          surface, state: state, contents: contents, available: available, confirmed: true)
      } else {
        ghostty_surface_deny_clipboard_request(surface, state)
      }
    }
  }

  func writeClipboard(
    _ location: ghostty_clipboard_e, content: UnsafePointer<ghostty_clipboard_content_s>?,
    count: Int, confirm: Bool
  ) {
    guard let pasteboard = NSPasteboard.flow(location) else { return }
    let contents = ClipboardContent.copy(content, count: count)
    let items = contents.compactMap { item in
      NSPasteboard.PasteboardType(mimeType: item.mime).map { ($0, item.data) }
    }
    guard !items.isEmpty else { return }

    let write = {
      pasteboard.declareTypes(items.map(\.0), owner: nil)
      for (type, data) in items {
        pasteboard.setData(data, forType: type)
      }
    }
    guard confirm else { return write() }
    ClipboardConfirmation.ask(.write, contents: ClipboardContent.summary(contents), in: self) {
      [weak self] allowed in
      if allowed, self?.surface != nil { write() }
    }
  }
}

@MainActor
private enum ClipboardConfirmation {
  enum Request { case paste, read, write }

  static func ask(
    _ request: Request, contents: String, in terminal: TerminalView,
    completion: @escaping (Bool) -> Void
  ) {
    // Ghostty must finish dispatching the request before it can receive a denial.
    guard let window = terminal.presentingWindow, window.attachedSheet == nil else {
      DispatchQueue.main.async { completion(false) }
      return
    }
    let alert = NSAlert()
    alert.messageText =
      switch request {
      case .paste: "Paste text that could run commands?"
      case .read: "Allow this program to read the clipboard?"
      case .write: "Allow this program to replace the clipboard?"
      }
    alert.informativeText = String(contents.prefix(500)) + (contents.count > 500 ? "…" : "")
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: request == .paste ? "Paste" : "Allow")
    terminal.clipboardSheet = alert.window
    alert.beginSheetModal(for: window) { completion($0 == .alertSecondButtonReturn) }
  }
}
