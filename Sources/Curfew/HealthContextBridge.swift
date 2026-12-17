import Foundation
import SQLite3

public struct SleepMetrics: Sendable {
    public let lastNightHours: Double
    public let sevenDayAvgHours: Double
    public let cumulativeSleepDebtHours: Double
    public let acuteSleepDebtHours: Double
    public let consecutiveUnderSleptDays: Int
    public let sleepEfficiencyPct: Double
    public let isStale: Bool
    public let daysSinceLastSync: Int
    public let lastSyncDateString: String
    public let deepSleepHours: Double
    public let remSleepHours: Double
    public let promptDescription: String

    /// Short lock-screen wording for when last night's sleep is missing.
    public var staleSummary: String {
        lastSyncDateString == "None" ? "No sleep data" : "Last night not synced (latest: \(lastSyncDateString))"
    }

    public static var fallback: SleepMetrics {
        SleepMetrics(
            lastNightHours: 7.5,
            sevenDayAvgHours: 7.5,
            cumulativeSleepDebtHours: 0.0,
            acuteSleepDebtHours: 0.0,
            consecutiveUnderSleptDays: 0,
            sleepEfficiencyPct: 95.0,
            isStale: true,
            daysSinceLastSync: 0,
            lastSyncDateString: "None",
            deepSleepHours: 1.2,
            remSleepHours: 1.4,
            promptDescription: "- Sleep Tracking Status: No sleep data available (Neon unreachable and no local database). Baseline recovery need is \(Config.targetSleepHours)h."
        )
    }
}

/// One night of sleep, keyed by the date the night ended (the wake-up date).
public struct SleepNight: Sendable, Equatable {
    public let dateStr: String
    public let hours: Double
    public let deep: Double
    public let rem: Double
    public let efficiency: Double

    public init(dateStr: String, hours: Double, deep: Double, rem: Double, efficiency: Double) {
        self.dateStr = dateStr
        self.hours = hours
        self.deep = deep
        self.rem = rem
        self.efficiency = efficiency
    }
}

/// Reads nightly sleep from the PersonalTrainer Neon database through Neon's HTTPS SQL endpoint,
/// so Curfew needs no Postgres driver.
public enum NeonSleepSource {
    static let query = """
        SELECT date::text AS d, sleep_hours::float8 AS h,
               COALESCE(sleep_deep_hours, 0)::float8 AS deep,
               COALESCE(sleep_rem_hours, 0)::float8 AS rem,
               COALESCE(sleep_efficiency_pct, 0)::float8 AS eff
        FROM daily_metrics
        WHERE athlete_id = $1 AND sleep_hours IS NOT NULL AND sleep_hours > 0
        ORDER BY date DESC
        LIMIT 10
        """

    /// The connection string from config, else `DATABASE_URL` (or `DATABASE_URL_UNPOOLED`) in the env file.
    public static func connectionString(configured: String?, envFilePath: String) -> String? {
        if let configured, !configured.isEmpty { return configured }
        guard let text = try? String(contentsOfFile: envFilePath, encoding: .utf8) else { return nil }
        let values = parseEnv(text)
        return values["DATABASE_URL"] ?? values["DATABASE_URL_UNPOOLED"]
    }

    public static func parseEnv(_ text: String) -> [String: String] {
        var values: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)) }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" {
                value = String(value.dropFirst().dropLast())
            }
            if !value.isEmpty { values[key] = value }
        }
        return values
    }

    public static func request(connectionString: String, athleteId: String) -> URLRequest? {
        guard let host = URLComponents(string: connectionString)?.host, !host.isEmpty,
              let url = URL(string: "https://\(host)/sql") else {
            NSLog("Curfew: could not read a host from the Neon connection string; percent-encode special characters in the password")
            return nil
        }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(connectionString, forHTTPHeaderField: "Neon-Connection-String")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["query": query, "params": [athleteId]])
        return request
    }

    public static func parseRows(_ data: Data) -> [SleepNight]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json["rows"] as? [[String: Any]] else { return nil }
        func number(_ value: Any?) -> Double? {
            if let n = value as? NSNumber { return n.doubleValue }
            if let s = value as? String { return Double(s) }
            return nil
        }
        return rows.compactMap { row in
            guard let date = row["d"] as? String, let hours = number(row["h"]) else { return nil }
            return SleepNight(dateStr: date, hours: hours, deep: number(row["deep"]) ?? 0,
                              rem: number(row["rem"]) ?? 0, efficiency: number(row["eff"]) ?? 0)
        }
    }

    public static func fetch(connectionString: String, athleteId: String) async throws -> [SleepNight] {
        guard let request = request(connectionString: connectionString, athleteId: athleteId) else {
            throw URLError(.badURL)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let body = String(data: data.prefix(300), encoding: .utf8) ?? ""
            throw NSError(domain: "NeonSleepSource", code: (response as? HTTPURLResponse)?.statusCode ?? -1,
                          userInfo: [NSLocalizedDescriptionKey: body])
        }
        guard let nights = parseRows(data) else { throw URLError(.cannotParseResponse) }
        return nights
    }
}

