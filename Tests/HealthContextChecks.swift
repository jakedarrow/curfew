import Foundation

// Offline checks for the Neon sleep source. Run with CURFEW_LIVE_NEON=1 to also query Neon.
@main
struct HealthContextChecks {
    static func main() async {
        var checks = 0
        func check(_ condition: Bool, _ name: String) {
            precondition(condition, name)
            checks += 1
        }

        let env = NeonSleepSource.parseEnv("""
            # comment
            GEMINI_API_KEY=
            export DATABASE_URL="postgresql://u:p@ep-x-pooler.c-3.us-west-2.aws.neon.tech/neondb?sslmode=require"
            DATABASE_URL_UNPOOLED='postgresql://u:p@ep-x.c-3.us-west-2.aws.neon.tech/neondb'
            """)
        check(env["DATABASE_URL"] == "postgresql://u:p@ep-x-pooler.c-3.us-west-2.aws.neon.tech/neondb?sslmode=require", "Quoted, exported value")
        check(env["DATABASE_URL_UNPOOLED"] == "postgresql://u:p@ep-x.c-3.us-west-2.aws.neon.tech/neondb", "Single quotes")
        check(env["GEMINI_API_KEY"] == nil, "Empty values are skipped")
        check(NeonSleepSource.connectionString(configured: "postgresql://a@b/c", envFilePath: "/nonexistent") == "postgresql://a@b/c", "Configured URL wins")
        check(NeonSleepSource.connectionString(configured: nil, envFilePath: "/nonexistent") == nil, "Missing env file")

        let request = NeonSleepSource.request(connectionString: env["DATABASE_URL"]!, athleteId: "jake")
        check(request?.url?.absoluteString == "https://ep-x-pooler.c-3.us-west-2.aws.neon.tech/sql", "SQL endpoint on the database host")
        check(request?.value(forHTTPHeaderField: "Neon-Connection-String") == env["DATABASE_URL"], "Connection string header")

        let body = #"{"rows":[{"d":"2026-12-13","h":7.48,"deep":"0.76","rem":1.76,"eff":100},{"d":"2026-12-12","h":null}]}"#
        let nights = NeonSleepSource.parseRows(Data(body.utf8))
        check(nights == [SleepNight(dateStr: "2026-12-13", hours: 7.48, deep: 0.76, rem: 1.76, efficiency: 100)], "Numbers as JSON or text; null rows dropped")
        check(NeonSleepSource.parseRows(Data(#"{"message":"bad"}"#.utf8)) == nil, "Error body")

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 22))!
        let week = (0..<8).map { i in
            SleepNight(dateStr: String(format: "2026-12-%02d", 13 - i), hours: i == 0 ? 6.5 : 7.5, deep: 1, rem: 1.5, efficiency: 95)
        }
        let fresh = HealthContextBridge.metrics(from: week, source: "test", now: now, calendar: cal)
        check(!fresh.isStale && fresh.daysSinceLastSync == 0, "Last night is fresh")
        check(fresh.lastNightHours == 6.5 && fresh.consecutiveUnderSleptDays == 1, "Last night under the floor")
        check(fresh.promptDescription.contains("Fresh (Last night: 2026-12-13; test)"), "Prompt names the source")
        let old = HealthContextBridge.metrics(from: Array(week.dropFirst(3)), source: "test", now: now, calendar: cal)
        check(old.isStale && old.daysSinceLastSync == 3 && old.cumulativeSleepDebtHours == 0, "Three days old is stale")

        // Dec 15, 2026: the newest synced night ended Dec 14, and 8.2h was shown as last night.
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }
        func night(_ date: String, _ hours: Double) -> SleepNight {
            SleepNight(dateStr: date, hours: hours, deep: 1, rem: 2, efficiency: 100)
        }
        func evaluate(_ nights: [SleepNight], _ now: Date) -> SleepMetrics {
            HealthContextBridge.metrics(from: nights, source: "test", now: now, calendar: cal, dayStartHour: 5)
        }
        let gap = [night("2026-12-14", 8.23), night("2026-12-13", 7.48)]
        let missed = evaluate(gap, at(15, 21, 31))
        check(missed.isStale && missed.cumulativeSleepDebtHours == 0, "Yesterday's entry is not last night in the evening")
        check(missed.staleSummary == "Last night not synced (latest: 2026-12-14)", "Lock screen says it is missing")
        check(missed.promptDescription.contains("has NOT synced") && !missed.promptDescription.contains("8.2"), "Prompt does not offer the old night")
        check(!evaluate(gap, at(15, 1)).isStale, "At 1 AM the last finished night ended yesterday")
        check(!evaluate(gap, at(15, 4, 59)).isStale && evaluate(gap, at(15, 5)).isStale, "The day turns over at 5 AM")
        check(evaluate(gap, at(16, 1)).isStale, "A missing night is still missing after midnight")

        let synced = [night("2026-12-15", 6.88)] + gap
        check(evaluate(synced, at(15, 21, 31)).lastNightHours == 6.9, "Synced night is used")
        let nap = [night("2026-12-16", 0.5)] + synced
        check(evaluate(nap, at(15, 21, 31)).lastNightHours == 6.9, "An evening nap is not last night")
        check(evaluate(nap, at(16, 1)).lastNightHours == 6.9, "Nor after midnight")
        check(evaluate([night("2026-12-16", 0.5)] + gap, at(15, 21, 31)).isStale, "A nap does not hide a missing night")
        check(SleepMetrics.fallback.staleSummary == "No sleep data", "No data wording")

        if ProcessInfo.processInfo.environment["CURFEW_LIVE_NEON"] == "1" {
            await HealthContextBridge.shared.refreshIfStale(maxAge: 0, waitLimit: 15)
            let live = HealthContextBridge.shared.fetchSleepMetrics()
            print(live.promptDescription)
            check(live.promptDescription.contains("live from Neon"), "Live Neon data")
        }
        print("HealthContextChecks: \(checks) checks passed")
    }
}
