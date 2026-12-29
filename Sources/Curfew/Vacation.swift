import Cocoa

/// Nights without a bedtime. It's the only thing that pauses it: which network the Mac is on doesn't matter.
public struct Vacation: Codable, Sendable, Equatable {
    /// The first night off.
    public let start: Date
    /// The day you're back. Bedtime returns that night.
    public let end: Date

    public init(start: Date, end: Date, calendar: Calendar = .current) {
        self.start = calendar.startOfDay(for: start)
        self.end = calendar.startOfDay(for: end)
    }

    /// The evening a moment belongs to, so 2 AM still counts as the night before.
    public static func night(of now: Date, calendar: Calendar = .current) -> Date {
        let evening = calendar.date(byAdding: .hour, value: -Config.weeknightBedtimeEndHour, to: now) ?? now
        return calendar.startOfDay(for: evening)
    }

    public func covers(_ now: Date, calendar: Calendar = .current) -> Bool {
        let night = Self.night(of: now, calendar: calendar)
        return night >= start && night < end
    }

    /// The first night a vacation can start: tomorrow, or tonight if tonight is already off.
    public static func earliestStart(replacing current: Vacation?, now: Date, calendar: Calendar = .current) -> Date {
        let tonight = night(of: now, calendar: calendar)
        if current?.covers(now, calendar: calendar) == true { return tonight }
        return calendar.date(byAdding: .day, value: 1, to: tonight) ?? tonight
    }

    /// Planning ahead is fine. Deciding tonight that tonight doesn't count isn't.
    public func isAllowed(replacing current: Vacation?, now: Date, calendar: Calendar = .current) -> Bool {
        end > start && start >= Self.earliestStart(replacing: current, now: now, calendar: calendar)
    }
}

public enum Bedtime {
    /// Bedtime applies on every network, on weeknights, unless you're on vacation.
    public static func isOn(at now: Date = Date()) -> Bool {
        Config.isWithinWeeknightCurfewWindow(for: now) && !isVacation(at: now)
    }

    public static func isVacation(at now: Date = Date()) -> Bool {
        StorageManager.shared.state.vacation?.covers(now) == true
    }
}

@MainActor
enum VacationWindow {
    static func format(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).day()) }

    static var menuTitle: String {
        guard let vacation = StorageManager.shared.state.vacation, vacation.end > Vacation.night(of: Date()) else { return "Vacation…" }
        return "Vacation: \(format(vacation.start)) to \(format(vacation.end))…"
    }

    static func present() {
        let now = Date()
        let saved = StorageManager.shared.state.vacation
        let current = saved.flatMap { $0.end > Vacation.night(of: now) ? $0 : nil }
        let earliest = Vacation.earliestStart(replacing: current, now: now)
        let day: TimeInterval = 86_400

        let start = picker(max(current?.start ?? earliest, earliest), earliest: earliest)
        let end = picker(current?.end ?? earliest.addingTimeInterval(3 * day), earliest: earliest.addingTimeInterval(day))
        let grid = NSGridView(views: [[NSTextField(labelWithString: "First night off"), start], [NSTextField(labelWithString: "Back home"), end]])
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 10
        grid.columnSpacing = 12
        grid.column(at: 0).xPlacement = .trailing
        grid.frame.size = grid.fittingSize

        let alert = NSAlert()
        alert.messageText = "Vacation"
        alert.informativeText = "There's no bedtime until the night you're back. " + (current?.covers(now) == true
            ? "Ending it now turns bedtime back on tonight."
            : "It can start tomorrow at the earliest. Website limits stay on.")
        alert.accessoryView = grid
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        if current != nil { alert.addButton(withTitle: current?.covers(now) == true ? "End Now" : "Remove") }
        NSApp.activate(ignoringOtherApps: true)

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let proposed = Vacation(start: start.dateValue, end: end.dateValue)
            // Check again: the window may have been open past a day change.
            guard proposed.isAllowed(replacing: StorageManager.shared.state.vacation, now: Date()) else {
                let problem = NSAlert()
                problem.messageText = "Check the dates"
                problem.informativeText = "The day you're back has to be after your first night off, and it can't start before tomorrow."
                problem.runModal()
                return present()
            }
            StorageManager.shared.update { $0.vacation = proposed }
        case .alertThirdButtonReturn:
            StorageManager.shared.update { $0.vacation = nil }
        default:
            break
        }
    }

    private static func picker(_ date: Date, earliest: Date) -> NSDatePicker {
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = .yearMonthDay
        picker.minDate = earliest
        picker.dateValue = date
        // Its natural width cuts off the last digit of the year.
        picker.widthAnchor.constraint(equalToConstant: 120).isActive = true
        return picker
    }
}
