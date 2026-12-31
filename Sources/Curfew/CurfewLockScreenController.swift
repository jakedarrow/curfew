import Cocoa

public final class KeyableLockWindow: NSWindow {
    public var isPrimaryScreen: Bool = true
    public weak var primaryWindow: NSWindow?
    
    public override var canBecomeKey: Bool {
        // Only the primary window can become key to prevent secondary screens from stealing input focus
        return isPrimaryScreen
    }
    public override var canBecomeMain: Bool {
        return isPrimaryScreen
    }
    
    public var onEscapePressed: (() -> Void)?
    public var onCommandQPressed: (() -> Void)?
    
    // Intercept standard Cocoa cancel operation (sent by text fields on Escape)
    public override func cancelOperation(_ sender: Any?) {
        onEscapePressed?()
    }
    
    // Intercept keyboard equivalents BEFORE text views or controls consume them
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Escape key (keyCode 53)
        if event.keyCode == 53 {
            onEscapePressed?()
            return true
        }
        // Cmd+Q
        if event.keyCode == 12 && event.modifierFlags.contains(.command) {
            onCommandQPressed?()
            return true
        }
        // Cmd+W
        if event.keyCode == 13 && event.modifierFlags.contains(.command) {
            onEscapePressed?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    
    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscapePressed?()
            return
        }
        if event.keyCode == 12 && event.modifierFlags.contains(.command) {
            onCommandQPressed?()
            return
        }
        super.keyDown(with: event)
    }
    
    // Redirect clicks on secondary display to primary interactive window
    public override func mouseDown(with event: NSEvent) {
        if !isPrimaryScreen {
            primaryWindow?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            super.mouseDown(with: event)
        }
    }
}

// MARK: - Curfew Lock Screen Controller
@MainActor
public final class CurfewLockScreenController: NSObject {
    public static let shared = CurfewLockScreenController()

    // Window references
    private var lockWindows: [KeyableLockWindow] = []
    private var previewWindow: KeyableLockWindow?
    private weak var primaryWindowRef: KeyableLockWindow?

    // Mode States
    public private(set) var isLocked: Bool = false
    public private(set) var isTestMode: Bool = false
    public private(set) var isPreviewMode: Bool = false

    private var card: LockCard?
    private var screen = LockCard.Screen.home
    /// The latest request made during this lock; the emergency text includes it.
    private var conversation: CurfewConversation?
    /// Changes with every lock and every question, so an answer that arrives late is ignored.
    private var review = UUID()
    /// Reminders asked for during this lock, by task and consequence: false while saving, true once saved.
    private var reminders: [[String]: Bool] = [:]

    // Test Mode Auto-Dismiss Timer (runs on RunLoop .common mode; nil = untimed)
    private var testModeTimer: Timer?
    private var testModeSecondsRemaining: Int? = nil
    private weak var testModeLabel: NSTextField?

    // Callbacks
    public var onRequestApproved: ((_ result: ArbitrationResult) -> Void)?
    public var onEmergencyApproved: ((_ reason: String, _ conversation: CurfewConversation?) -> Void)?
    public var onExitTestModeRequested: (() -> Void)?
    public var onPreviewClosed: (() -> Void)?

    private override init() {
        super.init()
        observeScreenChanges()
    }

