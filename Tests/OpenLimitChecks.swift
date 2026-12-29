import Foundation

@main
struct OpenLimitChecks {
    static func main() throws {
        var passed = 0
        func check(_ condition: Bool, _ name: String) {
            guard condition else { print("FAIL: \(name)"); exit(1) }
            passed += 1
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let noon = calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 12))!
        func at(_ seconds: TimeInterval) -> Date { noon.addingTimeInterval(seconds) }

        // Matching
        let limits = OpenLimits(
            sites: ["https://www.YouTube.com/": 5, "facebook.com/marketplace": 1, "facebook.com": 3, "reddit.com": 2, "bad.com": -1],
            apps: ["Discord": 2, "com.tinyspeck.slackmacgap": 4])
        check(limits.sites["youtube.com"] == 5, "Site names are normalized")
        check(limits.sites["bad.com"] == nil, "Negative limits are ignored")
        check(limits.siteKey(for: "https://m.youtube.com/watch?v=1") == "site:youtube.com", "Subdomains match")
        check(limits.siteKey(for: "https://youtu.be/abc") == "site:youtube.com", "Known short links match their site")
        check(limits.siteKey(for: "https://notyoutube.com") == nil, "Lookalike hosts don't match")
        check(limits.siteKey(for: "https://youtube.com.evil.test") == nil, "Suffix hosts don't match")
        check(limits.siteKey(for: "https://www.facebook.com/marketplace/item/1") == "site:facebook.com/marketplace", "The most specific limit wins")
        check(limits.siteKey(for: "https://www.facebook.com/marketplaces") == "site:facebook.com", "Paths match whole segments")
        check(limits.siteKey(for: "file:///reddit.com") == nil, "Only web pages match")
        check(limits.appKey(name: "discord", bundleID: "x") == "app:Discord", "Apps match by name")
        check(limits.appKey(name: "Slack", bundleID: "com.tinyspeck.slackmacgap") == "app:com.tinyspeck.slackmacgap", "Apps match by bundle ID")
        check(limits.appKey(name: "Notes", bundleID: "com.apple.Notes") == nil, "Other apps are unlimited")

        // Counting
        let key = "site:youtube.com"
        var policy = OpenLimitPolicy()
        policy.refresh(now: noon, calendar: calendar)
        check(policy.summary(for: key, limit: 2) == "2 of 2 opens left", "Starts full")
        for second in 0...300 { policy.use(key, limit: 2, now: at(Double(second))) }
        check(policy.records[key]?.used == 1, "One long visit is one open")
        policy.use(key, limit: 2, now: at(330))
        check(policy.records[key]?.used == 1, "Back within 30 seconds continues the open")
        policy.use(key, limit: 2, now: at(361))
        check(policy.records[key]?.used == 2, "Back after 30 seconds is a new open")
        check(!policy.isBlocked(key, limit: 2, now: at(365)), "The last open can be finished")
        check(policy.isBlocked(key, limit: 2, now: at(392)), "Blocked after the last open ends")
        check((400...500).allSatisfy { !policy.use(key, limit: 2, now: at(Double($0))) }, "Blocked visits are refused")
        check(policy.records[key]?.used == 2, "Blocked attempts don't count")
        check(policy.blockReason(for: key, limit: 2, now: at(500)) == "You've used all 2 opens of youtube.com today. Opens reset at midnight.", "Says why")
        check(policy.blockReason(for: "app:X", limit: 0, now: noon) == "X has no opens today. Opens reset at midnight.", "Zero limit wording")
        check(!policy.isBlocked("app:Discord", limit: 2, now: at(500)), "Counts are separate")

        // Extra opens
        policy.grantExtraOpen(key)
        check(policy.opens(for: key, limit: 2) == (1, 3), "An approval adds exactly one")
        policy.use(key, limit: 2, now: at(600))
        check(policy.isBlocked(key, limit: 2, now: at(640)), "An extra open is used once")

        // Done
        var done = OpenLimitPolicy()
        done.refresh(now: noon, calendar: calendar)
        done.use(key, limit: 1, now: noon)
        done.finish(key)
        check(done.isBlocked(key, limit: 1, now: at(1)), "Done ends the open at once")

        // Saving
        let restored = try JSONDecoder().decode(OpenLimitPolicy.self, from: JSONEncoder().encode(policy))
        check(restored == policy, "Counts survive a restart")

        // Midnight
        let midnight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 29))!
        var night = OpenLimitPolicy()
        night.refresh(now: midnight - 20, calendar: calendar)
        night.use(key, limit: 1, now: midnight - 20)
        night.use("app:Discord", limit: 1, now: midnight - 20)
        night.finish("app:Discord")
        night.grantExtraOpen(key)
        night.refresh(now: midnight + 1, calendar: calendar)
        check(night.opens(for: key, limit: 1) == (1, 1), "Midnight resets opens and extras")
        check(night.isOpen(key, now: midnight + 1), "An open in progress carries over midnight")
        check(!night.isOpen("app:Discord", now: midnight + 1), "A finished open doesn't")

        // Shared approval cap
        var web = WebsitePolicy()
        web.refresh(now: noon)
        check(!web.countOpenApproval(now: noon, curfew: true), "No approvals during bedtime")
        check(web.countOpenApproval(now: noon, curfew: false) && web.countOpenApproval(now: noon, curfew: false), "Two approvals a day")
        check(!web.countOpenApproval(now: noon, curfew: false), "The third approval is refused")

        print("\(passed) open limit checks passed")
    }
}
