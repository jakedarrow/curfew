import Foundation

/// Pure, persisted website rules. No model output can change these limits.
public struct WebsitePolicy: Codable, Sendable {
    public static let dailySeconds = 20 * 60
    /// Browsing balance cap. The balance refills while you're away instead of running on a fixed clock.
    public static let sessionSeconds = 5 * 60
    /// Seconds away per second of balance refilled: 30 minutes away refills the full 5 minutes.
    public static let refillRatio = 6
    /// Each new visit costs at least this much balance, so frequent quick check-ins aren't free.
    public static let minimumChargeSeconds = 60
    /// Returning within this gap continues the same visit (no new charge, no refill in between).
    public static let visitGapSeconds: TimeInterval = 30
    /// Cooldown after a task exception expires or the daily allowance runs out.
    public static let cooldownSeconds: TimeInterval = 30 * 60
    public static let maxExceptionSeconds = 5 * 60
    public static let maxExceptionsPerDay = 2
    public static let maxAttemptsPerDay = 3

    public var day = ""
    public var spentSeconds = 0
    /// Balance debt: the current balance is `sessionSeconds - sessionSpentSeconds`.
    public var sessionSpentSeconds = 0
    // Optional so state files written before the refilling balance still decode.
    public var lastUsedAt: Date?
    public var refilledThrough: Date?
    public var visitPrepaidSeconds: Int?
    public var cooldownUntil: Date?
    public var exceptionDomain: String?
    public var exceptionUntil: Date?
    public var exceptionScope: String?
    public var exceptionCount = 0
    public var attemptCount = 0
    public var lastAttempt: Date?

    public init() {}

    public static func validatedGrant(decision: String, granted: Int, requested: Int) -> Int {
        let decision = decision.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard ["approved", "counter_offer"].contains(decision), granted > 0, requested > 0 else { return 0 }
        return min(5, granted, requested)
    }