    // MARK: - Multi-Display Configuration Observer
    private func observeScreenChanges() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.isLocked else { return }
                print("[CurfewLockScreenController] Screen configuration changed. Re-laying out lock windows.")
                self.relayoutLockWindows()
            }
        }
    }

    // MARK: - Mode 1: Windowed Preview
    public func showWindowedPreview() {
        if isLocked { unlockAllScreens() }
        closePreview()

        isPreviewMode = true
        startOver()

        let win = KeyableLockWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 600),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Curfew Preview"
        win.appearance = NSAppearance(named: .darkAqua)
        win.center()
        win.isReleasedWhenClosed = false
        win.backgroundColor = Theme.background
        win.onEscapePressed = { [weak self] in self?.handleEscape() }
        win.onCommandQPressed = { NSApplication.shared.terminate(nil) }

        let card = makeCard(frame: win.contentView!.bounds)
        win.contentView?.addSubview(card)
        card.show(screen)

        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.previewWindow = win
    }

    public func closePreview() {
        let wasPreview = isPreviewMode
        isPreviewMode = false
        previewWindow?.close()
        previewWindow = nil
        if wasPreview { onPreviewClosed?() }
    }

    // MARK: - Mode 2 & 3: Full Screen Lock Mode
    public func lockAllScreens(isTestMode: Bool = false, autoDismissSeconds: Int? = nil) {
        guard !isLocked else { return }
        closePreview()
        
        self.isLocked = true
        self.isTestMode = isTestMode
        self.testModeSecondsRemaining = autoDismissSeconds
        startOver()
        
        dismissAllWindows()
        buildLockWindows()
        
        NSApp.activate(ignoringOtherApps: true)
        
        if isTestMode {
            startTestModeSafetyTimer(autoDismissSeconds: autoDismissSeconds)
            SafetyBypassManager.shared.startActiveOverlayMonitoring()
        }
    }
    
    public func unlockAllScreens() {
        guard isLocked || isPreviewMode else { return }
        self.isLocked = false
        self.isTestMode = false
        closePreview()
        stopTestModeSafetyTimer()
        SafetyBypassManager.shared.stopActiveOverlayMonitoring()
        dismissAllWindows()
    }
    
    public func emergencyUnlock() {
        print("[CurfewLockScreenController] Emergency unlock executing.")
        unlockAllScreens()
        onExitTestModeRequested?()
    }
    
    private func relayoutLockWindows() {
        let currentTestMode = self.isTestMode
        let currentAutoDismiss = self.testModeSecondsRemaining
        let currentScreen = self.screen
        dismissAllWindows()
        self.isTestMode = currentTestMode
        self.testModeSecondsRemaining = currentAutoDismiss
        self.screen = currentScreen
        buildLockWindows()
        if currentTestMode {
            startTestModeSafetyTimer(autoDismissSeconds: currentAutoDismiss)
        }
    }
    
    private func buildLockWindows() {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        
        // Find primary screen (containing origin 0,0 or first screen)
        let primaryScreen = screens.first(where: { $0.frame.origin == .zero }) ?? screens[0]
        
        // First create primary window
        let primaryWin = createLockWindow(for: primaryScreen, isPrimary: true)
        lockWindows.append(primaryWin)
        self.primaryWindowRef = primaryWin
        
        // Then create secondary backdrop windows
        for screen in screens where screen != primaryScreen {
            let secWin = createLockWindow(for: screen, isPrimary: false)
            secWin.primaryWindow = primaryWin
            lockWindows.append(secWin)
        }
        
        // Order windows
        for win in lockWindows {
            win.orderFrontRegardless()
        }
        primaryWin.makeKeyAndOrderFront(nil)
    }
    
    private func dismissAllWindows() {
        stopTestModeSafetyTimer()
        for win in lockWindows {
            win.orderOut(nil)
        }
        lockWindows.removeAll()
        primaryWindowRef = nil
        card = nil
    }
    
    // MARK: - Test Mode Auto-Dismiss Timer (.common RunLoop Mode)
    private func startTestModeSafetyTimer(autoDismissSeconds: Int?) {
        stopTestModeSafetyTimer()
        testModeSecondsRemaining = autoDismissSeconds
        updateTestModeLabelText()
        
        guard let seconds = autoDismissSeconds, seconds > 0 else {
            // Untimed test mode: No auto-dismiss timer! Stays active until user exits manually
            return
        }
        
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                guard let remaining = self.testModeSecondsRemaining else { return }
                let next = remaining - 1
                self.testModeSecondsRemaining = next
                self.updateTestModeLabelText()
                if next <= 0 {
                    print("[CurfewLockScreenController] Test mode auto-dismiss safety timer expired. Unlocking.")
                    self.stopTestModeSafetyTimer()
                    self.unlockAllScreens()
                    self.onExitTestModeRequested?()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.testModeTimer = timer
    }
    
    private func stopTestModeSafetyTimer() {
        testModeTimer?.invalidate()
        testModeTimer = nil
    }
    
    private func updateTestModeLabelText() {
        testModeLabel?.stringValue = testModeText
    }

    private var testModeText: String {
        testModeSecondsRemaining.map { String(format: "Test, ends in %d:%02d", max(0, $0) / 60, max(0, $0) % 60) } ?? "Test"
    }

    // MARK: - Window Creation Factory
    private func createLockWindow(for screen: NSScreen, isPrimary: Bool) -> KeyableLockWindow {
        let window = KeyableLockWindow(
            contentRect: screen.frame,
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false,
            screen: screen
        )

        window.isPrimaryScreen = isPrimary
        window.level = isTestMode ? .floating : .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = false
        window.onEscapePressed = { [weak self] in self?.handleEscape() }
        window.onCommandQPressed = { NSApplication.shared.terminate(nil) }

        let backdrop = NSVisualEffectView(frame: window.contentView!.bounds)
        backdrop.autoresizingMask = [.width, .height]
        backdrop.material = .hudWindow
        backdrop.state = .active
        backdrop.blendingMode = .behindWindow
        backdrop.wantsLayer = true
        backdrop.layer?.backgroundColor = Theme.background.withAlphaComponent(isTestMode ? 0.85 : 0.97).cgColor
        window.contentView?.addSubview(backdrop)

        if isPrimary {
            let card = makeCard(frame: backdrop.bounds)
            backdrop.addSubview(card)
            card.show(self.screen)
            if isTestMode { addTestBar(to: backdrop) }
        }
        return window
    }

    private func makeCard(frame: NSRect) -> LockCard {
        let card = LockCard(frame: frame)
        card.autoresizingMask = [.width, .height]
        card.request = conversation
        card.emergencyMode = !(isTestMode || isPreviewMode) ? .real(contact: Config.girlfriendContact)
            : testContact.map { .testText(contact: $0) } ?? .testOnly
        card.actions = LockCard.Actions(
            sleep: { [weak self] in self?.sleep() },
            show: { [weak self] in self?.show($0) },
            ask: { [weak self] in self?.ask(task: $0, consequence: $1, minutes: $2) },
            reply: { [weak self] in self?.reply($0) },
            accept: { [weak self] in self?.accept($0) },
            remind: { [weak self] in self?.remind() },
            emergency: { [weak self] in self?.emergency(reason: $0) }
        )
        self.card = card
        return card
    }

    private func addTestBar(to view: NSView) {
        let label = Theme.label(testModeText, size: 15, color: Theme.secondaryText)
        testModeLabel = label
        let end = Theme.textButton("End test") { [weak self] in self?.endTest() }
        let bar = NSStackView(views: [label, end])
        bar.spacing = 4
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            bar.topAnchor.constraint(equalTo: view.topAnchor, constant: 48)
        ])
    }

    // MARK: - Moving between screens
    private func startOver() {
        screen = .home
        conversation = nil
        review = UUID()
        reminders = [:]
    }

    private func show(_ next: LockCard.Screen) {
        screen = next
        card?.request = conversation
        card?.show(next)
    }

    private func handleEscape() {
        switch screen {
        case .home:
            if isPreviewMode { closePreview() } else if isTestMode { endTest() }
        case .checking, .sendingTestText:
            break // Let the review finish.
        case .reply(let result):
            show(.answer(result))
        case .ask, .answer, .reminder, .emergency, .testTextSent:
            show(.home)
        }
    }

    private func endTest() {
        unlockAllScreens()
        onExitTestModeRequested?()
    }

    // MARK: - What the buttons do
    private func ask(task: String, consequence: String, minutes: Int) {
        conversation = CurfewConversation(task: task, consequence: consequence, requestedMinutes: minutes)
        startReview(round: 1)
    }

    private func reply(_ text: String) {
        guard case .reply(let earlier) = screen else { return }
        conversation?.appeal = text
        startReview(round: 2, answering: earlier)
    }

    private func startReview(round: Int, answering earlier: ArbitrationResult? = nil) {
        guard let request = conversation else { return }
        let id = UUID()
        review = id
        show(.checking)
        Task { @MainActor [weak self] in
            let result = await IntentArbitrator.shared.evaluateWithAI(
                task: request.task,
                consequence: request.consequence,
                requestedMinutes: request.requestedMinutes,
                appealReason: request.appeal,
                round: round
            )
            guard let self, self.review == id else { return }
            if result.isUnavailable { return self.show(.answer(result, retrying: earlier)) }
            if result.isCounterOffer {
                self.conversation?.decision = .offered(minutes: result.grantedMinutes)
            } else if result.isApproved {
                self.conversation?.decision = .approved(minutes: result.grantedMinutes)
            } else {
                self.conversation?.decision = .declined
            }
            self.show(.answer(result))
        }
    }

    private func accept(_ result: ArbitrationResult) {
        unlockAllScreens()
        onRequestApproved?(result)
    }

    private func remind() {
        guard let request = conversation else { return }
        let key = [request.task, request.consequence]
        if let saved = reminders[key] {
            if saved { show(.reminder(saved: true)) }
            return
        }
        reminders[key] = false
        let id = review
        RemindersBridge.shared.createSmartNoReminder(taskTitle: request.task, notes: request.consequence) { saved in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.reminders[key] = saved ? true : nil
                guard self.review == id, case .answer = self.screen else { return }
                self.show(.reminder(saved: saved))
            }
        }
    }

    /// A number that is safe to text during tests: never the real contact.
    private var testContact: String? {
        EmergencySMSBridge.recipient(isTest: true)
    }

    private func emergency(reason: String) {
        // Tests must never text the real contact. They also don't unlock, so a test can't quietly bypass a real curfew.
        if isTestMode || isPreviewMode {
            guard let testContact else { return }
            show(.sendingTestText)
            EmergencySMSBridge.shared.sendEmergencyAlert(reason: reason, conversation: conversation, to: testContact) { accepted in
                Task { @MainActor [weak self] in
                    guard let self, case .sendingTestText = self.screen else { return }
                    self.show(.testTextSent(accepted))
                }
            }
            return
        }
        unlockAllScreens()
        onEmergencyApproved?(reason, conversation)
    }

    private func sleep() {
        if isTestMode || isPreviewMode {
            let alert = NSAlert()
            alert.messageText = "Put this Mac to sleep?"
            alert.informativeText = "This is a test. At bedtime, Sleep doesn't ask."
            alert.addButton(withTitle: "Sleep")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        triggerMacSleep()
    }

    // MARK: - Sleep
    public func triggerMacSleep() {
        let script = "tell application \"Finder\" to sleep"
        if let appleScript = NSAppleScript(source: script) {
            var error: NSDictionary?
            appleScript.executeAndReturnError(&error)
        }
    }
}
