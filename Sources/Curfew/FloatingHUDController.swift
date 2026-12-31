import Cocoa

/// The small bar at the top of the screen: time left, what it's for, and one button.
@MainActor
public final class FloatingHUDController: NSObject {
    public static let shared = FloatingHUDController()

    private enum Mode { case task, emergency, warning, website }

    private var window: NSPanel?
    private var bar: NSView?
    private var timeLabel: NSTextField?
    private var textLabel: NSTextField?
    private var button: NSButton?
    private var onPress: (() -> Void)?
    private var mode = Mode.task
    private var warningDismissTimer: Timer?

    public var onTaskCompleteClicked: (() -> Void)?
    public var onEmergencyResolveClicked: (() -> Void)?

    public private(set) var isDomainQuotaMode: Bool = false
    public var windowNumber: Int? { window?.windowNumber }

    private override init() { super.init() }

    // MARK: - What it shows

    public func show(taskName: String, initialSeconds: Int) {
        present(.task, seconds: initialSeconds, text: taskName, button: "Done") { [weak self] in self?.onTaskCompleteClicked?() }
    }

    public func showEmergency() {
        present(.emergency, text: "Emergency unlock", button: "Lock") { [weak self] in self?.onEmergencyResolveClicked?() }
    }

    public func showPreLockWarning(minutesRemaining: Int) {
        present(.warning, text: "Your Mac locks in \(minutesRemaining) minute\(minutesRemaining == 1 ? "" : "s")", button: "OK") { [weak self] in self?.hide() }
        let timer = Timer(timeInterval: 15.0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                if self?.mode == .warning { self?.hide() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        warningDismissTimer = timer
    }

    public func showWebsiteQuota(domain: String, secondsRemaining: Int, opens: String? = nil) {
        guard mayShowWebsite else { return }
        present(.website, seconds: secondsRemaining, text: [domain, opens].compactMap { $0 }.joined(separator: " · "), button: "Done") {
            WebsiteAccessManager.shared.endSession()
        }
    }

    /// For a site or app that has an open limit but no time budget.
    public func showOpens(name: String, summary: String) {
        guard mayShowWebsite else { return }
        present(.website, text: "\(name) · \(summary)", button: "Done") { WebsiteAccessManager.shared.finishOpen() }
    }

    /// An emergency unlock or a running task keeps the bar to itself.
    private var mayShowWebsite: Bool {
        !(mode == .emergency && window?.isVisible == true) && !ChimeTimerManager.shared.isSessionActive
    }

    public func updateTime(seconds: Int) {
        guard mode == .task || mode == .website else { return }
        timeLabel?.stringValue = Self.time(seconds)
        timeLabel?.textColor = seconds < 60 ? Theme.danger : Theme.accent
    }

    public func hide() {
        warningDismissTimer?.invalidate()
        warningDismissTimer = nil
        isDomainQuotaMode = false
        window?.orderOut(nil)
    }

    private static func time(_ seconds: Int) -> String {
        String(format: "%d:%02d", max(0, seconds) / 60, max(0, seconds) % 60)
    }

    // MARK: - Window

    private func present(_ mode: Mode, seconds: Int? = nil, text: String, button title: String, action: @escaping () -> Void) {
        warningDismissTimer?.invalidate()
        self.mode = mode
        isDomainQuotaMode = mode == .website
        prepareWindow()
        timeLabel?.isHidden = seconds == nil
        if let seconds { updateTime(seconds: seconds) }
        textLabel?.stringValue = text
        textLabel?.toolTip = text
        button?.title = title
        onPress = action
        fitAndShow()
    }

    /// macOS can leave a long-lived panel pinned to one desktop despite `.canJoinAllSpaces`, so it
    /// never appears over a full-screen app. A new panel joins every Space, so rebuild it each time
    /// it reappears, or if it's showing somewhere the user isn't looking.
    private func prepareWindow() {
        if let window, window.isVisible, window.isOnActiveSpace { return }
        window?.orderOut(nil)
        createWindow()
    }

    /// Sizes the bar to its content and centers it at the top of the main display.
    private func fitAndShow() {
        guard let window, let bar else { return }
        let size = bar.fittingSize
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let area = screen.visibleFrame
            window.setFrame(NSRect(x: (area.midX - size.width / 2).rounded(), y: area.maxY - size.height - 12, width: size.width, height: size.height), display: true)
        } else {
            window.setContentSize(size)
        }
        window.orderFrontRegardless()
    }

    private func createWindow() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 44),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true

        let bar = NSView(frame: panel.contentView!.bounds)
        bar.autoresizingMask = [.width, .height]
        bar.wantsLayer = true
        bar.layer?.backgroundColor = Theme.background.withAlphaComponent(0.94).cgColor
        bar.layer?.cornerRadius = 22
        bar.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        bar.layer?.borderWidth = 1
        panel.contentView?.addSubview(bar)

        let time = NSTextField(labelWithString: "")
        time.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        time.textColor = Theme.accent
        let text = NSTextField(labelWithString: "")
        text.font = .systemFont(ofSize: 14)
        text.textColor = Theme.text
        text.lineBreakMode = .byTruncatingTail
        text.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true
        let button = NSButton(title: "", target: self, action: #selector(pressed))
        button.bezelStyle = .rounded

        let row = NSStackView(views: [time, text, button])
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 18),
            row.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -10),
            row.topAnchor.constraint(equalTo: bar.topAnchor),
            row.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            row.heightAnchor.constraint(equalToConstant: 44)
        ])

        self.bar = bar
        timeLabel = time
        textLabel = text
        self.button = button
        window = panel
    }

    /// The bar itself, for tests that take pictures.
    var contentView: NSView? { bar }

    @objc private func pressed() { onPress?() }
}
