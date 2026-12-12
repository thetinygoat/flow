import AppKit
import SwiftUI

/// Asks before a paste that looks like it could run commands, or before a
/// program reads or writes the clipboard. Shown as a sheet on the terminal's
/// window, one at a time. Adapted from Ghostty's ClipboardConfirmationView.
enum ClipboardConfirmation {
    enum Request {
        case paste, read, write

        var title: String {
            switch self {
            case .paste: "Warning: Potentially Unsafe Paste"
            case .read, .write: "Authorize Clipboard Access"
            }
        }

        var message: String {
            switch self {
            case .paste: "Pasting this text to the terminal may be dangerous as it looks like some commands may be executed."
            case .read: "An application is attempting to read from the clipboard.\nThe current clipboard contents are shown below."
            case .write: "An application is attempting to write to the clipboard.\nThe content to write is shown below."
            }
        }

        var cancelTitle: String { self == .paste ? "Cancel" : "Deny" }
        var confirmTitle: String { self == .paste ? "Paste" : "Allow" }
    }

    /// Calls `completion` with the answer, exactly once and always later on
    /// the main queue, because answering a request from inside the libghostty
    /// callback that made it is unsafe. A request made while the window
    /// already shows a sheet is refused, so a program that keeps asking only
    /// ever gets one prompt.
    @discardableResult
    static func ask(_ request: Request, contents: String, in window: NSWindow?, completion: @escaping (Bool) -> Void) -> ClipboardConfirmationSheet? {
        guard let window, window.attachedSheet == nil else {
            DispatchQueue.main.async { completion(false) }
            return nil
        }
        let sheet = ClipboardConfirmationSheet(request: request, contents: contents, completion: completion)
        sheet.present(on: window)
        return sheet
    }
}

/// One confirmation sheet. The buttons stay live while the sheet animates
/// out, and the sheet can also end without an answer (its window closing),
/// so this is what makes the answer happen once: a sheet that ends without
/// one is a denial.
final class ClipboardConfirmationSheet {
    let window: NSWindow
    private var completion: ((Bool) -> Void)?
    private var parentObserver: NSObjectProtocol?

    fileprivate init(request: ClipboardConfirmation.Request, contents: String, completion: @escaping (Bool) -> Void) {
        self.completion = completion
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 270),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.title = request.title
        window.contentView = NSHostingView(
            rootView: ConfirmationView(request: request, contents: contents) { [weak self] confirmed in
                self?.answer(confirmed)
            })
    }

    fileprivate func present(on parent: NSWindow) {
        // A window that closes with its sheet up does not end the sheet.
        parentObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: parent, queue: .main) {
            [weak self] _ in self?.answer(false)
        }
        parent.beginSheet(window) { [self] _ in answer(false) }
    }

    func answer(_ confirmed: Bool) {
        guard let completion else { return }
        self.completion = nil
        if let parentObserver { NotificationCenter.default.removeObserver(parentObserver) }
        parentObserver = nil
        window.sheetParent?.endSheet(window)
        completion(confirmed)
    }
}

private struct ConfirmationView: View {
    let request: ClipboardConfirmation.Request
    let contents: String
    let onAnswer: (Bool) -> Void

    var body: some View {
        VStack {
            HStack {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.yellow)
                    .font(.system(size: 42))
                    .padding()
                Text(request.message)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }

            TextEditor(text: .constant(contents))
                .focusable(false)
                .font(.system(.body, design: .monospaced))

            HStack {
                Spacer()
                Button(request.cancelTitle) { onAnswer(false) }
                    .keyboardShortcut(.cancelAction)
                Button(request.confirmTitle) { onAnswer(true) }
                    .keyboardShortcut(.defaultAction)
                Spacer()
            }
            .padding(.bottom)
        }
    }
}
