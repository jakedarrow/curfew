import Foundation

@main
struct WebsitePolicyChecks {
    static func main() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let start = cal.date(from: DateComponents(year: 2026, month: 10, day: 26, hour: 12))!
        var checks = 0
        func check(_ condition: Bool, _ name: String) {
            precondition(condition, name)
            checks += 1
        }
        func fresh() -> WebsitePolicy { var p = WebsitePolicy(); p.refresh(now: start, calendar: cal); return p }
        let yt = "youtube.com", ig = "instagram.com", fb = "facebook.com/marketplace"
        check(WebsitePolicy.domain(for: "https://www.youtube.com/watch?v=1") == yt, "YouTube")
        check(WebsitePolicy.domain(for: "https://youtu.be/1") == yt, "Short URLs")
        check(WebsitePolicy.domain(for: "https://m.facebook.com/marketplace/search/?query=desk") == fb, "Marketplace")
        check(WebsitePolicy.domain(for: "https://facebook.com/marketplacefake") == nil, "Path boundary")
        check(WebsitePolicy.domain(for: "https://evilfacebook.com/marketplace/") == nil, "Host boundary")
        check(WebsitePolicy.domain(for: "https://example.org/?url=facebook.com/marketplace") == nil, "Query spoof")
        check(WebsitePolicy.domain(for: "file:///youtube.com") == nil, "Non-web URL")
        // Simulates AppTracker: one refresh + one-second charge per tick while a site is in front.
        func browse(_ p: inout WebsitePolicy, _ domain: String, from t: Int, seconds: Int) {
            for i in 0..<seconds {
                let now = start.addingTimeInterval(Double(t + i))
                p.refresh(now: now, calendar: cal)
                p.consume(domain: domain, seconds: 1, now: now, curfew: false)
            }
        }
        func at(_ t: Int) -> Date { start.addingTimeInterval(Double(t)) }
        var p = fresh()
        p.consume(domain: yt, seconds: 150, now: start, curfew: false)
        p.consume(domain: ig, seconds: 149, now: start, curfew: false)
        check(p.remainingSeconds(for: fb, now: start) == 1, "Switching sites shares balance")
        p.consume(domain: fb, seconds: 1, now: start, curfew: false)
        check(p.blockReason(for: yt, now: start, curfew: false) != nil, "Empty balance blocks")
        // Empty: 30 s visit gap, then 6 s away per second of balance; a new visit needs 1 minute (360s + 30s = 390s).
        p.refresh(now: at(389), calendar: cal)
        check(p.blockReason(for: ig, now: at(389), curfew: false) != nil, "Block shared until a minute refills")
        check(p.blockReason(for: ig, now: at(389), curfew: false)?.contains("1 minute") == true, "Wait message")
        p.refresh(now: at(390), calendar: cal)
        check(p.balanceSeconds == 60 && p.blockReason(for: ig, now: at(390), curfew: false) == nil, "One refilled minute reopens")
        p.refresh(now: at(1830), calendar: cal)
        check(p.balanceSeconds == 300, "30 minutes away refills the full balance")
        check(p.spentSeconds == 300, "Refill doesn't reset daily use")

        // The reported problem: 4:55 used, then an hour away, used to leave only 5 seconds.
        p = fresh()
        browse(&p, yt, from: 0, seconds: 295)
        check(p.balanceSeconds == 5, "4:55 used leaves 5 seconds")
        p.refresh(now: at(295 + 3600), calendar: cal)
        check(p.balanceSeconds == 300, "An hour away restores the full balance")
        p.refresh(now: at(295 + 7200), calendar: cal)
        check(p.balanceSeconds == 300, "Balance caps at five minutes")

        // Leaving early keeps the rest; no reason to burn it.
        p = fresh()
        browse(&p, yt, from: 0, seconds: 90)
        p.refresh(now: at(120), calendar: cal)
        check(p.balanceSeconds == 210 && p.blockReason(for: yt, now: at(120), curfew: false) == nil, "Unused balance stays available")

        // Minimum charge: a 10-second check-in costs a full minute.
        p = fresh()
        browse(&p, ig, from: 0, seconds: 10)
        check(p.balanceSeconds == 240 && p.remainingSeconds(for: ig, now: at(10)) == 290, "Open charges a minute up front")
        browse(&p, yt, from: 20, seconds: 10) // Back within 30 s: same visit, prepaid minute covers it.
        check(p.balanceSeconds == 240, "Return within the gap is the same visit")
        browse(&p, yt, from: 30, seconds: 50)
        check(p.balanceSeconds == 230, "Time past the first minute draws on the balance")
        p = fresh()
        browse(&p, ig, from: 0, seconds: 5)
        browse(&p, ig, from: 100, seconds: 5)
        browse(&p, ig, from: 200, seconds: 5)
        // Gap between visits: 100 - (4 + 30) = 66s -> 66 / 6 = 11s refilled per gap.
        check(p.balanceSeconds == 300 - 3 * 60 + 2 * 11, "Repeated quick check-ins each cost a minute (minus refill between)")
        p.sessionSpentSeconds = 250
        p.refilledThrough = at(400)
        p.refresh(now: at(400), calendar: cal)
        check(p.blockReason(for: ig, now: at(400), curfew: false) != nil, "Less than a minute can't start a visit")

        // Partial refills keep fractional progress (6s away = 1s refilled).
        p = fresh()
        browse(&p, yt, from: 0, seconds: 120)
        p.refresh(now: at(119 + 30 + 8), calendar: cal)
        check(p.balanceSeconds == 181, "Eight seconds away refills one second")
        p.refresh(now: at(119 + 30 + 12), calendar: cal)
        check(p.balanceSeconds == 182, "Remainder carries to the next refill")

