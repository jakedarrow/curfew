import Foundation

/// Central configuration for Curfew.
/// Automatically loads custom user settings from `~/.config/curfew/config.json` if available,
/// falling back to safe generic defaults.
public struct Config: Sendable {
    private struct UserConfig: Codable {
        var weeknightBedtimeStartHour: Int?
        var weeknightBedtimeStartMinute: Int?
        var weeknightBedtimeEndHour: Int?
        var targetSleepHours: Double?
        var minimumAcceptableSleepHours: Double?
        var weekendAllowedApps: [String]?
        var weekendAlwaysBlockedDomains: [String]?
        var girlfriendContact: String?
        var testContact: String?
        var chimeIntervalSeconds: Double?
        var healthDbPath: String?
        var healthDatabaseUrl: String?
        var healthEnvFilePath: String?
        var healthAthleteId: String?
        var curfewWifiSSIDs: [String]?
        var workWifiSSIDs: [String]?
        var homeWifiSSIDs: [String]?
        var girlfriendWifiSSIDs: [String]?
        var debugForceCurfewActive: Bool?
        var testModeAutoDismissSeconds: Int?
        var idleThresholdSeconds: Double?
        var preLockWarningMinutes: [Int]?
        var defaultDailyLimitMinutes: Int?
        var focusQuotas: [String: Int]?
        var fileBypassPath: String?
        var hotCornerBypassEnabled: Bool?
        var siteOpenLimits: [String: Int]?
        var appOpenLimits: [String: Int]?
    }
    
    private static let loadedUserConfig: UserConfig? = {
        let configPath: URL
        if let override = ProcessInfo.processInfo.environment["CURFEW_CONFIG"], !override.isEmpty {
            configPath = URL(fileURLWithPath: override)
        } else {
            configPath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/curfew/config.json")
        }
        guard let data = try? Data(contentsOf: configPath),
              let config = try? JSONDecoder().decode(UserConfig.self, from: data) else {
            return nil
        }
        return config
    }()
    
    // MARK: - Bedtime & Curfew Rules
    public static let weeknightBedtimeStartHour: Int = loadedUserConfig?.weeknightBedtimeStartHour ?? 22
    public static let weeknightBedtimeStartMinute: Int = min(59, max(0, loadedUserConfig?.weeknightBedtimeStartMinute ?? 0))
    public static var weeknightBedtimeStartMinutes: Int { weeknightBedtimeStartHour * 60 + weeknightBedtimeStartMinute }
    public static var bedtimeStartFormatted: String { formatted(hour: weeknightBedtimeStartHour, minute: weeknightBedtimeStartMinute) }
    public static var bedtimeEndFormatted: String { formatted(hour: weeknightBedtimeEndHour, minute: 0) }

    private static func formatted(hour: Int, minute: Int) -> String {
        String(format: "%d:%02d %@", hour % 12 == 0 ? 12 : hour % 12, minute, hour >= 12 ? "PM" : "AM")
    }

    public static func minutesPastCurfew(for date: Date = Date(), calendar: Calendar = .current) -> Int {
        let hour = calendar.component(.hour, from: date)
        let minutes = hour * 60 + calendar.component(.minute, from: date)
        if minutes >= weeknightBedtimeStartMinutes { return minutes - weeknightBedtimeStartMinutes }
        if hour < weeknightBedtimeEndHour { return minutes + 24 * 60 - weeknightBedtimeStartMinutes }
        return 0
    }

    public static let weeknightBedtimeEndHour: Int = loadedUserConfig?.weeknightBedtimeEndHour ?? 5
    
    // Optimal sleep baseline (8.0h for recovery, critical floor 7.0h)
    public static let targetSleepHours: Double = loadedUserConfig?.targetSleepHours ?? 8.0
    public static let minimumAcceptableSleepHours: Double = loadedUserConfig?.minimumAcceptableSleepHours ?? 7.0
    
    // MARK: - Weekend Rules
    public static let weekendAllowedApps: [String] = loadedUserConfig?.weekendAllowedApps ?? [
        "Logic Pro", "Xcode", "Visual Studio Code", "Terminal", "Finder", "Ableton Live"
    ]
    public static let weekendAlwaysBlockedDomains: [String] = loadedUserConfig?.weekendAlwaysBlockedDomains ?? [
        "youtube.com", "instagram.com", "reddit.com", "twitter.com", "x.com", "tiktok.com"
    ]
    
    // MARK: - Daytime Focus & Domain Quotas
    public static let focusQuotas: [String: Int] = loadedUserConfig?.focusQuotas ?? [
        "youtube.com": 15,
        "facebook.com/marketplace": 5,
        "instagram.com": 5
    ]
    
    // MARK: - Daily Open Limits
    /// Opens per day by site and by app. Anything not listed is unlimited.
    public static let openLimits = OpenLimits(sites: loadedUserConfig?.siteOpenLimits ?? [:], apps: loadedUserConfig?.appOpenLimits ?? [:])

