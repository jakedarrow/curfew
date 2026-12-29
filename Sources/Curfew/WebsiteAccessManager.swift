import Cocoa

/// Separate from ChimeTimerManager: a website grant can never unlock the computer.
@MainActor
public final class WebsiteAccessManager {
    public static let shared = WebsiteAccessManager()
    /// Previews and demos set this before first use, so they never touch the real counts.
    public static var demo: (directory: URL, limits: OpenLimits)?
    private let file: URL
    private let opensFile: URL
    public let limits: OpenLimits
    public private(set) var opens: OpenLimitPolicy
    /// What was blocked last, so the menu's request window asks about the right thing.
    private var lastBlocked: (name: String, openKey: String?)?
    /// What's in front now, so Done can end its open.
    private var currentOpenKeys: Set<String> = []
    public private(set) var policy: WebsitePolicy
    private var lastTick = Date()
    private var lastSave = Date.distantPast
    private var lastDiagnosticSave = Date.distantPast
    private var blockedTarget: (app: String, url: String, placeholder: String, domain: String)?
    private var placeholderFile: URL
    private var pendingRequest: UUID?
    public private(set) var currentDomain: String?
    public var isCurfew: Bool { Config.isWithinWeeknightCurfewWindow() }

    private static let pausePage = """
    <!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>Curfew · Take a break</title><style>html{color-scheme:dark;background:#151329;color:#fff;font:18px system-ui}body{max-width:560px;margin:16vh auto;padding:32px;line-height:1.6}h1{font-size:32px}p{color:#c5c2da}</style>
    <h1>Time to step away.</h1><p>This website is paused by Curfew. Your other tabs and apps are available.</p>
    <p>Stand up, stretch, take a walk, or make some tea. For a specific task, use Curfew's website request window or the menu bar's Website Limits item.</p>
    </html>
    """

    private init() {
        let dir = Self.demo?.directory ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/curfew")
        limits = Self.demo?.limits ?? Config.openLimits
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("website_state.json")
        opensFile = dir.appendingPathComponent("open_limits_state.json")
        opens = (try? JSONDecoder().decode(OpenLimitPolicy.self, from: Data(contentsOf: opensFile))) ?? OpenLimitPolicy()
        placeholderFile = dir.appendingPathComponent("website-blocked.html")
        if let data = try? Data(contentsOf: file), let loaded = try? JSONDecoder().decode(WebsitePolicy.self, from: data) {
            policy = loaded
        } else { policy = WebsitePolicy() }
        // Preserve usage already collected by the previous per-domain system on first launch.
        if Self.demo == nil, !FileManager.default.fileExists(atPath: file.path) {
            policy.refresh(now: Date())
            policy.spentSeconds = StorageManager.shared.state.domainSecondsSpentToday.values.reduce(0, +)
        }
        policy.refresh(now: Date())
        opens.refresh(now: Date())
        save()
        try? Self.pausePage.write(to: placeholderFile, atomically: true, encoding: .utf8)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(policy) { try? data.write(to: file, options: .atomic) }
        if !limits.isEmpty, let data = try? JSONEncoder().encode(opens) { try? data.write(to: opensFile, options: .atomic) }
        lastSave = Date()
    }

    /// "youtube.com: 2 of 5 opens left" for every limited site and app.
    public var opensSummary: [String] {
        limits.keys.compactMap { key in
            limits.limit(for: key).map { "\(OpenLimits.name(of: key)): \(opens.summary(for: key, limit: $0))" }
        }
    }

    private func openBlockReason(_ key: String?, now: Date) -> String? {
        guard let key, let limit = limits.limit(for: key) else { return nil }
        return opens.blockReason(for: key, limit: limit, now: now)
    }

    /// Counts the open. Call only once nothing else blocks it, so a blocked attempt never uses one.
    private func useOpen(_ key: String?, now: Date) {
        guard let key, let limit = limits.limit(for: key) else { return }
        let before = opens.records[key]?.used
        opens.use(key, limit: limit, now: now)
        currentOpenKeys.insert(key)
        if opens.records[key]?.used != before { save() } // A new open is saved at once.
    }

    /// Checks a limited app. Returns true if it was blocked.
    private func tickApp(_ app: String, bundleID: String, now: Date) -> Bool {
        guard let key = limits.appKey(name: app, bundleID: bundleID), let limit = limits.limit(for: key) else { return false }
        if let reason = openBlockReason(key, now: now) {
            lastBlocked = (app, key)
            if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == bundleID { front.hide() }
            // Re-presenting would clear a request the user is typing.
            if !DaytimeArbitrationModal.shared.isShowing(app) {
                DaytimeArbitrationModal.shared.present(for: app, reason: reason, openKey: key)
            }
            return true
        }
        useOpen(key, now: now)
        FloatingHUDController.shared.showOpens(name: app, summary: opens.summary(for: key, limit: limit))
        return false
    }

