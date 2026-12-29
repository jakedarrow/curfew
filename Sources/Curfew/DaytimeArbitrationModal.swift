import Cocoa

/// A dismissible website request window, never a full-screen computer lock.
@MainActor
public final class DaytimeArbitrationModal: NSObject, NSWindowDelegate {
    public static let shared = DaytimeArbitrationModal()
    private var window: KeyableLockWindow?
    private var domain = ""
    /// Set when the request is for one more open rather than more time.
    private var openKey: String?
    private var usageLabel: NSTextField?
    private var generation = UUID()
    private var taskField: NSTextField?
    private var minutesControl: NSSegmentedControl?
    private var statusLabel: NSTextField?
    private var submitButton: NSButton?

    public func present(for domain: String, reason: String = "Your browsing session is paused.", openKey: String? = nil) {
        close()
        self.domain = domain
        self.openKey = openKey
        let win = KeyableLockWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 540), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = openKey == nil ? "Curfew · Website Limits" : "Curfew · Open Limits"
        win.appearance = NSAppearance(named: .darkAqua)
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.backgroundColor = NSColor(calibratedRed: 0.08, green: 0.07, blue: 0.15, alpha: 1)
        win.onEscapePressed = { [weak self] in self?.close() }
        win.onCommandQPressed = { [weak self] in self?.close() }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        win.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: win.contentView!.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: win.contentView!.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: win.contentView!.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: win.contentView!.bottomAnchor, constant: -24)
        ])
        func label(_ text: String, size: CGFloat = 13, bold: Bool = false) -> NSTextField {
            let view = NSTextField(wrappingLabelWithString: text)
            view.font = bold ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size)
            view.textColor = .white
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            return view
        }
        _ = label(openKey == nil ? "Time to step away" : "No opens left today", size: 24, bold: true)
        _ = label(reason, size: 14)
        usageLabel = label(usageText)
        _ = label("Take a walk, stretch, or make some tea. Your other apps and tabs remain available.")
        _ = label(openKey != nil
            ? "Need one more open for a specific task? Describe what you'll finish."
            : "Need this site for a specific task? Describe what you'll finish.", bold: true)
        let field = NSTextField()
        field.placeholderString = "Reply to the buyer collecting my desk today"
        field.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(field)
        field.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        taskField = field
        let duration = NSSegmentedControl(labels: ["1 minute", "3 minutes", "5 minutes"], trackingMode: .selectOne, target: nil, action: nil)
        duration.selectedSegment = 0
        duration.isHidden = openKey != nil
        stack.addArrangedSubview(duration)
        minutesControl = duration
        let status = label(openKey != nil
            ? "Your Mac's AI model reviews this. An approval gives exactly one more open."
            : "Requests are limited to three per day. Exceptions stay on this site and never extend bedtime.")
        statusLabel = status
        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.spacing = 12
        let leave = NSButton(title: "Back to Work / Take a Break", target: self, action: #selector(handleLeave))
        leave.bezelStyle = .rounded
        let submit = NSButton(title: openKey == nil ? "Request Task Access" : "Ask for One More Open", target: self, action: #selector(handleSubmit))
        submit.bezelStyle = .rounded
        submit.keyEquivalent = "\r"
        buttons.addArrangedSubview(leave)
        buttons.addArrangedSubview(submit)
        stack.addArrangedSubview(buttons)
        submitButton = submit
        window = win
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        win.makeFirstResponder(field)
    }

    private var usageText: String {
        let policy = WebsiteAccessManager.shared.policy
        return openKey != nil
            ? "\(policy.attemptCount)/3 requests and \(policy.exceptionCount)/2 approvals used today"
            : "\(domain) · \(policy.spentSeconds / 60)/20 minutes shared today · \(policy.exceptionCount)/2 task exceptions used"
    }

    public func isShowing(_ domain: String) -> Bool { window != nil && self.domain == domain }

    /// Demo only: fills in and sends a request as if typed.
    func submitForDemo(_ task: String) {
        taskField?.stringValue = task
        handleSubmit()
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
        generation = UUID()
        WebsiteAccessManager.shared.cancelRequest()
        window?.orderOut(nil)
        window = nil
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool { close(); return false }
    @objc private func handleLeave() { close() }

    @objc private func handleSubmit() {
        guard let task = taskField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), task.count >= 12, task.count <= 1000 else {
            statusLabel?.stringValue = "Describe a specific task in 12–1,000 characters."
            return
        }
        let minutes = [1, 3, 5][max(0, min(2, minutesControl?.selectedSegment ?? 0))]
        let id = generation
        let target = domain, key = openKey
        submitButton?.isEnabled = false
        taskField?.isEnabled = false
        minutesControl?.isEnabled = false
        statusLabel?.stringValue = "Reviewing your task… You can leave this window at any time."
        Task {
            let result = if let key {
                await WebsiteAccessManager.shared.requestOpen(name: target, key: key, task: task)
            } else {
                await WebsiteAccessManager.shared.request(domain: target, task: task, minutes: minutes)
            }
            guard self.generation == id, self.window != nil else { return }
            if result.isApproved {
                self.close()
            } else {
                self.statusLabel?.stringValue = result.reasoning
                self.usageLabel?.stringValue = self.usageText
                self.submitButton?.isEnabled = true
                self.taskField?.isEnabled = true
                self.minutesControl?.isEnabled = true
            }
        }
    }
}
