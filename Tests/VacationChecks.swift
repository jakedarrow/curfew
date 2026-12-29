import Foundation

@main
struct VacationChecks {
    static func main() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))!
        }
        func trip(_ start: Int, _ end: Int) -> Vacation { Vacation(start: date(start, 15), end: date(end, 9), calendar: calendar) }
        var count = 0
        func check(_ value: Bool, _ name: String) { precondition(value, name); count += 1 }

        let away = trip(20, 23)
        check(!away.covers(date(19, 22), calendar: calendar), "The night before still has a bedtime")
        check(!away.covers(date(20, 2), calendar: calendar), "2 AM on the first day belongs to the night before")
        check(away.covers(date(20, 21, 30), calendar: calendar), "First night off")
        check(away.covers(date(23, 2), calendar: calendar), "2 AM on the day you're back is still the last night off")
        check(!away.covers(date(23, 21, 30), calendar: calendar), "Bedtime returns the night you're back")

        check(!trip(20, 23).isAllowed(replacing: nil, now: date(20, 21, 29), calendar: calendar), "Can't skip tonight")
        check(!trip(20, 23).isAllowed(replacing: nil, now: date(21, 0, 30), calendar: calendar), "Can't skip tonight after midnight")
        check(trip(21, 23).isAllowed(replacing: nil, now: date(20, 21, 29), calendar: calendar), "Can start tomorrow")
        check(!trip(21, 21).isAllowed(replacing: nil, now: date(20, 12), calendar: calendar), "Needs at least one night")
        check(trip(21, 28).isAllowed(replacing: away, now: date(21, 22), calendar: calendar), "Can extend while away")
        check(!trip(23, 28).isAllowed(replacing: away, now: date(23, 21), calendar: calendar), "Can't extend on the night you're back")
        print("PASS: \(count) vacation checks")
    }
}
