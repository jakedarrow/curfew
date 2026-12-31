import Cocoa

/// The look shared by Curfew's lock screen, request window and floating timer.
@MainActor
enum Theme {
    static let background = NSColor(calibratedRed: 0.04, green: 0.05, blue: 0.09, alpha: 1)
    static let accent = NSColor(calibratedRed: 0.72, green: 0.78, blue: 1, alpha: 1)
    static let danger = NSColor(calibratedRed: 1, green: 0.52, blue: 0.50, alpha: 1)
    static let text = NSColor.white
    static let secondaryText = NSColor(calibratedWhite: 0.72, alpha: 1)
    static let field = NSColor(calibratedWhite: 1, alpha: 0.08)

    static func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = text, width: CGFloat? = nil) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.isSelectable = false
        if let width { label.preferredMaxLayoutWidth = width }
        return label
    }

    /// Filled button for the one main action on a screen.
    static func mainButton(_ title: String, color: NSColor = accent, width: CGFloat? = nil, action: @escaping () -> Void) -> KeyboardNavigableButton {
        let button = KeyboardNavigableButton(title: title, action: action)
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .foregroundColor: background, .font: NSFont.systemFont(ofSize: 15, weight: .semibold)
        ])
        button.layer?.backgroundColor = color.cgColor
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        button.widthAnchor.constraint(equalToConstant: width ?? ceil(button.attributedTitle.size().width) + 48).isActive = true
        return button
    }

    /// Plain text button for everything else.
    static func textButton(_ title: String, action: @escaping () -> Void) -> KeyboardNavigableButton {
        let button = KeyboardNavigableButton(title: title, action: action)
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .foregroundColor: secondaryText, .font: NSFont.systemFont(ofSize: 15)
        ])
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        button.widthAnchor.constraint(equalToConstant: ceil(button.attributedTitle.size().width) + 26).isActive = true
        return button
    }

    /// Buttons in a row, linked so Tab and the arrow keys move between them.
    static func buttonRow(_ buttons: [KeyboardNavigableButton]) -> NSStackView {
        let row = NSStackView(views: buttons)
        row.spacing = 4
        for (index, button) in buttons.enumerated() {
            button.previousKeyTarget = buttons[(index + buttons.count - 1) % buttons.count]
            button.nextKeyTarget = buttons[(index + 1) % buttons.count]
        }
        return row
    }
}

/// A single-line text field in a rounded box that lights up while it has focus.
@MainActor
final class BoxedField: NSTextField {
    let box = NSView()

    convenience init(text: String = "", label: String) {
        self.init(frame: .zero)
        stringValue = text
        setAccessibilityLabel(label)
        font = .systemFont(ofSize: 15)
        textColor = Theme.text
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
        cell?.isScrollable = true
        cell?.usesSingleLineMode = true
        box.wantsLayer = true
        box.layer?.backgroundColor = Theme.field.cgColor
        box.layer?.cornerRadius = 10
                box.layer?.borderWidth = 2
        highlight(false)
        translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(self)
        NSLayoutConstraint.activate([
            box.heightAnchor.constraint(equalToConstant: 44),
            leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
            trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
            centerYAnchor.constraint(equalTo: box.centerYAnchor)
        ])
    }

    var trimmed: String { stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func highlight(_ on: Bool) {
        box.layer?.borderColor = on ? Theme.accent.cgColor : NSColor.clear.cgColor
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { highlight(true) }
        return ok
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        highlight(false)
    }
}

// MARK: - Keyboard-driven controls

public final class KeyboardNavigableSegmentedControl: NSSegmentedControl {
    public weak var previousKeyTarget: NSResponder?
    public weak var nextKeyTarget: NSResponder?
    public var onReturnPressed: (() -> Void)?

    public override var acceptsFirstResponder: Bool { true }
    public override var canBecomeKeyView: Bool { true }

    public override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 48: // Tab
            let target = event.modifierFlags.contains(.shift) ? previousKeyTarget : nextKeyTarget
            if let target { window?.makeFirstResponder(target) } else { super.keyDown(with: event) }
        case 123, 126: selectedSegment = max(0, selectedSegment - 1)
        case 124, 125: selectedSegment = min(segmentCount - 1, selectedSegment + 1)
        case 36: onReturnPressed?()
        default:
            if let number = event.characters.flatMap({ Int($0) }), (1...segmentCount).contains(number) {
                selectedSegment = number - 1
            } else {
                super.keyDown(with: event)
            }
        }
    }
}

public final class KeyboardNavigableButton: NSButton {
    public weak var previousKeyTarget: NSResponder?
    public weak var nextKeyTarget: NSResponder?
    private var onPress: (() -> Void)?

    public override var acceptsFirstResponder: Bool { true }
    public override var canBecomeKeyView: Bool { true }

    convenience init(title: String, action: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        onPress = action
        target = self
        self.action = #selector(press)
        isBordered = false
        focusRingType = .none
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
    }

    @objc private func press() { onPress?() }

    public override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        // The main button is already filled, so its outline is white; text buttons get the accent color.
        if ok {
            layer?.borderColor = (layer?.backgroundColor == nil ? Theme.accent : .white).cgColor
            layer?.borderWidth = 2
        }
        return ok
    }

    public override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { layer?.borderWidth = 0 }
        return ok
    }

    public override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 48: // Tab
            let target = event.modifierFlags.contains(.shift) ? previousKeyTarget : nextKeyTarget
            if let target { window?.makeFirstResponder(target) } else { super.keyDown(with: event) }
        case 123 where previousKeyTarget is KeyboardNavigableButton: window?.makeFirstResponder(previousKeyTarget)
        case 124 where nextKeyTarget is KeyboardNavigableButton: window?.makeFirstResponder(nextKeyTarget)
        case 36, 49: if isEnabled { press() } // Return or Space
        default: super.keyDown(with: event)
        }
    }
}
