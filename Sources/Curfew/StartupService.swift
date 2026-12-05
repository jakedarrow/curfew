import Foundation

/// Curfew always runs as a per-user launchd job. Opening the app simply ensures
/// that job is running; there is no optional login toggle or separate app instance.
public enum StartupService {
    public static let label = "com.jakedarrow.curfew"
    public static let managedEnvironmentKey = "CURFEW_LAUNCHD_MANAGED"
    public static let executable = "/Applications/Curfew.app/Contents/MacOS/Curfew"

    public static func configuration(home: URL) -> [String: Any] {
        let logs = home.appendingPathComponent("Library/Logs/Curfew")
        return [
            "Label": label,
            "ProgramArguments": [executable],
            "EnvironmentVariables": [managedEnvironmentKey: "1"],
            "RunAtLoad": true,
            "KeepAlive": true,
            "ThrottleInterval": 10,
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": "Aqua",
            "StandardOutPath": logs.appendingPathComponent("service.log").path,
            "StandardErrorPath": logs.appendingPathComponent("service-error.log").path
        ]
    }

    public static func agentURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    /// Installs the next-login configuration only. It never loads or launches a job.
    public static func install(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let fm = FileManager.default
        let agent = agentURL(home: home)
        try fm.createDirectory(at: agent.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent("Library/Logs/Curfew"), withIntermediateDirectories: true,
                              attributes: [.posixPermissions: 0o700])
        let config = configuration(home: home)
        if let old = try? Data(contentsOf: agent),
           let decoded = try? PropertyListSerialization.propertyList(from: old, format: nil) as? [String: Any],
           NSDictionary(dictionary: decoded).isEqual(to: config) { return }
        let data = try PropertyListSerialization.data(fromPropertyList: config, format: .xml, options: 0)
        try data.write(to: agent, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: agent.path)
    }

    /// Explicit activation, separate from staging so maintenance never locks the user out.
    public static func start() throws {
        let domain = "gui/\(getuid())"
        let target = "\(domain)/\(label)"
        try command(["enable", target])
        if try status(["print", target]) == 0 {
            try command(["kickstart", target]) // No -k: never restart an already managed app.
        } else {
            try command(["bootstrap", domain, agentURL().path])
        }
    }

    private static func command(_ args: [String]) throws {
        let code = try status(args)
        guard code == 0 else {
            throw NSError(domain: "Curfew.Startup", code: Int(code), userInfo: [NSLocalizedDescriptionKey: "launchctl \(args.first ?? "") failed (\(code))"])
        }
    }

    private static func status(_ args: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.standardError
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
}
