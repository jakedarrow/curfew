import Cocoa

/// Separate from ChimeTimerManager: a website grant can never unlock the computer.
@MainActor
public final class WebsiteAccessManager {
    public static let shared = WebsiteAccessManager()
    private let file: URL
    public private(set) var policy: WebsitePolicy
    private var lastTick = Date()
    private var lastSave = Date.distantPast
    private var lastDiagnosticSave = Date.distantPast
    private var blockedTarget: (app: String, url: String, placeholder: String, domain: String)?
    private var placeholderFile: URL
    private var pendingRequest: UUID?
    public private(set) var currentDomain: String?
    public var isCurfew: Bool { Config.isWithinWeeknightCurfewWindow() }

    private init() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/curfew")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("website_state.json")
        placeholderFile = dir.appendingPathComponent("website-blocked.html")
        if let data = try? Data(contentsOf: file), let loaded = try? JSONDecoder().decode(WebsitePolicy.self, from: data) {
            policy = loaded
        } else { policy = WebsitePolicy() }
        // Preserve usage already collected by the previous per-domain system on first launch.
        if !FileManager.default.fileExists(atPath: file.path) {
            policy.refresh(now: Date())
            policy.spentSeconds = StorageManager.shared.state.domainSecondsSpentToday.values.reduce(0, +)
        }
        policy.refresh(now: Date())
        save()
        let html = """
        <!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Curfew · Take a break</title><style>html{color-scheme:dark;background:#151329;color:#fff;font:18px system-ui}body{max-width:560px;margin:16vh auto;padding:32px;line-height:1.6}h1{font-size:32px}p{color:#c5c2da}</style>
        <h1>Time to step away.</h1><p>This website is paused by Curfew. Your other tabs and apps are available.</p>
        <p>Stand up, stretch, take a walk, or make some tea. For a specific task, use Curfew's website request window or the menu bar's Website Limits item.</p>
        </html>
        """
        try? html.write(to: placeholderFile, atomically: true, encoding: .utf8)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(policy) { try? data.write(to: file, options: .atomic) }
        lastSave = Date()
    }

    public func tick(app: String) {
        let now = Date()
        let seconds = min(2, max(0, Int(now.timeIntervalSince(lastTick).rounded())))
        lastTick = now
        let old = policy
        policy.refresh(now: now)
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
        guard let url,
              let domain = WebsitePolicy.domain(for: url) else {
            if !ChimeTimerManager.shared.isSessionActive && FloatingHUDController.shared.isDomainQuotaMode {
                FloatingHUDController.shared.hide()
            }
            currentDomain = nil
            return
        }
        currentDomain = domain
        // Charge foreground time even without input: passive video playback is consumption.
        // Sleeping suspends AppTracker; switching to another app stops website charging.
        policy.consume(domain: domain, seconds: seconds, now: now, curfew: isCurfew)
        if let reason = policy.blockReason(for: domain, now: now, curfew: isCurfew) {
            let placeholder = placeholderFile.absoluteString + "#" + UUID().uuidString
            if BrowserMonitor.shared.navigateActiveTab(for: app, expectedURL: url, to: placeholder) {
                blockedTarget = (app, url, placeholder, domain)
                if !isCurfew { DaytimeArbitrationModal.shared.present(for: domain, reason: reason) }
            }
        } else {
            FloatingHUDController.shared.showWebsiteQuota(domain: domain, secondsRemaining: policy.remainingSeconds(for: domain, now: now), isException: policy.hasException(for: domain, now: now))
        }
    }

    public func endSession() {
        policy.finishVisit(now: Date())
        save()
        FloatingHUDController.shared.hide()
        // The next tick replaces an active monitored tab; other apps stay usable.
    }

    public func presentRequest() {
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
            save()
            restoreBlockedTab(domain: domain)
        }
        return result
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
