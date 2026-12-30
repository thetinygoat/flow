import AppKit
import GhosttyKit

/// One representation of the clipboard, such as its text or an image.
struct ClipboardContent {
  let mime: String
  let data: Data

  /// Copies contents that libghostty lends only for the duration of a callback.
  static func copy(_ contents: UnsafePointer<ghostty_clipboard_content_s>?, count: Int)
    -> [ClipboardContent]
  {
    guard let contents else { return [] }
    return (0..<count).compactMap { index in
      let content = contents[index]
      guard let mime = content.mime else { return nil }
      let data = content.data.map { Data(bytes: $0, count: content.len) } ?? Data()
      return ClipboardContent(mime: String(cString: mime), data: data)
    }
  }

  /// The text when there is some, since a confirmation sheet can only show text.
  static func summary(_ contents: [ClipboardContent]) -> String {
    if let text = contents.first(where: { $0.mime == "text/plain" }),
      let string = String(data: text.data, encoding: .utf8)
    {
      return string
    }
    return contents.map { "\($0.mime) (\($0.data.count) bytes)" }.joined(separator: "\n")
  }

  static func complete(
    _ surface: ghostty_surface_t,
    state: UnsafeMutableRawPointer?,
    contents: [ClipboardContent],
    available: [String],
    confirmed: Bool = false
  ) {
    let names = contents.map { $0.mime as NSString }
    let bytes = contents.map { $0.data as NSData }
    let formats = available.map { $0 as NSString }
    withExtendedLifetime((names, bytes, formats)) {
      let items = zip(names, bytes).map { name, data in
        ghostty_clipboard_content_s(
          mime: name.utf8String, data: data.bytes.assumingMemoryBound(to: CChar.self),
          len: data.length)
      }
      items.withUnsafeBufferPointer { buffer in
        formats.map(\.utf8String).withUnsafeBufferPointer { types in
          var complete = ghostty_clipboard_complete_s(
            contents: buffer.baseAddress, contents_len: buffer.count,
            available: types.baseAddress, available_len: types.count,
            confirmed: confirmed, remember: false)
          ghostty_surface_complete_clipboard_request(surface, &complete, state)
        }
      }
    }
  }
}

extension NSPasteboard {
  // Keep middle-click selection private to Flow even when Ghostty is running alongside it.
  private static let flowSelection = NSPasteboard(name: .init("dev.thetinygoat.flow.selection"))

  static func flow(_ clipboard: ghostty_clipboard_e) -> NSPasteboard? {
    clipboard == GHOSTTY_CLIPBOARD_SELECTION ? flowSelection : ghostty(clipboard)
  }
}
