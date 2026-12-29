import Foundation
import CoreWLAN
import CoreLocation

public enum WiFiStrategyProfile: String, Sendable {
    case work = "Work Focus"
    case home = "Home Creative"
    case girlfriend = "Partner Sanctuary"
    case standard = "Standard"
}

/// Not used right now: bedtime applies on every network. Kept on purpose for later.
public final class WiFiTracker: NSObject, CLLocationManagerDelegate, @unchecked Sendable {
    public static let shared = WiFiTracker()
    
    private let lock = NSLock()
    private let refreshQueue = DispatchQueue(label: "com.jakedarrow.curfew.wifi", qos: .utility)
    private var lastRefreshTime: Date = .distantPast
    private var refreshInProgress = false
    private var cached = WiFiSnapshot()

    private struct WiFiSnapshot {
        var ssid = "Unknown"
        var connected = false
        var confirmed = false
        var profile: WiFiStrategyProfile = .home
        var updated = Date.distantPast
    }

    private var snapshot: WiFiSnapshot { lock.withLock { cached } }
    private var locationManager: CLLocationManager?
    
    public var currentSSID: String { snapshot.ssid }
    public var isConnected: Bool { snapshot.connected }
    public var isSSIDConfirmed: Bool { snapshot.confirmed && Date().timeIntervalSince(snapshot.updated) < 30 }
    public var currentProfile: WiFiStrategyProfile { snapshot.profile }

    private override init() {
        super.init()
        setupLocationManager()
        refresh(force: true)
    }
    
    private func setupLocationManager() {
        Task { @MainActor in
            let lm = CLLocationManager()
            self.locationManager = lm
            lm.delegate = self
            lm.desiredAccuracy = kCLLocationAccuracyThreeKilometers
            let status = lm.authorizationStatus
            if status == .notDetermined {
                lm.requestAlwaysAuthorization()
            }
        }
    }
    
    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        if status == .authorizedAlways {
            print("[WiFiTracker] Location authorization granted. Refreshing Wi-Fi SSID.")
            refresh(force: true)
        }
    }
    
    private func sanitizeSSID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != "<redacted>",
              trimmed != "<unknown>",
              !trimmed.hasPrefix("<") else {
            return nil
        }
        return trimmed
    }
    
    /// Callers only schedule work and read cached state. Never hold a lock across
    /// CoreWLAN, a subprocess, a delegate callback or a main-run-loop operation.
    public func refresh(force: Bool = false) {
        let now = Date()
        let shouldRefresh = lock.withLock {
            guard !refreshInProgress, force || now.timeIntervalSince(lastRefreshTime) >= 3 else { return false }
            refreshInProgress = true
            lastRefreshTime = now
            return true
        }
        guard shouldRefresh else { return }
        refreshQueue.async { [self] in
            let result = readNetworkSnapshot()
            lock.withLock {
                cached = result
                refreshInProgress = false
            }
        }
    }

    private func readNetworkSnapshot() -> WiFiSnapshot {
        let iface = CWWiFiClient.shared().interface()
        let ssid = sanitizeSSID(iface?.ssid()) ?? sanitizeSSID(fetchSSIDFromIPConfig(interface: iface?.interfaceName ?? "en0"))
        guard let ssid else {
            return WiFiSnapshot(ssid: iface?.powerOn() == true ? "Unknown" : "", connected: iface?.powerOn() ?? false, updated: Date())
        }
        let profile: WiFiStrategyProfile
        if Config.workWifiSSIDs.contains(where: { ssid.localizedCaseInsensitiveContains($0) }) { profile = .work }
        else if Config.homeWifiSSIDs.contains(where: { ssid.localizedCaseInsensitiveContains($0) }) { profile = .home }
        else if Config.girlfriendWifiSSIDs.contains(where: { ssid.localizedCaseInsensitiveContains($0) }) { profile = .girlfriend }
        else { profile = .standard }
        return WiFiSnapshot(ssid: ssid, connected: true, confirmed: true, profile: profile, updated: Date())
    }

    private func fetchSSIDFromIPConfig(interface: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/ipconfig")
        process.arguments = ["getsummary", interface]
        
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        
        do {
            try process.run()
            let deadline = Date().addingTimeInterval(2)
            while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
            if process.isRunning { process.terminate(); return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            guard let output = String(data: data, encoding: .utf8) else { return nil }
            for line in output.components(separatedBy: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("SSID : ") {
                    let ssid = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                    return sanitizeSSID(ssid)
                }
            }
        } catch {
            return nil
        }
        return nil
    }
    
    /// Returns true if a given SSID matches the configured curfew networks (e.g. "ExampleHomeWiFi").
    public func isCurfewSSID(_ ssid: String) -> Bool {
        guard let valid = sanitizeSSID(ssid) else { return false }
        let curfewNetworks = Config.curfewWifiSSIDs
        return curfewNetworks.contains { network in
            valid.localizedCaseInsensitiveContains(network) || network.localizedCaseInsensitiveContains(valid)
        }
    }
    
    /// Determines whether the current network environment should enforce curfew limiting.
    /// Returns `true` if:
    /// - Connected to a designated curfew network (e.g. "ExampleHomeWiFi").
    /// - Offline / disconnected / unconfirmed (prevents turning off Wi-Fi or hiding SSID as a bypass loophole).
    /// Returns `false` ONLY if connected to a confirmed away network.
    public func shouldEnforceCurfewNetwork() -> Bool {
        refresh()
        
        let value = snapshot
        guard value.connected, value.confirmed, Date().timeIntervalSince(value.updated) < 30,
              !value.ssid.isEmpty, value.ssid != "Unknown" else { return true }
        return isCurfewSSID(value.ssid)
    }
    
    /// Returns true if connected to a CONFIRMED away network (a verified connection that is NOT a curfew network).
    public var isConnectedToAwayNetwork: Bool {
        refresh()
        let value = snapshot
        guard value.connected, value.confirmed, Date().timeIntervalSince(value.updated) < 30,
              !value.ssid.isEmpty, value.ssid != "Unknown" else { return false }
        return !isCurfewSSID(value.ssid)
    }
}
