import Foundation
import Cocoa

public final class BrowserMonitor: @unchecked Sendable {
    public static let shared = BrowserMonitor()
    
    private let supportedBrowserNames: Set<String> = [
        "Google Chrome", "Chrome", "Safari", "Arc", "Brave Browser", "Microsoft Edge"
    ]
    
    // Cached compiled scripts for speed and low CPU usage
    private let chromeURLScript = NSAppleScript(source: "with timeout of 2 seconds\ntell application \"Google Chrome\" to if (count of windows) > 0 then return URL of active tab of front window\nend timeout")
    private let safariURLScript = NSAppleScript(source: "with timeout of 2 seconds\ntell application \"Safari\" to if (count of documents) > 0 then return URL of front document\nend timeout")
    private let arcURLScript = NSAppleScript(source: "with timeout of 2 seconds\ntell application \"Arc\" to if (count of windows) > 0 then return URL of active tab of front window\nend timeout")
    private let braveURLScript = NSAppleScript(source: "with timeout of 2 seconds\ntell application \"Brave Browser\" to if (count of windows) > 0 then return URL of active tab of front window\nend timeout")
    
    private let chromeCloseScript = NSAppleScript(source: "with timeout of 2 seconds\ntell application \"Google Chrome\" to if (count of windows) > 0 then close active tab of front window\nend timeout")
    private let safariCloseScript = NSAppleScript(source: "with timeout of 2 seconds\ntell application \"Safari\" to if (count of documents) > 0 then close current tab of front window\nend timeout")
    private let arcCloseScript = NSAppleScript(source: "with timeout of 2 seconds\ntell application \"Arc\" to if (count of windows) > 0 then close active tab of front window\nend timeout")
    private let braveCloseScript = NSAppleScript(source: "with timeout of 2 seconds\ntell application \"Brave Browser\" to if (count of windows) > 0 then close active tab of front window\nend timeout")
    
    private let edgeURLScript = NSAppleScript(source: "with timeout of 2 seconds\ntell application \"Microsoft Edge\" to if (count of windows) > 0 then return URL of active tab of front window\nend timeout")
    private let edgeCloseScript = NSAppleScript(source: "with timeout of 2 seconds\ntell application \"Microsoft Edge\" to if (count of windows) > 0 then close active tab of front window\nend timeout")

    public private(set) var lastReadError: String?

    private init() {}
    
    public func isBrowserApp(_ appName: String) -> Bool {
        return supportedBrowserNames.contains { appName.localizedCaseInsensitiveContains($0) }
    }
    
    /// Queries the frontmost URL of the active browser window.
    public func getActiveURL(for appName: String) -> String? {
        let script: NSAppleScript?
        if appName.localizedCaseInsensitiveContains("Chrome") {
            script = chromeURLScript
        } else if appName.localizedCaseInsensitiveContains("Safari") {
            script = safariURLScript
        } else if appName.localizedCaseInsensitiveContains("Arc") {
            script = arcURLScript
        } else if appName.localizedCaseInsensitiveContains("Brave") {
            script = braveURLScript
        } else if appName.localizedCaseInsensitiveContains("Edge") {
            script = edgeURLScript
        } else {
            return nil
        }
        
        var error: NSDictionary?
        let result = script?.executeAndReturnError(&error)
        if error == nil, let urlStr = result?.stringValue, !urlStr.isEmpty {
            lastReadError = nil
            return urlStr
        }
        if let error {
            lastReadError = "Curfew cannot read \(appName). Check System Settings → Privacy & Security → Automation → Curfew. (\(error[NSAppleScript.errorNumber] ?? "unknown"))"
        }
        return nil
    }
    
    /// Closes the currently active tab in the browser.
    public func closeActiveTab(for appName: String) {
        let script: NSAppleScript?
        if appName.localizedCaseInsensitiveContains("Chrome") {
            script = chromeCloseScript
        } else if appName.localizedCaseInsensitiveContains("Safari") {
            script = safariCloseScript
        } else if appName.localizedCaseInsensitiveContains("Arc") {
            script = arcCloseScript
        } else if appName.localizedCaseInsensitiveContains("Brave") {
            script = braveCloseScript
        } else if appName.localizedCaseInsensitiveContains("Edge") {
            script = edgeCloseScript
        } else {
            return
        }
        
        var error: NSDictionary?
        script?.executeAndReturnError(&error)
        if let err = error {
            print("[BrowserMonitor] Error closing tab in \(appName): \(err)")
        } else {
            print("[BrowserMonitor] Successfully closed active distraction tab in \(appName)")
        }
    }
    
    /// Compare-and-navigate prevents a stale timer from replacing the wrong page.
    @MainActor
    public func navigateActiveTab(for appName: String, expectedURL: String, to destination: String) -> Bool {
        let browser: String
        if appName.localizedCaseInsensitiveContains("Chrome") { browser = "Google Chrome" }
        else if appName.localizedCaseInsensitiveContains("Safari") { browser = "Safari" }
        else if appName.localizedCaseInsensitiveContains("Arc") { browser = "Arc" }
        else if appName.localizedCaseInsensitiveContains("Brave") { browser = "Brave Browser" }
        else if appName.localizedCaseInsensitiveContains("Edge") { browser = "Microsoft Edge" }
        else { return false }
        func quoted(_ value: String) -> String {
            "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ") + "\""
        }
        let tab = browser == "Safari" ? "current tab of front window" : "active tab of front window"
        let source = """
        with timeout of 2 seconds
        tell application \(quoted(browser))
            if (count of windows) = 0 then return false
            if URL of \(tab) is not \(quoted(expectedURL)) then return false
            set URL of \(tab) to \(quoted(destination))
            return true
        end tell
        end timeout
        """
        var error: NSDictionary?
        return NSAppleScript(source: source)?.executeAndReturnError(&error).booleanValue == true && error == nil
    }

    public func matchedQuotaDomain(for urlString: String) -> (key: String, quotaMinutes: Int)? {
        guard let domain = WebsitePolicy.domain(for: urlString) else { return nil }
        return (domain, WebsitePolicy.dailySeconds / 60)
    }
}