public final class HealthContextBridge: @unchecked Sendable {
    public static let shared = HealthContextBridge()
    /// Posted on the main queue after a Neon refresh, so open views can redraw with live data.
    public static let didRefreshNotification = Notification.Name("CurfewHealthContextDidRefresh")

    /// How long cached Neon data is used before a background refresh is started.
    static let refreshInterval: TimeInterval = 10 * 60
    /// Minimum gap between attempts, so a failing Neon is not retried on every redraw.
    static let retryBackoff: TimeInterval = 2 * 60

    private enum NeonState { case notConfigured, noRows, ok, failed }

    private let lock = NSLock()
    private var cachedNights: [SleepNight] = []
    private var cachedAt: Date?
    private var lastAttemptAt: Date?
    private var neonState: NeonState = .failed
    private var refreshTask: Task<Void, Never>?
    private var timer: Timer?
    private var loggedNotConfigured = false

    private init() {}

    /// Primes the cache and keeps it current. Call once from the main thread at launch.
    public func start() {
        refreshInBackground()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            self?.refreshInBackground()
        }
    }

    /// Makes sure Neon data is reasonably current before an AI decision, without holding it up:
    /// with a usable cache it refreshes in the background, and with none it waits at most `waitLimit`.
    public func refreshIfStale(maxAge: TimeInterval = 5 * 60, waitLimit: TimeInterval = 2) async {
        let (at, hasCache) = lock.withLock { (cachedAt, !cachedNights.isEmpty) }
        if let at, Date().timeIntervalSince(at) < maxAge { return }
        guard shouldAttempt() else { return }
        let task = startOrJoinRefresh()
        if hasCache { return }
        // Awaiting a task's value ignores cancellation, so a task group would wait out the full
        // network timeout. Race the two instead and resume on whichever finishes first.
        let once = ResumeOnce()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            Task { await task.value; if once.claim() { continuation.resume() } }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(waitLimit * 1_000_000_000))
                if once.claim() { continuation.resume() }
            }
        }
    }

    /// True when the cache is old and no attempt was made within the retry backoff.
    private func shouldAttempt(now: Date = Date()) -> Bool {
        lock.withLock {
            if let at = cachedAt, now.timeIntervalSince(at) < Self.refreshInterval { return false }
            if let last = lastAttemptAt, now.timeIntervalSince(last) < Self.retryBackoff, refreshTask == nil { return false }
            return true
        }
    }

    private func refreshInBackground() {
        _ = startOrJoinRefresh()
    }

    /// The refresh in flight, or a new one, so callers never start two at once.
    @discardableResult
    private func startOrJoinRefresh() -> Task<Void, Never> {
        lock.withLock {
            if let running = refreshTask { return running }
            lastAttemptAt = Date()
            let started = Task<Void, Never>.detached { [self] in
                await performRefresh()
                lock.withLock { refreshTask = nil }
                await MainActor.run {
                    NotificationCenter.default.post(name: Self.didRefreshNotification, object: nil)
                }
            }
            refreshTask = started
            return started
        }
    }

    private func performRefresh() async {
        guard let athleteId = Config.healthAthleteId, !athleteId.isEmpty,
              let connection = NeonSleepSource.connectionString(configured: Config.healthDatabaseUrl,
                                                                envFilePath: Config.healthEnvFilePath) else {
            let firstTime = lock.withLock {
                neonState = .notConfigured
                defer { loggedNotConfigured = true }
                return !loggedNotConfigured
            }
            if firstTime {
                NSLog("Curfew: Neon sleep source skipped: set healthAthleteId, and healthDatabaseUrl or DATABASE_URL in \(Config.healthEnvFilePath)")
            }
            return
        }
        do {
            let nights = try await NeonSleepSource.fetch(connectionString: connection, athleteId: athleteId)
            lock.withLock {
                cachedNights = nights
                cachedAt = Date()
                neonState = nights.isEmpty ? .noRows : .ok
            }
        } catch {
            lock.withLock { neonState = .failed }
            NSLog("Curfew: Neon sleep refresh failed: \(error.localizedDescription)")
        }
    }

    /// Returns immediately: live Neon data from the cache, else the local SQLite export.
    /// Safe to call from the main thread; it starts a background refresh when the cache is old.
    public func fetchSleepMetrics(now: Date = Date()) -> SleepMetrics {
        if shouldAttempt(now: now) { refreshInBackground() }
        let (nights, at, state) = lock.withLock { (cachedNights, cachedAt, neonState) }
        if !nights.isEmpty, let at {
            let age = now.timeIntervalSince(at)
            let source: String
            if age < Self.refreshInterval + 60 {
                source = "live from Neon"
            } else {
                let formatter = DateFormatter()
                formatter.dateFormat = "h:mm a"
                source = "from Neon, last fetched \(formatter.string(from: at))"
            }
            return Self.metrics(from: nights, source: source, now: now)
        }
        let reason: String
        switch state {
        case .notConfigured: reason = "Neon not configured"
        case .noRows: reason = "no sleep rows in Neon"
        case .ok, .failed: reason = "Neon unavailable"
        }
        if let local = Self.readLocalDatabase(), !local.isEmpty {
            return Self.metrics(from: local, source: "local SQLite export; \(reason)", now: now)
        }
        return .fallback
    }

    static func readLocalDatabase(path: String = Config.healthDbPath) -> [SleepNight]? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_close(db) }

        let query = """
            SELECT sleep_date, total_sleep_hours, deep_hours, rem_hours, sleep_efficiency_pct
            FROM nightly_sleep
            ORDER BY sleep_date DESC
            LIMIT 10;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }

        var nights: [SleepNight] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let text = sqlite3_column_text(stmt, 0) else { continue }
            nights.append(SleepNight(
                dateStr: String(cString: text),
                hours: sqlite3_column_double(stmt, 1),
                deep: sqlite3_column_double(stmt, 2),
                rem: sqlite3_column_double(stmt, 3),
                efficiency: sqlite3_column_double(stmt, 4)
            ))
        }
        return nights
    }

    /// Turns nights (newest first) into metrics. Pure, so it can be checked without a database.
    /// `dayStartHour` is when "last night" moves on to the night ending today. Before it, the user
    /// is still up late, so the last finished night is the one that ended yesterday.
    public static func metrics(from allRecords: [SleepNight], source: String,
                               now: Date = Date(), calendar: Calendar = .current,
                               dayStartHour: Int = Config.weeknightBedtimeEndHour) -> SleepMetrics {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = calendar.timeZone
        func date(_ night: SleepNight) -> Date? { formatter.date(from: night.dateStr) }

        let startOfToday = calendar.startOfDay(for: now)
        let lastNight = calendar.component(.hour, from: now) < dayStartHour
            ? calendar.date(byAdding: .day, value: -1, to: startOfToday)!
            : startOfToday

        // Sleep ending after 6 PM is stored under the next day, so a later date is an evening nap
        // or tonight's unfinished sleep, not last night.
        let records = allRecords.filter { night in date(night).map { $0 <= lastNight } ?? false }
        guard let latest = records.first, let latestDate = date(latest) else {
            return .fallback
        }

        // Compute difference between today and the latest recorded sleep date
        let startOfLatest = calendar.startOfDay(for: latestDate)
        let components = calendar.dateComponents([.day], from: startOfLatest, to: startOfToday)
        let daysAgo = components.day ?? 0

        // Freshness Gate: only the night that just ended may be called last night
        let isStale = startOfLatest < lastNight

        if isStale {
            // Do not invent active sleep debt from stale data. State the exact facts.
            let historicalAvg = records.prefix(7).reduce(0.0) { $0 + $1.hours } / Double(min(records.count, 7))
            let promptText = """
            - Sleep Tracking Status: Last night's sleep has NOT synced. The newest night on record ended \(latest.dateStr) (\(source)).
            - Average of the most recent recorded nights up to then: \(String(format: "%.1f", historicalAvg))h/night.
            - Note: Last night's sleep is unknown. Do NOT treat older nights as last night. Rely on standard 8.0h baseline recovery need, current time past curfew, session history tonight, and tomorrow's calendar.
            """

            return SleepMetrics(
                lastNightHours: latest.hours,
                sevenDayAvgHours: (historicalAvg * 10).rounded() / 10,
                cumulativeSleepDebtHours: 0.0,
                acuteSleepDebtHours: 0.0,
                consecutiveUnderSleptDays: 0,
                sleepEfficiencyPct: latest.efficiency,
                isStale: true,
                daysSinceLastSync: daysAgo,
                lastSyncDateString: latest.dateStr,
                deepSleepHours: latest.deep,
                remSleepHours: latest.rem,
                promptDescription: promptText
            )
        }

        // --- Fresh Data Branch ---
        // Find consecutive unbroken days backwards from last night
        var consecutiveStreak: [SleepNight] = [latest]
        var prevDate = latestDate

        for record in records.dropFirst() {
            guard let rDate = date(record) else { break }
            let dayDiff = calendar.dateComponents([.day], from: calendar.startOfDay(for: rDate), to: calendar.startOfDay(for: prevDate)).day ?? 0
            if dayDiff == 1 {
                consecutiveStreak.append(record)
                prevDate = rDate
            } else {
                break // Gap detected in consecutive streak
            }
            if consecutiveStreak.count >= 7 { break }
        }

        let streakCount = consecutiveStreak.count
        let totalHours = consecutiveStreak.reduce(0.0) { $0 + $1.hours }
        let avgHours = totalHours / Double(streakCount)

        // Count consecutive days below minimum acceptable threshold
        var consecutiveUnderSlept = 0
        for item in consecutiveStreak {
            if item.hours < Config.minimumAcceptableSleepHours {
                consecutiveUnderSlept += 1
            } else {
                break
            }
        }

        let acuteDebt = max(0.0, Config.targetSleepHours - latest.hours)
        let cumulativeDebt = consecutiveStreak.reduce(0.0) { sum, item in
            sum + max(0.0, Config.targetSleepHours - item.hours)
        }

        let promptText = """
        - Sleep Tracking Status: Fresh (Last night: \(latest.dateStr); \(source)).
        - Last Night: \(String(format: "%.1f", latest.hours))h (Deep: \(String(format: "%.1f", latest.deep))h, REM: \(String(format: "%.1f", latest.rem))h, Efficiency: \(String(format: "%.1f", latest.efficiency))%).
        - Consecutive Tracked Streak: \(streakCount) nights (Average: \(String(format: "%.1f", avgHours))h/night).
        - Cumulative Sleep Debt: \(String(format: "%.1f", cumulativeDebt))h (Acute last night: \(String(format: "%.1f", acuteDebt))h).
        """

        return SleepMetrics(
            lastNightHours: (latest.hours * 10).rounded() / 10,
            sevenDayAvgHours: (avgHours * 10).rounded() / 10,
            cumulativeSleepDebtHours: (cumulativeDebt * 10).rounded() / 10,
            acuteSleepDebtHours: (acuteDebt * 10).rounded() / 10,
            consecutiveUnderSleptDays: consecutiveUnderSlept,
            sleepEfficiencyPct: (latest.efficiency * 10).rounded() / 10,
            isStale: false,
            daysSinceLastSync: daysAgo,
            lastSyncDateString: latest.dateStr,
            deepSleepHours: (latest.deep * 10).rounded() / 10,
            remSleepHours: (latest.rem * 10).rounded() / 10,
            promptDescription: promptText
        )
    }
}

/// Lets exactly one of several racing tasks resume a continuation.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
        lock.withLock {
            if claimed { return false }
            claimed = true
            return true
        }
    }
}