    public static func domain(for string: String) -> String? {
        guard let url = URL(string: string), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host?.lowercased() else { return nil }
        func matches(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        if matches("youtube.com") || matches("youtu.be") { return "youtube.com" }
        if matches("instagram.com") { return "instagram.com" }
        if matches("facebook.com"), url.path == "/marketplace" || url.path.hasPrefix("/marketplace/") {
            return "facebook.com/marketplace"
        }
        return nil
    }

    public mutating func refresh(now: Date, calendar: Calendar = .current) {
        let c = calendar.dateComponents([.year, .month, .day], from: now)
        let currentDay = "\(c.year!)-\(c.month!)-\(c.day!)"
        if day != currentDay {
            day = currentDay
            spentSeconds = 0
            // Retain the session and cooldown across midnight: midnight is not a bypass.
            exceptionCount = 0
            attemptCount = 0
        }
        if let until = exceptionUntil, until <= now {
            exceptionDomain = nil
            exceptionUntil = nil
            exceptionScope = nil
            endSession(now: now)
        }
        if let until = cooldownUntil, until <= now { cooldownUntil = nil }
        if !isVisitActive(now: now) { visitPrepaidSeconds = nil } // Unused prepaid time is forfeited.
        refill(now: now)
    }

    public var balanceSeconds: Int { max(0, Self.sessionSeconds - sessionSpentSeconds) }

    public func isVisitActive(now: Date) -> Bool {
        guard let used = lastUsedAt else { return false }
        return now.timeIntervalSince(used) <= Self.visitGapSeconds
    }

    /// Refill only counts time away from the sites, starting once the visit gap has passed.
    private var refillStart: Date? {
        let gapEnd = lastUsedAt?.addingTimeInterval(Self.visitGapSeconds)
        switch (refilledThrough, gapEnd) {
        case let (r?, g?): return max(r, g)
        case let (r, g): return r ?? g
        }
    }

    private mutating func refill(now: Date) {
        guard sessionSpentSeconds > 0, let start = refillStart else { refilledThrough = now; return }
        let elapsed = Int(now.timeIntervalSince(start))
        guard elapsed > 0 else { return }
        let credit = min(sessionSpentSeconds, elapsed / Self.refillRatio)
        sessionSpentSeconds -= credit
        // A full balance doesn't bank extra time; a partial refill keeps the leftover fraction.
        refilledThrough = sessionSpentSeconds == 0 ? now : start.addingTimeInterval(TimeInterval(credit * Self.refillRatio))
    }

    /// Seconds of browsing available right now without an exception.
    private func availableSeconds(now: Date) -> Int {
        isVisitActive(now: now) ? balanceSeconds + (visitPrepaidSeconds ?? 0) : balanceSeconds
    }

    public func hasException(for domain: String, now: Date) -> Bool {
        exceptionDomain == domain && (exceptionUntil ?? .distantPast) > now
    }

    public func blockReason(for domain: String, now: Date, curfew: Bool) -> String? {
        if curfew { return "Bedtime curfew is active. Website exceptions cannot extend bedtime." }
        if hasException(for: domain, now: now) { return nil }
        // An exception never opens another monitored site, even if regular budget remains.
        if (exceptionUntil ?? .distantPast) > now { return "Your task exception is only for \(exceptionDomain ?? "another site")." }
        if let until = cooldownUntil, until > now {
            let minutes = Int(ceil(until.timeIntervalSince(now) / 60))
            return "Take an off-screen break. Browsing is available again in \(minutes) minute\(minutes == 1 ? "" : "s")."
        }
        if spentSeconds >= Self.dailySeconds { return "Your shared 20-minute allowance is used for today." }
        let needed = isVisitActive(now: now) ? 1 : Self.minimumChargeSeconds
        if availableSeconds(now: now) < needed {
            // A partly refilled balance resumes from refilledThrough; a fresh refill waits out the visit gap.
            let start = max(now, refillStart ?? now)
            let shortfall = Self.minimumChargeSeconds - balanceSeconds
            let ready = start.addingTimeInterval(TimeInterval(shortfall * Self.refillRatio))
            let minutes = max(1, Int(ceil(ready.timeIntervalSince(now) / 60)))
            return "Your browsing balance is refilling. You can open a site again in \(minutes) minute\(minutes == 1 ? "" : "s")."
        }
        return nil
    }

    public mutating func consume(domain: String, seconds: Int, now: Date, curfew: Bool) {
        guard seconds > 0, blockReason(for: domain, now: now, curfew: curfew) == nil else { return }
        spentSeconds += seconds // Exception use remains visible in the day's total.
        if !hasException(for: domain, now: now) {
            if !isVisitActive(now: now) {
                // New visit: charge the minimum up front; it covers this visit's first minute.
                refill(now: now)
                sessionSpentSeconds += Self.minimumChargeSeconds
                visitPrepaidSeconds = Self.minimumChargeSeconds
            }
            let prepaid = min(seconds, visitPrepaidSeconds ?? 0)
            visitPrepaidSeconds = (visitPrepaidSeconds ?? 0) - prepaid
            sessionSpentSeconds = min(Self.sessionSeconds, sessionSpentSeconds + seconds - prepaid)
        }
        lastUsedAt = now
        if spentSeconds >= Self.dailySeconds { endSession(now: now) }
    }

    /// "Done" button: end the visit now and keep whatever balance is left.
    /// The site pauses briefly so the open tab is closed out; coming back later counts as a new visit.
    public mutating func finishVisit(now: Date) {
        if isVisitActive(now: now) { lastUsedAt = now.addingTimeInterval(-Self.visitGapSeconds - 1) }
        visitPrepaidSeconds = nil
        refilledThrough = now
        cooldownUntil = max(cooldownUntil ?? .distantPast, now.addingTimeInterval(Self.visitGapSeconds))
    }

    public mutating func endSession(now: Date) {
        visitPrepaidSeconds = nil
        cooldownUntil = max(cooldownUntil ?? .distantPast, now.addingTimeInterval(Self.cooldownSeconds))
        exceptionDomain = nil
        exceptionUntil = nil
        exceptionScope = nil
    }

    public func requestBlockReason(now: Date, curfew: Bool) -> String? {
        if curfew { return "Website exceptions are unavailable during bedtime curfew." }
        if (exceptionUntil ?? .distantPast) > now { return "Finish your existing task exception first." }
        if exceptionCount >= Self.maxExceptionsPerDay { return "Today's two task exceptions are used. Come back tomorrow." }
        if attemptCount >= Self.maxAttemptsPerDay { return "Today's three requests are used. Come back tomorrow." }
        if let last = lastAttempt, now.timeIntervalSince(last) < 60 { return "Wait a minute before making another request." }
        return nil
    }

    public mutating func beginRequest(now: Date, curfew: Bool) -> Bool {
        guard requestBlockReason(now: now, curfew: curfew) == nil else { return false }
        attemptCount += 1
        lastAttempt = now
        return true
    }

    public mutating func grant(domain: String, seconds: Int, scope: String, now: Date, curfew: Bool) -> Bool {
        guard !curfew, exceptionCount < Self.maxExceptionsPerDay,
              (exceptionUntil ?? .distantPast) <= now, seconds > 0,
              ["youtube.com", "instagram.com", "facebook.com/marketplace"].contains(domain) else { return false }
        exceptionCount += 1
        exceptionDomain = domain
        exceptionUntil = now.addingTimeInterval(TimeInterval(min(seconds, Self.maxExceptionSeconds)))
        exceptionScope = String(scope.prefix(200))
        return true
    }

    /// Counts an approved extra open against the same daily approval cap as time exceptions.
    public mutating func countOpenApproval(now: Date, curfew: Bool) -> Bool {
        guard !curfew, exceptionCount < Self.maxExceptionsPerDay, (exceptionUntil ?? .distantPast) <= now else { return false }
        exceptionCount += 1
        return true
    }

    public func remainingSeconds(for domain: String, now: Date) -> Int {
        if hasException(for: domain, now: now) { return max(0, Int((exceptionUntil ?? now).timeIntervalSince(now))) }
        return max(0, min(Self.dailySeconds - spentSeconds, availableSeconds(now: now)))
    }
}
