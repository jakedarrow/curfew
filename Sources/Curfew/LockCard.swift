import Cocoa

/// What the lock screen shows. It draws and reports what was chosen; the controller decides what happens.
@MainActor
final class LockCard: NSView, NSTextFieldDelegate {
    enum Screen {
        case home
        case ask
        case checking
        /// `retrying` is the decision being answered when the model didn't respond.
        case answer(ArbitrationResult, retrying: ArbitrationResult? = nil)
        case reply(ArbitrationResult)
        case reminder(saved: Bool)
        case emergency
        case sendingTestText
        case testTextSent(Bool)
    }

    enum EmergencyMode {
        case real(contact: String)
        case testText(contact: String)
        case testOnly
    }

    struct Actions {
        var sleep: () -> Void = {}
        var show: (Screen) -> Void = { _ in }
        var ask: (_ task: String, _ consequence: String, _ minutes: Int) -> Void = { _, _, _ in }
        var reply: (String) -> Void = { _ in }
        var accept: (ArbitrationResult) -> Void = { _ in }
        var remind: () -> Void = {}
        var emergency: (String) -> Void = { _ in }
    }

    static let minuteChoices = [5, 10, 15, 20]
    static let width: CGFloat = 520

    var actions = Actions()
    /// The request being discussed. It fills the form back in when asking again.
    var request: CurfewConversation?
    var emergencyMode = EmergencyMode.testOnly
    var now: () -> Date = { Date() }

    private var clockTimer: Timer?
    /// Fields and what Return does in each, for the screen showing now.
    private var submit: (() -> Void)?
    private var nextResponders: [NSTextField: NSResponder] = [:]
    private var previousResponders: [NSTextField: NSResponder] = [:]
    private var onType: (() -> Void)?

    // MARK: - Showing a screen

