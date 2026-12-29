import Foundation

/// Daily open limits from config.json, by site and by app.
public struct OpenLimits: Sendable, Equatable {
    /// Site ("youtube.com") or site and path ("facebook.com/marketplace") to opens per day.
    public let sites: [String: Int]
    /// App name ("Discord") or bundle identifier ("com.hnc.Discord") to opens per day.
    public let apps: [String: Int]

    public init(sites: [String: Int] = [:], apps: [String: Int] = [:]) {
        self.sites = Dictionary(sites.filter { $0.value >= 0 }.map { (Self.normalized($0.key), $0.value) }, uniquingKeysWith: min)
        self.apps = apps.filter { $0.value >= 0 }
    }

    public var isEmpty: Bool { sites.isEmpty && apps.isEmpty }
    /// Every limited site and app, in a stable order.
    public var keys: [String] { sites.keys.sorted().map { "site:" + $0 } + apps.keys.sorted().map { "app:" + $0 } }

    public static func name(of key: String) -> String { String(key.drop { $0 != ":" }.dropFirst()) }

    public func limit(for key: String) -> Int? {
        let name = Self.name(of: key)
        return key.hasPrefix("site:") ? sites[name] : apps[name]
    }

    private static func normalized(_ site: String) -> String {
        var site = site.lowercased()
        for prefix in ["https://", "http://", "www."] where site.hasPrefix(prefix) { site.removeFirst(prefix.count) }
        while site.hasSuffix("/") { site.removeLast() }
        return site
    }

    /// The limited site this address belongs to; the most specific one wins.
    public func siteKey(for address: String) -> String? {
        if let domain = WebsitePolicy.domain(for: address), sites[domain] != nil { return "site:" + domain }
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host?.lowercased() else { return nil }
        let match = sites.keys.filter { site in
            let parts = site.split(separator: "/", maxSplits: 1)
            guard let domain = parts.first, host == domain || host.hasSuffix("." + domain) else { return false }
            guard parts.count == 2 else { return true }
            let path = "/" + parts[1]
            return url.path == path || url.path.hasPrefix(path + "/")
        }.max { $0.count < $1.count }
        return match.map { "site:" + $0 }
    }

    public func appKey(name: String, bundleID: String) -> String? {
        apps.keys.first { $0.caseInsensitiveCompare(bundleID) == .orderedSame || $0.caseInsensitiveCompare(name) == .orderedSame }
            .map { "app:" + $0 }
    }
}

/// Counts opens per site and app. Pure and persisted; no model output can change these rules.
public struct OpenLimitPolicy: Codable, Sendable, Equatable {
    /// Coming back within this gap continues the same open.
    public static let visitGapSeconds: TimeInterval = 30

    public struct Record: Codable, Sendable, Equatable {
        public var used = 0
        /// Opens added by approved requests today.
        public var extra = 0
        public var lastUsedAt: Date?
    }

    public private(set) var day = ""
    public private(set) var records: [String: Record] = [:]

    public init() {}

    /// Resets counts at local midnight. An open already in progress carries on without using one of the new day's.
    public mutating func refresh(now: Date, calendar: Calendar = .current) {
        let c = calendar.dateComponents([.year, .month, .day], from: now)
        let today = "\(c.year!)-\(c.month!)-\(c.day!)"
        guard day != today else { return }
        day = today
        records = records.filter { isOpen($0.key, now: now) }.mapValues { Record(lastUsedAt: $0.lastUsedAt) }
    }

    public func isOpen(_ key: String, now: Date) -> Bool {
        guard let last = records[key]?.lastUsedAt else { return false }
        return now.timeIntervalSince(last) <= Self.visitGapSeconds
    }

    public func opens(for key: String, limit: Int) -> (left: Int, total: Int) {
        let record = records[key] ?? Record()
        let total = limit + record.extra
        return (max(0, total - record.used), total)
    }

    public func summary(for key: String, limit: Int) -> String {
        let (left, total) = opens(for: key, limit: limit)
        return "\(left) of \(total) \(total == 1 ? "open" : "opens") left"
    }

    public func isBlocked(_ key: String, limit: Int, now: Date) -> Bool {
        !isOpen(key, now: now) && opens(for: key, limit: limit).left == 0
    }

    public func blockReason(for key: String, limit: Int, now: Date) -> String? {
        guard isBlocked(key, limit: limit, now: now) else { return nil }
        let (_, total) = opens(for: key, limit: limit)
        let used = total == 0 ? "\(OpenLimits.name(of: key)) has no opens" : "You've used \(total == 1 ? "your 1 open" : "all \(total) opens") of \(OpenLimits.name(of: key))"
        return "\(used) today. Opens reset at midnight."
    }

    /// Records that the site or app is in front. Starts a new open if the last one ended.
    /// Returns false, counting nothing, if there are none left.
    @discardableResult
    public mutating func use(_ key: String, limit: Int, now: Date) -> Bool {
        guard !isBlocked(key, limit: limit, now: now) else { return false }
        if !isOpen(key, now: now) { records[key, default: Record()].used += 1 }
        records[key, default: Record()].lastUsedAt = now
        return true
    }

    /// Ends the open now, so coming back uses another.
    public mutating func finish(_ key: String) { records[key]?.lastUsedAt = nil }

    public mutating func grantExtraOpen(_ key: String) { records[key, default: Record()].extra += 1 }
}
