import Foundation

@main
struct CurfewScheduleChecks {
    static func main() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))!
        }
        let cases: [(Date, Bool)] = [
            (date(28, 21, 29), false), (date(28, 21, 30), true),
            (date(28, 22, 0), true), (date(29, 4, 59), true),
            (date(29, 5, 0), false), (date(29, 7, 30), false),
            (date(30, 21, 30), false), (date(25, 21, 30), true)
        ]
        for (date, expected) in cases {
            precondition(Config.isWithinWeeknightCurfewWindow(for: date, calendar: calendar) == expected)
        }
        print("PASS: 8 installed-schedule boundary checks (9:30 PM–5 AM weeknights)")
    }
}
