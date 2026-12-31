import Cocoa

/// Asks for more time on a website, or one more open. It can always be closed and never locks the Mac.
@MainActor
public final class DaytimeArbitrationModal: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    public static let shared = DaytimeArbitrationModal()
    private static let width: CGFloat = 440
    private static let minuteChoices = [1, 3, 5]

    private var window: KeyableLockWindow?
    private var domain = ""
    private var reason: String?
    private var readError: String?
    /// Set when the request is for one more open rather than more time.
    private var openKey: String?
    private var generation = UUID()
    private var taskField: BoxedField?
    private var minutesControl: KeyboardNavigableSegmentedControl?
    public var onClosed: (() -> Void)?

    /// `reason` says why the site or app is blocked; nil means it isn't. `readError` says why Curfew can't see the browser.
    public func present(for domain: String, reason: String?, readError: String? = nil, openKey: String? = nil) {
        close()
        self.domain = domain
        self.reason = reason
        self.readError = readError
        self.openKey = openKey
        let win = KeyableLockWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width + 56, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = "Curfew"
        win.appearance = NSAppearance(named: .darkAqua)
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.backgroundColor = Theme.background
        win.onEscapePressed = { [weak self] in self?.close() }
        win.onCommandQPressed = { [weak self] in self?.close() }
        window = win
        showForm()
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Contents

    /// `answer` is why the last request was turned down.
    private func showForm(task: String = "", minutes: Int = 0, answer: String? = nil) {
        let policy = WebsiteAccessManager.shared.policy
        let left = min(WebsitePolicy.maxAttemptsPerDay - policy.attemptCount,
                       policy.exceptionCount >= WebsitePolicy.maxExceptionsPerDay ? 0 : .max)
        let close = Theme.textButton("Close") { [weak self] in self?.close() }

        var views: [NSView] = [Theme.label(reason == nil ? "More time on \(domain)" : "\(domain) is paused", size: 24, weight: .semibold, width: Self.width)]
        if let line = answer ?? reason ?? readError { views.append(Theme.label(line, size: 15, color: Theme.secondaryText, width: Self.width)) }

        guard left > 0 else {
            if answer == nil { views.append(Theme.label("You can ask again tomorrow.", size: 15, color: Theme.secondaryText, width: Self.width)) }
            return setContent(views, buttons: [close], focus: close)
        }

        let field = BoxedField(text: task, label: "What do you need to do there?")
        field.delegate = self
        taskField = field
        let question = NSStackView(views: [Theme.label("What do you need to do there?", size: 15), field.box])
        question.orientation = .vertical
        question.alignment = .leading
        question.spacing = 8
        field.box.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        views.append(question)

        if openKey == nil {
            let control = KeyboardNavigableSegmentedControl(labels: Self.minuteChoices.map { "\($0) min" }, trackingMode: .selectOne, target: nil, action: nil)
            control.selectedSegment = minutes
            control.controlSize = .large
            control.setAccessibilityLabel("How long?")
            control.onReturnPressed = { [weak self] in self?.submit() }
            minutesControl = control
            views.append(control)
        } else {
            minutesControl = nil
        }

        let ask = Theme.mainButton(openKey == nil ? "Ask" : "Ask for one more open") { [weak self] in self?.submit() }
        let count = Theme.label("\(left) request\(left == 1 ? "" : "s") left today", size: 13, color: Theme.secondaryText)
        minutesControl?.nextKeyTarget = ask
        minutesControl?.previousKeyTarget = field
        setContent(views, buttons: [ask, close], trailing: count, focus: field)
        ask.previousKeyTarget = minutesControl ?? field
        close.nextKeyTarget = field
    }

    private func showChecking() {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        let row = NSStackView(views: [spinner, Theme.label("Checking your request", size: 15, color: Theme.secondaryText)])
        row.spacing = 12
        let close = Theme.textButton("Cancel") { [weak self] in self?.close() }
        setContent([row], buttons: [close], focus: close)
    }

    /// Replaces the window's contents and resizes it to fit, keeping its top edge in place.
    private func setContent(_ views: [NSView], buttons: [KeyboardNavigableButton], trailing: NSView? = nil, focus: NSView) {
        guard let window, let content = window.contentView else { return }
        content.subviews.forEach { $0.removeFromSuperview() }
        let row = Theme.buttonRow(buttons)
        if let trailing { row.addView(trailing, in: .trailing) }
        let stack = NSStackView(views: views + [row])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 20
        if views.count > 1, views[1] is NSTextField { stack.setCustomSpacing(8, after: views[0]) }
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.widthAnchor.constraint(equalToConstant: Self.width),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            row.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        let top = window.frame.maxY
        window.setContentSize(NSSize(width: Self.width + 56, height: stack.fittingSize.height + 48))
        window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: top))
        window.makeFirstResponder(focus)
    }

    // MARK: - Asking

    private func submit() {
        guard let task = taskField?.trimmed, let field = taskField else { return }
        let segment = max(0, minutesControl?.selectedSegment ?? 0)
        guard task.count >= 12, task.count <= 1000 else {
            if task.isEmpty { window?.makeFirstResponder(field) }
            else { showForm(task: task, minutes: segment, answer: task.count < 12 ? "Say a little more about what you'll do." : "That's too long. Keep it under 1,000 characters.") }
            return
        }
        let minutes = Self.minuteChoices[segment]
        let id = generation
        let target = domain, key = openKey
        showChecking()
        Task {
            let result = if let key {
                await WebsiteAccessManager.shared.requestOpen(name: target, key: key, task: task)
            } else {
                await WebsiteAccessManager.shared.request(domain: target, task: task, minutes: minutes)
            }
            guard self.generation == id, self.window != nil else { return }
            if result.isApproved { self.close() } else { self.showForm(task: task, minutes: segment, answer: result.reasoning) }
        }
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            submit()
            return true
        case #selector(NSResponder.insertTab(_:)):
            guard let minutesControl else { return false }
            return window?.makeFirstResponder(minutesControl) ?? false
        default:
            return false
        }
    }

    // MARK: - Window

    public func isShowing(_ domain: String) -> Bool { window != nil && self.domain == domain }

    /// Demo only: fills in and sends a request as if typed.
    func submitForDemo(_ task: String) {
        taskField?.stringValue = task
        submit()
    }

    public func renderPreview(to path: String) {
        guard let window else { return }
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-l", String(window.windowNumber), path]
        try? capture.run()
        capture.waitUntilExit()
    }

    public func close() {
        let wasOpen = window != nil
        generation = UUID()
        WebsiteAccessManager.shared.cancelRequest()
        window?.orderOut(nil)
        window = nil
        taskField = nil
        minutesControl = nil
        if wasOpen { onClosed?() }
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool { close(); return false }

    /// The window's contents, for tests that take pictures.
    var contentView: NSView? { window?.contentView }
}
