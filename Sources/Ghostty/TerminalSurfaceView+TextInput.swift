import AppKit
import GhosttyKit

// MARK: - NSTextInputTraits

/// A terminal is not prose. Without these, macOS treats it as any other text
/// field and offers its typing help there: completions and predictions,
/// which include codes from Messages, corrections and Writing Tools. The
/// setters are part of the protocol; nothing may turn the help back on.
extension TerminalSurfaceView: NSTextInputTraits {
    var autocorrectionType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var spellCheckingType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var grammarCheckingType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var smartQuotesType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var smartDashesType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var smartInsertDeleteType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var textReplacementType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var textCompletionType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var inlinePredictionType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var mathExpressionCompletionType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var writingToolsBehavior: NSWritingToolsBehavior {
        get { .none }
        set {}
    }
}

// MARK: - NSTextInputClient

extension TerminalSurfaceView: NSTextInputClient {
    func hasMarkedText() -> Bool {
        markedText.length > 0
    }

    func markedRange() -> NSRange {
        guard markedText.length > 0 else { return NSRange() }
        return NSRange(location: 0, length: markedText.length)
    }

    func selectedRange() -> NSRange {
        guard let surface else { return NSRange() }
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return NSRange() }
        defer { ghostty_surface_free_text(surface, &text) }
        return NSRange(location: Int(text.offset_start), length: Int(text.offset_len))
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        switch string {
        case let attributed as NSAttributedString:
            markedText = NSMutableAttributedString(attributedString: attributed)
        case let plain as String:
            markedText = NSMutableAttributedString(string: plain)
        default:
            return
        }

        // Outside of keyDown (e.g. a layout switch while composing) the preedit
        // must be pushed right away.
        if keyTextAccumulator == nil {
            syncPreedit()
        }
    }

    func unmarkText() {
        guard markedText.length > 0 else { return }
        markedText.mutableString.setString("")
        syncPreedit()
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        []
    }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard let surface, range.length > 0 else { return nil }
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        return NSAttributedString(string: String(cString: text.text))
    }

    func characterIndex(for point: NSPoint) -> Int {
        0
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface else { return NSRect(origin: frame.origin, size: .zero) }

        var x: Double = 0
        var y: Double = 0
        var width: Double = cellSize.width
        var height: Double = cellSize.height
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)

        // Dictation's microphone indicator needs a zero-width rect at the cursor.
        if range.length == 0, width > 0 {
            width = 0
            x += cellSize.width * Double(range.location + range.length)
        }

        let viewRect = NSRect(x: x, y: frame.height - y, width: width, height: max(height, cellSize.height))
        let windowRect = convert(viewRect, to: nil)
        guard let window else { return windowRect }
        return window.convertToScreen(windowRect)
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard NSApp.currentEvent != nil, let surface else { return }

        let chars: String
        switch string {
        case let attributed as NSAttributedString: chars = attributed.string
        case let plain as String: chars = plain
        default: return
        }

        unmarkText()

        if keyTextAccumulator != nil {
            keyTextAccumulator?.append(chars)
            return
        }

        chars.withCString { ghostty_surface_text(surface, $0, UInt(chars.utf8.count)) }
    }

    /// Exists to avoid the beep for unhandled selectors and to send back
    /// command-key events that performKeyEquivalent deferred.
    override func doCommand(by selector: Selector) {
        if let lastPerformKeyEvent, let current = NSApp.currentEvent, lastPerformKeyEvent == current.timestamp {
            NSApp.sendEvent(current)
            return
        }

        switch selector {
        case #selector(moveToBeginningOfDocument(_:)): perform(action: "scroll_to_top")
        case #selector(moveToEndOfDocument(_:)): perform(action: "scroll_to_bottom")
        default: break
        }
    }

    func syncPreedit(clearIfNeeded: Bool = true) {
        guard let surface else { return }
        if markedText.length > 0 {
            let string = markedText.string
            string.withCString { ghostty_surface_preedit(surface, $0, UInt(string.utf8.count)) }
        } else if clearIfNeeded {
            ghostty_surface_preedit(surface, nil, 0)
        }
    }
}
