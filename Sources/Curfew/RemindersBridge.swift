import Cocoa
import EventKit
import Foundation

public final class RemindersBridge: @unchecked Sendable {
    public static let shared = RemindersBridge()
    private let eventStore = EKEventStore()
    
    private init() {}
    
    /// Creates a high-priority follow-up reminder in Apple Reminders scheduled for tomorrow at the given hour/minute (default 6:00 PM).
    /// Uses native EventKit with seamless AppleScript fallback.
    public func createSmartNoReminder(
        taskTitle: String,
        notes: String,
        dueHour: Int = 18,
        dueMinute: Int = 0,
        completion: @escaping @Sendable (_ saved: Bool) -> Void
    ) {
        let cleanTitle = taskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return completion(false) }
        
        let calendar = Calendar.current
        var comps = calendar.dateComponents([.year, .month, .day], from: Date())
        if let day = comps.day {
            comps.day = day + 1
        }
        comps.hour = dueHour
        comps.minute = dueMinute
        comps.second = 0
        let dueDateComponents = comps
        
        // 1. Try Native EventKit First
        let saveViaEventKit: @Sendable (Bool) -> Void = { [weak self] granted in
            guard let self = self, granted else {
                print("[RemindersBridge] EventKit permission not granted, using AppleScript fallback.")
                self?.createReminderViaAppleScript(title: cleanTitle, notes: notes, dueHour: dueHour, dueMinute: dueMinute, completion: completion)
                return
            }
            
            guard let defaultList = self.eventStore.defaultCalendarForNewReminders() ?? self.eventStore.calendars(for: .reminder).first else {
                print("[RemindersBridge] No default reminder calendar found, using AppleScript fallback.")
                self.createReminderViaAppleScript(title: cleanTitle, notes: notes, dueHour: dueHour, dueMinute: dueMinute, completion: completion)
                return
            }
            
            let reminder = EKReminder(eventStore: self.eventStore)
            reminder.title = cleanTitle
            reminder.notes = notes
            reminder.calendar = defaultList
            reminder.priority = 1 // High Priority
            reminder.dueDateComponents = dueDateComponents
            
            if let dueDate = calendar.date(from: dueDateComponents) {
                reminder.addAlarm(EKAlarm(absoluteDate: dueDate))
            }
            
            do {
                try self.eventStore.save(reminder, commit: true)
                print("[RemindersBridge] ✅ Native EventKit created reminder: \"\(cleanTitle)\" for tomorrow at \(dueHour):\(dueMinute)")
                completion(true)
            } catch {
                print("[RemindersBridge] EventKit save error: \(error). Falling back to AppleScript.")
                self.createReminderViaAppleScript(title: cleanTitle, notes: notes, dueHour: dueHour, dueMinute: dueMinute, completion: completion)
            }
        }
        
        if #available(macOS 14.0, *) {
            eventStore.requestFullAccessToReminders { granted, _ in
                saveViaEventKit(granted)
            }
        } else {
            eventStore.requestAccess(to: .reminder) { granted, _ in
                saveViaEventKit(granted)
            }
        }
    }
    
    private func createReminderViaAppleScript(title: String, notes: String, dueHour: Int, dueMinute: Int, completion: @escaping @Sendable (Bool) -> Void) {
        let escapedTitle = title.replacingOccurrences(of: "\"", with: "\\\"")
        let escapedNotes = notes.replacingOccurrences(of: "\"", with: "\\\"")
        let secondsFromMidnight = (dueHour * 3600) + (dueMinute * 60)
        
        let scriptSource = """
        tell application "Reminders"
            set targetList to default list
            set tomorrowDate to (current date) + (1 * days)
            set time of tomorrowDate to \(secondsFromMidnight)
            tell targetList
                make new reminder with properties {name:"\(escapedTitle)", body:"\(escapedNotes)", due date:tomorrowDate, priority:1}
            end tell
        end tell
        """
        
        DispatchQueue.global(qos: .userInitiated).async {
            var error: NSDictionary?
            guard let script = NSAppleScript(source: scriptSource) else { return completion(false) }
            script.executeAndReturnError(&error)
            if let error { print("[RemindersBridge] AppleScript fallback error: \(error)") }
            completion(error == nil)
        }
    }
}