    public func tick(app: String, bundleID: String = "") {
        let now = Date()
        let seconds = min(2, max(0, Int(now.timeIntervalSince(lastTick).rounded())))
        lastTick = now
        let old = policy
        policy.refresh(now: now)
        opens.refresh(now: now)
        currentOpenKeys = []
        defer {
            if old.spentSeconds != policy.spentSeconds || now.timeIntervalSince(lastSave) >= 5 || old.exceptionUntil != policy.exceptionUntil || old.cooldownUntil != policy.cooldownUntil || old.day != policy.day { save() }
        }
        let isBrowser = BrowserMonitor.shared.isBrowserApp(app)
        let url = isBrowser ? BrowserMonitor.shared.getActiveURL(for: app) : nil
        if now.timeIntervalSince(lastDiagnosticSave) >= 5 {
            let diagnostic: [String: Any] = [
                "updatedAt": ISO8601DateFormatter().string(from: now),
                "app": app,
                "browserDetected": isBrowser,
                "urlReadable": url != nil,
                "monitoredSite": url.flatMap(WebsitePolicy.domain(for:)) ?? "none",
                "error": isBrowser ? (BrowserMonitor.shared.lastReadError ?? "") : "",
                "spentSeconds": policy.spentSeconds
            ]
            if let data = try? JSONSerialization.data(withJSONObject: diagnostic, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: file.deletingLastPathComponent().appendingPathComponent("website_diagnostics.json"), options: .atomic)
            }
            lastDiagnosticSave = now
        }
        if tickApp(app, bundleID: bundleID, now: now) { currentDomain = nil; return }
        let siteKey = url.flatMap(limits.siteKey(for:))
        guard let url, let domain = WebsitePolicy.domain(for: url) else {
            currentDomain = nil
            // A site with only an open limit, and no time budget.
            if let url, let siteKey, let limit = limits.limit(for: siteKey) {
                let site = OpenLimits.name(of: siteKey)
                if let reason = openBlockReason(siteKey, now: now) {
                    block(app: app, url: url, domain: site, reason: reason, openKey: siteKey)
                } else {
                    useOpen(siteKey, now: now)
                    FloatingHUDController.shared.showOpens(name: site, summary: opens.summary(for: siteKey, limit: limit))
                }
                return
            }
            guard currentOpenKeys.isEmpty else { return }
            if !ChimeTimerManager.shared.isSessionActive && FloatingHUDController.shared.isDomainQuotaMode {
                FloatingHUDController.shared.hide()
            }
            return
        }
        currentDomain = domain
        // Charge foreground time even without input: passive video playback is consumption.
        // Sleeping suspends AppTracker; switching to another app stops website charging.
        let openReason = openBlockReason(siteKey, now: now)
        // Time isn't charged for a visit the open limit blocks, and an open isn't used for one the time limit blocks.
        if openReason == nil { policy.consume(domain: domain, seconds: seconds, now: now, curfew: isCurfew) }
        let timeReason = policy.blockReason(for: domain, now: now, curfew: isCurfew)
        if let reason = timeReason ?? openReason {
            block(app: app, url: url, domain: domain, reason: reason, openKey: timeReason == nil ? siteKey : nil)
        } else {
            useOpen(siteKey, now: now)
            let summary = siteKey.flatMap { key in limits.limit(for: key).map { opens.summary(for: key, limit: $0) } }
            FloatingHUDController.shared.showWebsiteQuota(domain: domain, secondsRemaining: policy.remainingSeconds(for: domain, now: now), isException: policy.hasException(for: domain, now: now), opens: summary)
        }
    }

    /// Safari shows a file picker instead of opening a file it wasn't given, so it gets the page in the address itself.
    private func pausePageURL(for app: String) -> String {
        guard app.localizedCaseInsensitiveContains("Safari"),
              let page = Self.pausePage.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return placeholderFile.absoluteString }
        return "data:text/html;charset=utf-8," + page
    }

    /// Swaps the tab for the pause page and offers a request. `openKey` is set when opens, not time, ran out.
    private func block(app: String, url: String, domain: String, reason: String, openKey: String?) {
        let placeholder = pausePageURL(for: app) + "#" + UUID().uuidString
        guard BrowserMonitor.shared.navigateActiveTab(for: app, expectedURL: url, to: placeholder) else { return }
        blockedTarget = (app, url, placeholder, domain)
        lastBlocked = (domain, openKey)
        if !isCurfew { DaytimeArbitrationModal.shared.present(for: domain, reason: reason, openKey: openKey) }
    }

    /// Done button for something with only an open limit: ends the open, so coming back uses another.
    public func finishOpen() {
        currentOpenKeys.forEach { opens.finish($0) }
        save()
        FloatingHUDController.shared.hide()
        if let app = NSWorkspace.shared.frontmostApplication,
           limits.appKey(name: app.localizedName ?? "", bundleID: app.bundleIdentifier ?? "") != nil {
            app.hide()
        } else {
            BrowserMonitor.shared.closeActiveTab(for: AppTracker.shared.activeAppName)
        }
    }

    public func endSession() {
        currentOpenKeys.forEach { opens.finish($0) }
        policy.finishVisit(now: Date())
        save()
        FloatingHUDController.shared.hide()
        // The next tick replaces an active monitored tab; other apps stay usable.
    }

    public func presentRequest() {
        if let lastBlocked, let key = lastBlocked.openKey, let reason = openBlockReason(key, now: Date()) {
            DaytimeArbitrationModal.shared.present(for: lastBlocked.name, reason: reason, openKey: key)
            return
        }
        let domain = blockedTarget?.domain ?? AppTracker.shared.currentDistractionDomain ?? "youtube.com"
        policy.refresh(now: Date())
        DaytimeArbitrationModal.shared.present(for: domain, reason: BrowserMonitor.shared.lastReadError ?? policy.blockReason(for: domain, now: Date(), curfew: isCurfew) ?? "Need a specific task after your browsing session? You can request a short exception here.")
    }

    public func request(domain: String, task: String, minutes: Int) async -> ArbitrationResult {
        let now = Date()
        policy.refresh(now: now)
        guard pendingRequest == nil else { return deny("A request is already being reviewed.", task: task) }
        guard policy.beginRequest(now: now, curfew: isCurfew) else {
            return deny(policy.requestBlockReason(now: now, curfew: isCurfew) ?? "Request unavailable.", task: task)
        }
        let id = UUID()
        pendingRequest = id
        save() // Attempts are durable even when the model fails or the app restarts.
        let result = await IntentArbitrator.shared.evaluateDaytime(domain: domain, task: task, requestedMinutes: min(5, max(1, minutes)), lastActiveApp: AppTracker.shared.lastProductiveAppName)
        guard pendingRequest == id else { return deny("Request cancelled. No access was granted.", task: task) }
        pendingRequest = nil
        policy.refresh(now: Date())
        if result.isApproved {
            guard policy.grant(domain: domain, seconds: result.grantedSeconds, scope: result.suggestedScope, now: Date(), curfew: isCurfew) else {
                save()
                return deny("This exception is no longer available. Bedtime and daily limits still apply.", task: task)
            }
            // The exception would be useless if the site's opens had also run out.
            let siteKey = limits.siteKey(for: "https://\(domain)")
            if let siteKey, openBlockReason(siteKey, now: Date()) != nil { opens.grantExtraOpen(siteKey) }
            save()
            restoreBlockedTab(domain: domain)
        }
        return result
    }

    /// Asks for one more open of a site or app. Shares the daily request and approval caps with time requests.
    public func requestOpen(name: String, key: String, task: String) async -> ArbitrationResult {
        let now = Date()
        policy.refresh(now: now)
        opens.refresh(now: now)
        guard pendingRequest == nil else { return deny("A request is already being reviewed.", task: task) }
        guard let limit = limits.limit(for: key), openBlockReason(key, now: now) != nil else {
            return deny("\(name) still has opens left. Close this and open it.", task: task)
        }
        guard policy.beginRequest(now: now, curfew: isCurfew) else {
            return deny(policy.requestBlockReason(now: now, curfew: isCurfew) ?? "Request unavailable.", task: task)
        }
        let id = UUID()
        pendingRequest = id
        save()
        let verdict = await IntentArbitrator.shared.evaluateExtraOpen(
            request: OpenRequest(app: name, task: task, used: opens.records[key]?.used ?? 0, limit: limit))
        guard pendingRequest == id else { return deny("Request cancelled. No access was granted.", task: task) }
        pendingRequest = nil
        policy.refresh(now: Date())
        opens.refresh(now: Date())
        guard let verdict else {
            return deny("The local reviewer is unavailable. Your open limit stays in place; try again later.", task: task)
        }
        guard verdict.approved else { return deny(verdict.reasoning, task: task) }
        guard policy.countOpenApproval(now: Date(), curfew: isCurfew) else {
            return deny("No more approvals are available. Bedtime and daily limits still apply.", task: task)
        }
        opens.grantExtraOpen(key)
        save()
        if key.hasPrefix("site:") {
            restoreBlockedTab(domain: name)
        } else {
            NSWorkspace.shared.runningApplications.first { $0.localizedName == name }?.activate()
        }
        return ArbitrationResult(isApproved: true, grantedMinutes: 0, grantedSeconds: 0, decisionSummary: "One more open", reasoning: verdict.reasoning, taskTitle: task, isDivertedToReminders: false)
    }

    public func cancelRequest() { pendingRequest = nil }

    private func restoreBlockedTab(domain: String) {
        guard let target = blockedTarget, target.domain == domain else { return }
        // Never overwrite a tab the user has navigated away from or a different active tab.
        if BrowserMonitor.shared.navigateActiveTab(for: target.app, expectedURL: target.placeholder, to: target.url) {
            NSWorkspace.shared.runningApplications.first { $0.localizedName == target.app }?.activate()
            blockedTarget = nil
        }
    }

    private func deny(_ message: String, task: String) -> ArbitrationResult {
        ArbitrationResult(isApproved: false, grantedMinutes: 0, grantedSeconds: 0, decisionSummary: "Website paused", reasoning: message, taskTitle: task, isDivertedToReminders: false)
    }
}
