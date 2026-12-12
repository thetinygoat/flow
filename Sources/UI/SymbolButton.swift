import AppKit

extension NSImage {
    /// An SF Symbol, or a blank image of a symbol's size should the system
    /// lack it, so a missing symbol leaves a gap rather than stopping Flow.
    static func symbol(_ name: String, description: String?) -> NSImage {
        if let image = NSImage(systemSymbolName: name, accessibilityDescription: description) { return image }
        let blank = NSImage(size: NSSize(width: 16, height: 16))
        blank.accessibilityDescription = description
        return blank
    }
}

extension NSButton {
    /// A borderless button showing only a symbol. `toolTip` puts the
    /// description in a tooltip too.
    static func symbol(
        _ name: String, description: String, toolTip: Bool = false, configuration: NSImage.SymbolConfiguration? = nil,
        target: AnyObject? = nil, action: Selector? = nil
    ) -> NSButton {
        let button = NSButton(image: .symbol(name, description: description), target: target, action: action)
        button.isBordered = false
        button.imagePosition = .imageOnly
        if let configuration { button.symbolConfiguration = configuration }
        if toolTip { button.toolTip = description }
        return button
    }
}
