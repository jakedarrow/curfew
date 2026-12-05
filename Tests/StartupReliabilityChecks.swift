import Foundation

@main
struct StartupReliabilityChecks {
    static func main() throws {
        var count = 0
        func check(_ value: Bool, _ name: String) { precondition(value, name); count += 1 }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("curfew-startup-checks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        try StartupService.install(home: home)
        let path = StartupService.agentURL(home: home)
        let data = try Data(contentsOf: path)
        let config = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
        check(config["Label"] as? String == StartupService.label, "Stable service identity")
        check(config["ProgramArguments"] as? [String] == [StartupService.executable], "Installed app binary")
        check(config["RunAtLoad"] as? Bool == true, "Always launch at login")
        check(config["KeepAlive"] as? Bool == true, "Recover from normal exits as well as crashes")
        check(config["LimitLoadToSessionType"] as? String == "Aqua", "Only in a GUI login session")
        check(config["ThrottleInterval"] as? Int == 10, "Crash-loop throttle")
        check((config["EnvironmentVariables"] as? [String: String])?[StartupService.managedEnvironmentKey] == "1", "Managed instance handoff")
        check((config["StandardErrorPath"] as? String)?.hasSuffix("service-error.log") == true, "Persist recovery diagnostics")
        let before = try FileManager.default.attributesOfItem(atPath: path.path)[.modificationDate] as! Date
        try StartupService.install(home: home)
        let after = try FileManager.default.attributesOfItem(atPath: path.path)[.modificationDate] as! Date
        check(before == after, "Installation is idempotent")
        check(!FileManager.default.fileExists(atPath: home.appendingPathComponent("Library/Application Support/Curfew/state.json").path), "Staging never starts tracking")
        var health = MainLoopHealth()
        for tick in stride(from: 0.0, through: 300.0, by: 15) {
            check(health.probe(at: tick), "Responsive main loop stays healthy")
            health.acknowledge()
        }
        health = MainLoopHealth()
        for tick in stride(from: 0.0, to: 90.0, by: 15) { check(health.probe(at: tick), "Hang grace period") }
        check(!health.probe(at: 90), "Hung main loop triggers recovery")
        health = MainLoopHealth()
        check(health.probe(at: 0), "Initial probe")
        check(health.probe(at: 3600), "Sleep/suspension does not trigger false recovery")
        health.acknowledge()
        check(health.probe(at: 3615), "Wake-up acknowledgement recovers")
        // Exercise the real network cache while its background reader may be outstanding.
        // No AppKit event loop or enforcement is started by this test.
        let began = ProcessInfo.processInfo.systemUptime
        let wifi = WiFiTracker.shared
        for _ in 0..<1000 {
            wifi.refresh(force: true)
            _ = wifi.shouldEnforceCurfewNetwork()
            _ = wifi.isConnectedToAwayNetwork
            _ = wifi.currentSSID
        }
        check(ProcessInfo.processInfo.systemUptime - began < 2, "Wi-Fi callers don't wait for network IO")
        check(!wifi.isCurfewSSID("<redacted>"), "Unknown SSID cannot masquerade as confirmed home")
        print("PASS: \(count) startup, watchdog and nonblocking Wi-Fi checks")
    }
}
