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
        var p = fresh()
        p.consume(domain: yt, seconds: 150, now: start, curfew: false)
        p.consume(domain: ig, seconds: 149, now: start, curfew: false)
        check(p.remainingSeconds(for: fb, now: start) == 1, "Switching sites shares session")
        p.consume(domain: fb, seconds: 1, now: start, curfew: false)
        check(p.blockReason(for: yt, now: start, curfew: false) != nil, "Five-minute session blocks")
        check(p.blockReason(for: ig, now: start.addingTimeInterval(899), curfew: false) != nil, "Cooldown shared")
        p.refresh(now: start.addingTimeInterval(900), calendar: cal)
        check(p.blockReason(for: ig, now: start.addingTimeInterval(900), curfew: false) == nil, "Cooldown expires")
        check(p.spentSeconds == 300, "Cooldown doesn't reset daily use")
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
        check(restored.cooldownUntil == start.addingTimeInterval(1200), "Exception expiry starts cooldown")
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
