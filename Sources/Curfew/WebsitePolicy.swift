import Foundation

/// Pure, persisted website rules. No model output can change these limits.
public struct WebsitePolicy: Codable, Sendable {
    public static let dailySeconds = 20 * 60
    public static let sessionSeconds = 5 * 60
    public static let cooldownSeconds: TimeInterval = 15 * 60
    public static let maxExceptionSeconds = 5 * 60
    public static let maxExceptionsPerDay = 2
    public static let maxAttemptsPerDay = 3

    public var day = ""
    public var spentSeconds = 0
    public var sessionSpentSeconds = 0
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
        return nil
    }

    public mutating func consume(domain: String, seconds: Int, now: Date, curfew: Bool) {
        guard seconds > 0, blockReason(for: domain, now: now, curfew: curfew) == nil else { return }
        spentSeconds += seconds // Exception use remains visible in the day's total.
        if !hasException(for: domain, now: now) {
            sessionSpentSeconds += seconds
            if sessionSpentSeconds >= Self.sessionSeconds || spentSeconds >= Self.dailySeconds { endSession(now: now) }
        }
    }

    public mutating func endSession(now: Date) {
        sessionSpentSeconds = 0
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

    public func remainingSeconds(for domain: String, now: Date) -> Int {
        if hasException(for: domain, now: now) { return max(0, Int((exceptionUntil ?? now).timeIntervalSince(now))) }
        return max(0, min(Self.dailySeconds - spentSeconds, Self.sessionSeconds - sessionSpentSeconds))
    }
}
