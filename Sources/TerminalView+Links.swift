import AppKit
import GhosttyKit
import SwiftUI

// Terminal output and OSC 8 destinations use Ghostty's untrusted URL policy.
// Only the ordinary text matcher may produce a path without a scheme.
struct TerminalLink {
  let decision: UntrustedURL.Decision
  let displayString: String

  private static func target(_ value: String, directory: String?) -> UntrustedURL {
    guard !value.isEmpty, URL(string: value)?.scheme == nil,
      !UntrustedURL.containsUnsafeCharacters(value)
    else { return UntrustedURL(value) }

    // Ghostty resolves existing relative files when clicked, but hover carries the
    // original text. Resolve both against the shell, never Flow's launch directory.
    var path = (value as NSString).standardizingPath
    if !path.hasPrefix("/") {
      guard let directory, directory.hasPrefix("/") else { return UntrustedURL(value) }
      path = ((directory as NSString).appendingPathComponent(path) as NSString).standardizingPath
    }
    return UntrustedURL(URL(filePath: path).absoluteString)
  }

  static func preview(_ value: String, directory: String?) async -> String {
    target(value, directory: directory).displayString
  }

  init(_ action: Ghostty.Action.OpenURL, directory: String?) async {
    let target =
      action.kind == .osc8
      ? UntrustedURL(action.url) : Self.target(action.url, directory: directory)
    decision = target.decision
    displayString = target.displayString
  }

  @MainActor
  static func present(_ link: Self) {
    switch link.decision {
    case .allow(let url):
      NSWorkspace.shared.open(url)
    case .confirm(let url):
      UntrustedURLAlert.presentConfirmation(for: url, displayString: link.displayString)
    case .deny(let reason):
      UntrustedURLAlert.presentBlock(reason: reason, displayString: link.displayString)
    }
  }
}

final class LinkPreview: NSHostingView<URLHoverBanner> {
  // The banner may cover the link being clicked. Leave all input with the terminal.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension TerminalView {
  func openLink(_ action: Ghostty.Action.OpenURL) -> Bool {
    switch action.kind {
    case .text, .html: return false  // Ghostty opens its own generated documents.
    case .unknown, .osc8: break
    }

    // Ghostty holds its renderer lock during clicks. File checks and AppKit must wait
    // until after the callback returns.
    Task { [weak self, workingDirectory] in
      let link = await TerminalLink(action, directory: workingDirectory)
      guard let self, self.surface != nil else { return }
      self.presentLink(link)
    }
    return true
  }

  func updateLinkPreview() {
    linkPreview?.removeFromSuperview()
    linkPreview = nil
    guard let hoveredLink else { return }
    Task { [weak self, workingDirectory] in
      let display = await TerminalLink.preview(hoveredLink, directory: workingDirectory)
      guard let self, self.hoveredLink == hoveredLink, self.workingDirectory == workingDirectory,
        self.linkPreview == nil,
        let parent = self.superview
      else { return }
      let preview = LinkPreview(rootView: URLHoverBanner(url: display))
      preview.sizingOptions = []
      preview.frame = self.frame
      preview.autoresizingMask = [.width, .height]
      parent.addSubview(preview, positioned: .above, relativeTo: self)
      self.linkPreview = preview
    }
  }
}