    func show(_ screen: Screen) {
        clockTimer?.invalidate()
        subviews.forEach { $0.removeFromSuperview() }
        submit = nil
        onType = nil
        nextResponders = [:]
        previousResponders = [:]

        let (stack, focus) = build(screen)
        stack.orientation = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.widthAnchor.constraint(equalToConstant: Self.width)
        ])
        DispatchQueue.main.async { [weak focus] in
            if let focus { focus.window?.makeFirstResponder(focus) }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { clockTimer?.invalidate() }
    }

    private func build(_ screen: Screen) -> (NSStackView, NSView?) {
        switch screen {
        case .home: return home()
        case .ask: return ask()
        case .checking: return waiting("Checking your request")
        case .sendingTestText: return waiting("Sending the test text")
        case .answer(let result, let earlier): return answer(result, retrying: earlier)
        case .reply(let result): return reply(result)
        case .reminder(let saved):
            return message(
                title: saved ? "Reminder set" : "Couldn't save the reminder",
                body: saved ? "It will come up tomorrow at 6 PM." : "Check that Curfew can use Reminders in System Settings, under Privacy & Security.",
                buttons: [Theme.mainButton("Sleep") { [weak self] in self?.actions.sleep() }, back()])
        case .emergency: return emergency()
        case .testTextSent(let sent):
            return message(title: sent ? "Test text sent" : "The test text didn't send", body: nil, buttons: [back()])
        }
    }

    // MARK: - Screens

    private func home() -> (NSStackView, NSView?) {
        let clock = Theme.label(timeText, size: 76, weight: .light)
        clock.font = .monospacedDigitSystemFont(ofSize: 76, weight: .light)
        keepCurrent(clock) { [weak self] in self?.timeText }

        let sleep = Theme.mainButton("Sleep", width: 220) { [weak self] in self?.actions.sleep() }
        let more = Theme.textButton("Ask for more time") { [weak self] in self?.actions.show(.ask) }
        let emergency = Theme.textButton("Emergency unlock") { [weak self] in self?.actions.show(.emergency) }
        let links = Theme.buttonRow([more, emergency])
        link([sleep, more, emergency])

        let until = Theme.label("Locked until \(Config.bedtimeEndFormatted)", size: 19, color: Theme.secondaryText)
        let stack = NSStackView(views: [clock, until, sleep, links])
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setCustomSpacing(48, after: until)
        stack.setCustomSpacing(12, after: sleep)
        return (stack, sleep)
    }

    /// Updates text that shows the time, until another screen is shown.
    private func keepCurrent(_ label: NSTextField, _ text: @escaping @MainActor () -> String?) {
        // Common modes, so it keeps up while a menu or alert is open.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak label] _ in
            MainActor.assumeIsolated {
                guard let label, let text = text(), label.stringValue != text else { return }
                label.stringValue = text
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        clockTimer = timer
    }

    private var timeText: String { now().formatted(date: .omitted, time: .shortened) }

    private func ask() -> (NSStackView, NSView?) {
        let task = field(request?.task ?? "", label: "What do you need to finish?")
        let consequence = field(request?.consequence ?? "", label: "What happens if it's not done tonight?")
        let minutes = KeyboardNavigableSegmentedControl(labels: Self.minuteChoices.map { "\($0) min" }, trackingMode: .selectOne, target: nil, action: nil)
        minutes.selectedSegment = request.flatMap { Self.minuteChoices.firstIndex(of: $0.requestedMinutes) } ?? 1
        minutes.segmentDistribution = .fillEqually
        minutes.controlSize = .large
        minutes.setAccessibilityLabel("How long?")

        let send = { [weak self] in
            guard let self else { return }
            // Point at the empty answer instead of sending half a request.
            guard !task.trimmed.isEmpty else { return self.focus(task) }
            guard !consequence.trimmed.isEmpty else { return self.focus(consequence) }
            self.actions.ask(task.trimmed, consequence.trimmed, Self.minuteChoices[max(0, minutes.selectedSegment)])
        }
        let ask = Theme.mainButton("Ask", action: send)
        let back = back()
        let row = Theme.buttonRow([ask, back])
        submit = send
        minutes.onReturnPressed = send
        link([task, consequence, minutes, ask, back])

        let stack = form(title: "Ask for more time", [
            question(task), question(consequence), labeled("How long?", minutes)
        ], row)
        return (stack, task)
    }

    private func waiting(_ text: String) -> (NSStackView, NSView?) {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.startAnimation(nil)
        let stack = NSStackView(views: [spinner, Theme.label(text, size: 17, color: Theme.secondaryText)])
        stack.alignment = .centerX
        stack.spacing = 16
        return (stack, nil)
    }

    private func answer(_ result: ArbitrationResult, retrying earlier: ArbitrationResult?) -> (NSStackView, NSView?) {
        let remind = Theme.textButton("Remind me tomorrow") { [weak self] in self?.actions.remind() }
        let again = Theme.textButton(result.isUnavailable ? "Try again" : "Ask again") { [weak self] in
            self?.actions.show(result.isUnavailable ? earlier.map { .reply($0) } ?? .ask : .reply(result))
        }
        let canAskAgain = result.isUnavailable || (result.round < 2 && (!result.isApproved || result.isCounterOffer))
        let main = result.isApproved
            ? Theme.mainButton("Start \(result.grantedMinutes) minutes") { [weak self] in self?.actions.accept(result) }
            : Theme.mainButton("Sleep") { [weak self] in self?.actions.sleep() }
        return message(title: result.decisionSummary, body: result.reasoning,
                       buttons: [main] + (canAskAgain ? [again] : []) + [remind, back()])
    }

    /// One more try. The question depends on what the answer was.
    private func reply(_ result: ArbitrationResult) -> (NSStackView, NSView?) {
        let title = result.isApproved ? "Why do you need \(request?.requestedMinutes ?? 20) minutes?" : "Why does it have to be tonight?"
        let answer = field(request?.appeal ?? "", label: title)
        let send = { [weak self] in
            guard let self else { return }
            guard !answer.trimmed.isEmpty else { return self.focus(answer) }
            self.actions.reply(answer.trimmed)
        }
        let ask = Theme.mainButton("Ask again", action: send)
        let back = Theme.textButton("Back") { [weak self] in self?.actions.show(.answer(result)) }
        let row = Theme.buttonRow([ask, back])
        submit = send
        link([answer, ask, back])
        return (form(title: title, [answer.box], row), answer)
    }

    private func emergency() -> (NSStackView, NSView?) {
        let reason = field("", label: "Reason")
        let send = { [weak self] in
            guard let self else { return }
            self.actions.emergency(reason.trimmed)
        }
        let heading: String, button: KeyboardNavigableButton?
        switch emergencyMode {
        case .real(let contact):
            heading = "This text goes to \(contact)"
            button = Theme.mainButton("Send and unlock", color: Theme.danger, action: send)
        case .testText(let contact):
            heading = "Test: this text goes only to \(contact)"
            button = Theme.mainButton("Send test text", color: Theme.danger, action: send)
        case .testOnly:
            heading = "Test: this text won't be sent"
            button = nil
        }
        let preview = Theme.label(message(reason: ""), size: 15, width: Self.width - 32)
        onType = { [weak self] in
            guard let self else { return }
            preview.stringValue = self.message(reason: reason.trimmed)
        }
        keepCurrent(preview) { [weak self] in self?.message(reason: reason.trimmed) }
        let bubble = NSView()
        bubble.wantsLayer = true
        bubble.layer?.backgroundColor = Theme.field.cgColor
        bubble.layer?.cornerRadius = 16
        bubble.layer?.cornerCurve = .continuous
        preview.translatesAutoresizingMaskIntoConstraints = false
        bubble.addSubview(preview)
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 16),
            preview.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -16),
            preview.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 13),
            preview.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -13)
        ])
        let buttons = [button, back()].compactMap { $0 }
        let row = Theme.buttonRow(buttons)
        if button != nil { submit = send }
        link([reason] + buttons)
        return (form(title: "Emergency unlock", [question(reason), labeled(heading, bubble)], row), reason)
    }

    private func message(reason: String) -> String {
        EmergencySMSBridge.currentMessage(reason: reason, conversation: request, at: now())
    }

    // MARK: - Pieces

    private func message(title: String, body: String?, buttons: [KeyboardNavigableButton]) -> (NSStackView, NSView?) {
        let row = Theme.buttonRow(buttons)
        let body = body.map { [Theme.label($0, size: 17, color: Theme.secondaryText, width: Self.width)] } ?? []
        let stack = form(title: title, body, row)
        if let first = body.first { stack.setCustomSpacing(12, after: stack.arrangedSubviews[0]); stack.setCustomSpacing(32, after: first) }
        return (stack, buttons.first)
    }

    private func form(title: String, _ views: [NSView], _ row: NSStackView) -> NSStackView {
        let stack = NSStackView(views: [Theme.label(title, size: 30, weight: .semibold, width: Self.width)] + views + [row])
        stack.alignment = .leading
        stack.spacing = 24
        stack.setCustomSpacing(32, after: views.last ?? row)
        views.forEach { $0.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return stack
    }

    private func field(_ text: String, label: String) -> BoxedField {
        let field = BoxedField(text: text, label: label)
        field.delegate = self
        return field
    }

    private func question(_ field: BoxedField) -> NSStackView {
        labeled(field.accessibilityLabel() ?? "", field.box)
    }

    private func labeled(_ text: String, _ view: NSView) -> NSStackView {
        let stack = NSStackView(views: [Theme.label(text, size: 15, color: Theme.secondaryText), view])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return stack
    }

    private func back() -> KeyboardNavigableButton {
        Theme.textButton("Back") { [weak self] in self?.actions.show(.home) }
    }

    // MARK: - Keyboard

    private func focus(_ view: NSView) { window?.makeFirstResponder(view) }

    /// Tab and Shift-Tab move through these in order and wrap around.
    private func link(_ views: [NSView]) {
        for (index, view) in views.enumerated() {
            let next = views[(index + 1) % views.count]
            let previous = views[(index + views.count - 1) % views.count]
            switch view {
            case let button as KeyboardNavigableButton: button.nextKeyTarget = next; button.previousKeyTarget = previous
            case let segments as KeyboardNavigableSegmentedControl: segments.nextKeyTarget = next; segments.previousKeyTarget = previous
            case let field as NSTextField: nextResponders[field] = next; previousResponders[field] = previous
            default: break
            }
        }
    }

    func controlTextDidChange(_ notification: Notification) { onType?() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let field = control as? NSTextField else { return false }
        switch selector {
        case #selector(NSResponder.insertTab(_:)): return nextResponders[field].map { window?.makeFirstResponder($0) ?? false } ?? false
        case #selector(NSResponder.insertBacktab(_:)): return previousResponders[field].map { window?.makeFirstResponder($0) ?? false } ?? false
        case #selector(NSResponder.insertNewline(_:)): submit?(); return true
        default: return false
        }
    }
}