        // Done button: keep the balance, close the tab out, then refill (30s / 6 = 5s).
        p = fresh()
        browse(&p, yt, from: 0, seconds: 90)
        p.finishVisit(now: at(90))
        check(p.balanceSeconds == 210, "Done keeps unused balance")
        check(p.blockReason(for: yt, now: at(91), curfew: false) != nil, "Done pauses the open tab")
        p.refresh(now: at(120), calendar: cal)
        check(p.blockReason(for: yt, now: at(120), curfew: false) == nil, "Can return after the pause")
        check(p.balanceSeconds == 215, "Refill starts right after Done")
        p.consume(domain: yt, seconds: 1, now: at(120), curfew: false)
        check(p.balanceSeconds == 155, "Returning after Done is a new visit")

        // State files written before the refilling balance still load.
        let legacy = #"{"day":"2026-10-26","spentSeconds":420,"sessionSpentSeconds":120,"exceptionCount":0,"attemptCount":1}"#
        var migrated = try JSONDecoder().decode(WebsitePolicy.self, from: Data(legacy.utf8))
        migrated.refresh(now: start, calendar: cal)
        check(migrated.spentSeconds == 420 && migrated.balanceSeconds == 180, "Legacy state decodes")
        migrated.refresh(now: at(30), calendar: cal)
        check(migrated.balanceSeconds == 185, "Legacy debt refills")
        p = fresh()
        p.spentSeconds = 1200
        check(p.blockReason(for: fb, now: start.addingTimeInterval(901), curfew: false) != nil, "Daily budget")
        check(p.beginRequest(now: start, curfew: false), "First request")
        check(!p.beginRequest(now: start.addingTimeInterval(59), curfew: false), "Request retry delay")
        check(p.grant(domain: yt, seconds: 9999, scope: "tutorial", now: start, curfew: false), "Grant")
        check(p.exceptionUntil == start.addingTimeInterval(300), "Hard five-minute cap")
        check(p.blockReason(for: yt, now: start, curfew: false) == nil, "Exception bypasses daily limit on named site")
        check(p.blockReason(for: ig, now: start, curfew: false) != nil, "Exception never opens another site")
        check(p.blockReason(for: yt, now: start, curfew: true) != nil, "Curfew overrides existing exception")
        check(!p.grant(domain: ig, seconds: 60, scope: "DM", now: start, curfew: false), "Cannot stack exceptions")
        let data = try JSONEncoder().encode(p)
        var restored = try JSONDecoder().decode(WebsitePolicy.self, from: data)
        check(restored.spentSeconds == 1200 && restored.exceptionCount == 1 && restored.attemptCount == 1, "Restart persists limits")
        restored.refresh(now: start.addingTimeInterval(300), calendar: cal)
        check(!restored.hasException(for: yt, now: start.addingTimeInterval(300)), "Exception expires")
        check(restored.cooldownUntil == start.addingTimeInterval(2100), "Exception expiry starts 30-minute cooldown")
        check(restored.beginRequest(now: start.addingTimeInterval(301), curfew: false), "Second request")
        check(restored.grant(domain: fb, seconds: 60, scope: "buyer", now: start.addingTimeInterval(301), curfew: false), "Second approval")
        restored.refresh(now: start.addingTimeInterval(362), calendar: cal)
        check(!restored.beginRequest(now: start.addingTimeInterval(362), curfew: false), "Two approvals per day")
        p = fresh()
        for n in 0..<3 { check(p.beginRequest(now: start.addingTimeInterval(Double(n * 61)), curfew: false), "Count denied/unavailable attempts") }
        check(!p.beginRequest(now: start.addingTimeInterval(200), curfew: false), "Three attempts per day")
        check(!fresh().hasException(for: yt, now: start), "No implicit access")
        p = fresh()
        check(!p.beginRequest(now: start, curfew: true), "No request at bedtime")
        check(!p.grant(domain: yt, seconds: 60, scope: "test", now: start, curfew: true), "Delayed approval can't cross bedtime")
        check(!p.grant(domain: "evil.test", seconds: 60, scope: "test", now: start, curfew: false), "Unknown site denied")
        check(!p.grant(domain: yt, seconds: 0, scope: "test", now: start, curfew: false), "Zero grant denied")
        p.consume(domain: yt, seconds: 100, now: start, curfew: true)
        check(p.spentSeconds == 0, "Blocked page never charged")
        let midnight = cal.date(from: DateComponents(year: 2026, month: 10, day: 27))!
        p.spentSeconds = 1200
        p.sessionSpentSeconds = 299
        p.endSession(now: midnight.addingTimeInterval(-60))
        p.refresh(now: midnight, calendar: cal)
        check(p.spentSeconds == 0 && p.attemptCount == 0, "Local midnight rollover")
        check(p.blockReason(for: yt, now: midnight, curfew: false) != nil, "Cooldown survives midnight")
        check(WebsitePolicy.validatedGrant(decision: "denied", granted: 3, requested: 5) == 0, "Contradictory denial stays denied")
        check(WebsitePolicy.validatedGrant(decision: "approved", granted: 0, requested: 5) == 0, "Zero model grant stays denied")
        check(WebsitePolicy.validatedGrant(decision: "approved", granted: 30, requested: 1) == 1, "Cannot exceed requested duration")
        check(WebsitePolicy.validatedGrant(decision: "counter_offer", granted: 99, requested: 99) == 5, "Model cap")
        check(WebsitePolicy.validatedGrant(decision: "maybe", granted: 5, requested: 5) == 0, "Unknown decision denied")
        check(WebsitePolicy.validatedGrant(decision: "approved", granted: -1, requested: 5) == 0, "Negative denied")
        print("PASS: \(checks) website policy checks")
    }
}