    // MARK: - Social Stake / Emergency Contact
    public static let girlfriendContact: String = loadedUserConfig?.girlfriendContact ?? "+10000000000"
    
    /// Receives override texts from test mode and preview. Without it, tests only show the message.
    public static let testContact: String? = loadedUserConfig?.testContact.flatMap { $0.isEmpty ? nil : $0 }
    
    // MARK: - Ambient Chime
    public static let chimeIntervalSeconds: TimeInterval = loadedUserConfig?.chimeIntervalSeconds ?? 60.0
    
    // MARK: - HealthKit Sleep Data
    /// Live source: the PersonalTrainer Neon database, read over Neon's HTTPS SQL endpoint.
    /// The connection string comes from `healthDatabaseUrl`, else `DATABASE_URL` in `healthEnvFilePath`.
    public static let healthDatabaseUrl: String? = loadedUserConfig?.healthDatabaseUrl
    public static let healthEnvFilePath: String = loadedUserConfig?.healthEnvFilePath ?? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Developer/PersonalTrainer/.env"
    }()
    /// `daily_metrics.athlete_id` whose sleep is read. Neon is skipped when unset.
    public static let healthAthleteId: String? = loadedUserConfig?.healthAthleteId

    /// Offline fallback: a local SQLite export with a `nightly_sleep` table.
    public static let healthDbPath: String = loadedUserConfig?.healthDbPath ?? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Developer/PersonalTrainer/data/healthkit_history.db"
    }()
    
    // MARK: - Key Wi-Fi Networks
    /// Networks where the bedtime lock applies; falls back to `homeWifiSSIDs`.
    /// Empty by default, so every identified network counts as away until the user names one.
    public static let curfewWifiSSIDs: [String] = loadedUserConfig?.curfewWifiSSIDs ?? loadedUserConfig?.homeWifiSSIDs ?? []
    public static let workWifiSSIDs: [String] = loadedUserConfig?.workWifiSSIDs ?? ["WorkWiFi"]
    public static let homeWifiSSIDs: [String] = loadedUserConfig?.homeWifiSSIDs ?? []
    public static let girlfriendWifiSSIDs: [String] = loadedUserConfig?.girlfriendWifiSSIDs ?? ["PartnerWiFi"]
    
    // MARK: - Schedule Helpers
    /// Checks whether the given date is in a weeknight evening (Sunday night through Thursday night).
    public static func isWeeknightEvening(for date: Date = Date(), calendar: Calendar = .current) -> Bool {
        let weekday = calendar.component(.weekday, from: date)
        // Sunday = 1, Monday = 2, Tuesday = 3, Wednesday = 4, Thursday = 5
        return [1, 2, 3, 4, 5].contains(weekday)
    }
    
    /// Checks whether the given date is within the active weeknight curfew window
    /// (configured bedtime through midnight Sun-Thu, continuing until the end hour Mon-Fri).
    public static func isWithinWeeknightCurfewWindow(for date: Date = Date(), calendar: Calendar = .current) -> Bool {
        let hour = calendar.component(.hour, from: date)
        let weekday = calendar.component(.weekday, from: date)
        
        if hour * 60 + calendar.component(.minute, from: date) >= weeknightBedtimeStartMinutes {
            // Sunday night through Thursday night before midnight
            return [1, 2, 3, 4, 5].contains(weekday)
        } else if hour < weeknightBedtimeEndHour {
            // Monday morning through Friday morning after midnight (continuation of Sun-Thu night)
            return [2, 3, 4, 5, 6].contains(weekday)
        }
        return false
    }
    
    /// Checks whether the given date falls on a weekend night (Friday night or Saturday night).
    public static func isWeekendNight(for date: Date = Date(), calendar: Calendar = .current) -> Bool {
        let hour = calendar.component(.hour, from: date)
        let weekday = calendar.component(.weekday, from: date)
        
        if hour >= 18 {
            return weekday == 6 || weekday == 7 // Friday evening or Saturday evening
        } else if hour < 12 {
            return weekday == 7 || weekday == 1 // Saturday morning (from Fri night) or Sunday morning (from Sat night)
        }
        return weekday == 7 // Saturday day
    }
    
    // MARK: - Developer / Testing Mode Safeguards
    public static let debugForceCurfewActive: Bool = loadedUserConfig?.debugForceCurfewActive ?? false
    public static let testModeAutoDismissSeconds: Int = loadedUserConfig?.testModeAutoDismissSeconds ?? 20
    public static let idleThresholdSeconds: Double = loadedUserConfig?.idleThresholdSeconds ?? 300.0
    public static let preLockWarningMinutes: [Int] = loadedUserConfig?.preLockWarningMinutes ?? [15, 5, 1]
    public static let defaultDailyLimitMinutes: Int = loadedUserConfig?.defaultDailyLimitMinutes ?? 45
    public static let fileBypassPath: String = loadedUserConfig?.fileBypassPath ?? "/tmp/sst_unlock"
    public static let hotCornerBypassEnabled: Bool = loadedUserConfig?.hotCornerBypassEnabled ?? true
}
