import Cocoa

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    public static private(set) weak var shared: AppDelegate?
    
    private var statusItem: NSStatusItem!
    private var statusMenu: NSMenu!
    
    private var statusAndCurfewMenuItem: NSMenuItem!
    private var opensMenuItem: NSMenuItem!
    private var vacationMenuItem: NSMenuItem!
    private var taskCompleteMenuItem: NSMenuItem!
    private var emergencyResolvedMenuItem: NSMenuItem!
    private var untimedDevTestMenuItem: NSMenuItem!
    private var timedDevTestMenuItem: NSMenuItem!
    
    private var isSimulatingCurfew: Bool = false
    private var isCurfewManuallySuppressed: Bool = false
    private var testModeDuration: Int? = nil // nil = untimed
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            let img = NSImage(systemSymbolName: "hourglass", accessibilityDescription: "Curfew")
            img?.isTemplate = true
            button.image = img
            button.imagePosition = .imageOnly
        }
        
        isSimulatingCurfew = Config.debugForceCurfewActive
        
        buildMenu()
        setupApplicationMainMenu()
        
        // Start Safety Bypass Manager (Carbon global hotkeys, hot corner, file watcher)
        SafetyBypassManager.shared.start()
        SafetyBypassManager.shared.onEmergencyUnlock = { [weak self] source in
            self?.emergencyUnlockTriggered(source: source)
        }
        
        // Start Tracker & Local Bridge
        AppTracker.shared.start()
        LocalBridgeServer.shared.start()
        PhoneRequestServer.shared.startIfPaired()
        HealthContextBridge.shared.start()
        
        // App Change & Screen-Time Ticks
        AppTracker.shared.onAppChanged = { [weak self] _ in
            self?.updateMenuState()
        }
        
        AppTracker.shared.onHeartbeat = { [weak self] in
            self?.updateMenuState()
        }
        
        // Pre-Lock Warning Event
        AppTracker.shared.onPreLockWarning = { [weak self] minutesLeft in
            FloatingHUDController.shared.showPreLockWarning(minutesRemaining: minutesLeft)
            self?.updateMenuState()
        }
        
        AppTracker.shared.onSystemWoke = { [weak self] in
            // Clear manual suppression on wake-up
            self?.isCurfewManuallySuppressed = false
            self?.updateMenuState()
        }
        
        // Timed Focus Chime
        ChimeTimerManager.shared.onTick = { [weak self] seconds in
            FloatingHUDController.shared.updateTime(seconds: seconds)
            self?.updateMenuState()
        }
        
        ChimeTimerManager.shared.onSessionEnded = { [weak self] in
            FloatingHUDController.shared.hide()
            StorageManager.shared.update { state in
                state.focusModeActive = false
            }
            self?.updateMenuState()
        }
        
        ChimeTimerManager.shared.onSessionExpired = { [weak self] expiredTask in
            FloatingHUDController.shared.hide()
            SessionLedgerManager.shared.recordExtensionCompleted(taskTitle: expiredTask, minutes: 0, early: false)
            StorageManager.shared.update { state in
                state.focusModeActive = false
            }
            
            self?.updateMenuState()
        }
        
        // HUD Actions
        FloatingHUDController.shared.onTaskCompleteClicked = { [weak self] in
            self?.taskCompleteAction()
        }
        
        FloatingHUDController.shared.onEmergencyResolveClicked = { [weak self] in
            self?.emergencyResolvedAction()
        }
        
        // Curfew In-Card Callbacks
        CurfewLockScreenController.shared.onRequestApproved = { [weak self] result in
            let secs = result.grantedSeconds > 0 ? result.grantedSeconds : result.grantedMinutes * 60
            CurfewLockScreenController.shared.unlockAllScreens()
            ChimeTimerManager.shared.startSession(seconds: secs, taskName: result.taskTitle)
            FloatingHUDController.shared.show(taskName: result.taskTitle, initialSeconds: secs)
            
            StorageManager.shared.update { s in
                s.focusModeActive = true
                s.currentSessionName = result.taskTitle
                s.consecutiveBypassesTonight += 1
            }
            self?.updateMenuState()
        }
        
        CurfewLockScreenController.shared.onEmergencyApproved = { [weak self] typedReason, conversation in
            EmergencySMSBridge.shared.sendEmergencyAlert(reason: typedReason, conversation: conversation)
            let reason = typedReason.isEmpty ? (conversation?.task ?? "No reason given") : typedReason
            CurfewLockScreenController.shared.unlockAllScreens()
            
            FloatingHUDController.shared.showEmergency()
            
            StorageManager.shared.update { s in
                s.focusModeActive = true
                s.currentSessionName = "Emergency Override: \(reason)"
            }
            self?.updateMenuState()
        }
        
        CurfewLockScreenController.shared.onExitTestModeRequested = { [weak self] in
            self?.isSimulatingCurfew = false
            self?.testModeDuration = nil
            self?.isCurfewManuallySuppressed = true
            CurfewLockScreenController.shared.unlockAllScreens()
            self?.updateMenuState()
        }
        
        updateMenuState()
    }
    
    private func buildMenu() {
        statusMenu = NSMenu()
        
        statusAndCurfewMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        statusAndCurfewMenuItem.isEnabled = false
        statusMenu.addItem(statusAndCurfewMenuItem)

        func add(_ title: String, _ action: Selector, key: String = "", to menu: NSMenu) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            menu.addItem(item)
            return item
        }

        // Shown only while a task or an emergency unlock is running
        taskCompleteMenuItem = add("Done", #selector(taskCompleteAction), key: "d", to: statusMenu)
        emergencyResolvedMenuItem = add("Lock", #selector(emergencyResolvedAction), key: "e", to: statusMenu)
        statusMenu.addItem(.separator())

        opensMenuItem = NSMenuItem(title: "Opens Left Today", action: nil, keyEquivalent: "")
        opensMenuItem.submenu = NSMenu()
        opensMenuItem.isHidden = true
        statusMenu.addItem(opensMenuItem)
        _ = add("Ask for a Website…", #selector(websiteLimitsAction), to: statusMenu)
        vacationMenuItem = add("Vacation…", #selector(vacationAction), to: statusMenu)
        _ = add("Pair iPhone…", #selector(pairPhoneAction), to: statusMenu)
        statusMenu.addItem(.separator())

        let testing = NSMenu()
        _ = add("Preview in a Window", #selector(openSandboxPreview), key: "p", to: testing)
        untimedDevTestMenuItem = add("Lock Screen", #selector(toggleUntimedDevTestMode), key: "t", to: testing)
        timedDevTestMenuItem = add("Lock Screen for 5 Minutes", #selector(toggle5MinDevTestMode), key: "T", to: testing)
        _ = add("Bedtime Warning", #selector(simulatePreLockWarningAction), key: "w", to: testing)
        _ = add("10-Second Timer", #selector(startFastCountdownTest), to: testing)
        testing.addItem(.separator())
        // The way out if the lock screen itself is broken.
        let unlock = add("Force Unlock", #selector(manualEmergencyUnlockAction), key: "\u{1b}", to: testing)
        unlock.keyEquivalentModifierMask = [.command, .shift]
        let testingItem = NSMenuItem(title: "Test", action: nil, keyEquivalent: "")
        testingItem.submenu = testing
        statusMenu.addItem(testingItem)

        statusItem.menu = statusMenu
    }
    
    private func setupApplicationMainMenu() {
        let mainMenu = NSMenu()
        
        // App Menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Curfew", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)
        
        // Edit Menu (Essential for standard Cocoa editing: Cmd+A, Cmd+C, Cmd+V, Cmd+X, Cmd+Z)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        
        NSApplication.shared.mainMenu = mainMenu
    }
    
    @objc private func websiteLimitsAction() {
        WebsiteAccessManager.shared.presentRequest()
    }

    @objc private func vacationAction() {
        VacationWindow.present()
        updateMenuState()
    }

    @objc private func pairPhoneAction() {
        guard let link = PhoneRequestServer.shared.pair() else { return }
        PhonePairingWindow.shared.present(link: link)
    }

    private func updateOpensMenu() {
        let lines = WebsiteAccessManager.shared.opensSummary
        guard let menu = opensMenuItem.submenu, menu.items.map(\.title) != lines else { return }
        opensMenuItem.isHidden = lines.isEmpty
        menu.items = lines.map {
            let item = NSMenuItem(title: $0, action: nil, keyEquivalent: "")
            item.isEnabled = false
            return item
        }
    }

    func updateMenuState() {
        updateOpensMenu()
        vacationMenuItem.title = VacationWindow.menuTitle
        let chime = ChimeTimerManager.shared
        let state = StorageManager.shared.state
        let isEmergencyActive = state.focusModeActive && state.currentSessionName.starts(with: "Emergency Override")
        
        // Weeknights on every network, unless you're on vacation
        let now = Date()
        let isVacation = Bedtime.isVacation(at: now)
        let isWeekendNight = Config.isWeekendNight(for: now)
        
        let realCurfew = Bedtime.isOn(at: now)
        
        // Avoid infinite re-lock loop if curfew was manually suppressed by emergency override or test exit
        let isCurfew = (realCurfew && !isCurfewManuallySuppressed) || isSimulatingCurfew
        
        // Global Lock Screen Overlay Controller
        if isCurfew && !chime.isSessionActive && !isEmergencyActive {
            CurfewLockScreenController.shared.lockAllScreens(isTestMode: isSimulatingCurfew, autoDismissSeconds: testModeDuration)
        } else if !CurfewLockScreenController.shared.isPreviewMode {
            CurfewLockScreenController.shared.unlockAllScreens()
        }
        
        // Top Bar Icon / Text (Native SF Symbols)
        if isEmergencyActive {
            let img = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Emergency")
            img?.isTemplate = true
            statusItem.button?.image = img
            statusItem.button?.imagePosition = .imageLeading
            statusItem.button?.title = " Unlocked"
        } else if chime.isSessionActive {
            let mins = chime.secondsRemaining / 60
            let secs = chime.secondsRemaining % 60
            let timeStr = String(format: "%d:%02d", mins, secs)
            let img = NSImage(systemSymbolName: "timer", accessibilityDescription: "Active Focus Task")
            img?.isTemplate = true
            statusItem.button?.image = img
            statusItem.button?.imagePosition = .imageLeading
            statusItem.button?.title = " \(timeStr)"
        } else if isCurfew {
            let img = NSImage(systemSymbolName: "moon.zzz.fill", accessibilityDescription: "Curfew Active")
            img?.isTemplate = true
            statusItem.button?.image = img
            statusItem.button?.imagePosition = isSimulatingCurfew ? .imageLeading : .imageOnly
            statusItem.button?.title = isSimulatingCurfew ? " Test" : ""
        } else {
            let img = NSImage(systemSymbolName: "hourglass", accessibilityDescription: "Curfew")
            img?.isTemplate = true
            statusItem.button?.image = img
            statusItem.button?.imagePosition = .imageOnly
            statusItem.button?.title = ""
        }
        

        
        let status: String
        if isEmergencyActive {
            status = "Emergency unlock"
        } else if chime.isSessionActive {
            status = "\(chime.currentTaskName), \(String(format: "%d:%02d", chime.secondsRemaining / 60, chime.secondsRemaining % 60)) left"
        } else if isSimulatingCurfew {
            status = "Testing the lock screen"
        } else if isCurfew {
            status = "Locked until \(Config.bedtimeEndFormatted)"
        } else if isVacation || isWeekendNight {
            status = "No bedtime tonight"
        } else if isCurfewManuallySuppressed {
            status = "Unlocked for tonight"
        } else {
            status = "Bedtime at \(Config.bedtimeStartFormatted)"
        }
        statusAndCurfewMenuItem.title = status

        untimedDevTestMenuItem.state = (isSimulatingCurfew && testModeDuration == nil) ? .on : .off
        timedDevTestMenuItem.state = (isSimulatingCurfew && testModeDuration != nil) ? .on : .off
        
        // Context-sensitive actions
        emergencyResolvedMenuItem.isHidden = !isEmergencyActive
        taskCompleteMenuItem.isHidden = !chime.isSessionActive
    }
    
    // MARK: - Actions
    @objc private func openSandboxPreview() {
        CurfewLockScreenController.shared.showWindowedPreview()
    }
    
    @objc private func toggleUntimedDevTestMode() {
        isCurfewManuallySuppressed = false
        if isSimulatingCurfew && testModeDuration == nil {
            isSimulatingCurfew = false
            testModeDuration = nil
        } else {
            isSimulatingCurfew = true
            testModeDuration = nil
        }
        updateMenuState()
    }
    
    @objc private func toggle5MinDevTestMode() {
        isCurfewManuallySuppressed = false
        if isSimulatingCurfew && testModeDuration != nil {
            isSimulatingCurfew = false
            testModeDuration = nil
        } else {
            isSimulatingCurfew = true
            testModeDuration = 300 // 5 minutes
        }
        updateMenuState()
    }
    
    @objc private func simulatePreLockWarningAction() {
        FloatingHUDController.shared.showPreLockWarning(minutesRemaining: 1)
    }
    
    @objc private func startFastCountdownTest() {
        let task = "Test"
        CurfewLockScreenController.shared.unlockAllScreens()
        ChimeTimerManager.shared.startSession(seconds: 10, taskName: task)
        FloatingHUDController.shared.show(taskName: task, initialSeconds: 10)
        StorageManager.shared.update { s in
            s.focusModeActive = true
            s.currentSessionName = task
        }
        updateMenuState()
    }
    
    @objc private func manualEmergencyUnlockAction() {
        emergencyUnlockTriggered(source: "Menu Bar Emergency Unlock Action")
    }
    
    private func emergencyUnlockTriggered(source: String) {
        print("[AppDelegate] Emergency unlock handled from: \(source)")
        isSimulatingCurfew = false
        isCurfewManuallySuppressed = true
        CurfewLockScreenController.shared.emergencyUnlock()
        FloatingHUDController.shared.hide()
        updateMenuState()
    }
    
    @objc private func taskCompleteAction() {
        let taskName = StorageManager.shared.state.currentSessionName
        FloatingHUDController.shared.hide()
        ChimeTimerManager.shared.markDoneEarly()
        SessionLedgerManager.shared.recordExtensionCompleted(taskTitle: taskName, minutes: 0, early: true)
        StorageManager.shared.update { s in
            s.focusModeActive = false
        }
        updateMenuState()
    }
    
    @objc private func emergencyResolvedAction() {
        FloatingHUDController.shared.hide()
        StorageManager.shared.update { s in
            s.focusModeActive = false
            s.currentSessionName = "Deep Focus"
        }
        updateMenuState()
    }
    

}

// Entry Point
@MainActor
func runMain() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    if CommandLine.arguments.contains("--install-startup") {
        do { try StartupService.install(); print("Installed login service; not activated.") }
        catch { FileHandle.standardError.write(Data("Startup install failed: \(error)\n".utf8)); exit(1) }
        return
    }
    if CommandLine.arguments.contains("--activate-startup") {
        do { try StartupService.install(); try StartupService.start(); print("Startup service activated.") }
        catch { FileHandle.standardError.write(Data("Startup activation failed: \(error)\n".utf8)); exit(1) }
        return
    }
    if let index = CommandLine.arguments.firstIndex(of: "--check-browser-access"),
       CommandLine.arguments.count > index + 1 {
        let browser = CommandLine.arguments[index + 1]
        let url = BrowserMonitor.shared.getActiveURL(for: browser)
        let result: [String: String] = [
            "browser": browser,
            "status": url == nil ? "unavailable" : "connected",
            "monitoredSite": url.flatMap(WebsitePolicy.domain(for:)) ?? "none",
            "error": BrowserMonitor.shared.lastReadError ?? ""
        ]
        if let data = try? JSONSerialization.data(withJSONObject: result),
           let text = String(data: data, encoding: .utf8) { print(text) }
        return
    }
    if let index = CommandLine.arguments.firstIndex(of: "--render-website-preview"),
       CommandLine.arguments.count > index + 1 {
        // A safe UI smoke test: no tracker, bridge, bedtime overlay or timers are started.
        DaytimeArbitrationModal.shared.present(for: "facebook.com/marketplace", reason: "You can browse again in 3 minutes.")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            DaytimeArbitrationModal.shared.renderPreview(to: CommandLine.arguments[index + 1])
            app.terminate(nil)
        }
        app.run()
        return
    }
    if CommandLine.arguments.contains("--preview-curfew") {
        // Standalone windowed preview: no tracker, bridge, bedtime lock or login service.
        app.setActivationPolicy(.regular)
        CurfewLockScreenController.shared.onPreviewClosed = { app.terminate(nil) }
        CurfewLockScreenController.shared.showWindowedPreview()
        app.run()
        return
    }
    if let index = CommandLine.arguments.firstIndex(of: "--preview-website"),
       CommandLine.arguments.count > index + 1 {
        // Standalone website-limit modal preview using an isolated state directory.
        app.setActivationPolicy(.regular)
        WebsiteAccessManager.demo = (URL(fileURLWithPath: CommandLine.arguments[index + 1]), OpenLimits(sites: [:], apps: [:]))
        DaytimeArbitrationModal.shared.onClosed = { app.terminate(nil) }
        DaytimeArbitrationModal.shared.present(for: "example.com", reason: "You can browse again in 3 minutes.")
        app.run()
        return
    }
    if OpenLimitDemo.runIfRequested(app: app) { return }
    do {
        try StartupService.install()
        if ProcessInfo.processInfo.environment[StartupService.managedEnvironmentKey] != "1" {
            try StartupService.start()
            return
        }
    } catch {
        FileHandle.standardError.write(Data("[Curfew] Startup supervision failed: \(error)\n".utf8))
        // Continue enforcing rather than silently exiting if launchd is unavailable.
    }
    MainLoopWatchdog.shared.start()
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}

runMain()
