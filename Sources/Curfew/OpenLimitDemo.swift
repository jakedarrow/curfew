import Cocoa

/// Safe demos of open limits. Counts go in the folder given, and no tracker, bridge, bedtime overlay or
/// login service is started, so a demo never touches the installed Curfew.
@MainActor
enum OpenLimitDemo {
    static func runIfRequested(app: NSApplication) -> Bool {
        let arguments = CommandLine.arguments
        func values(after flag: String, count: Int) -> [String]? {
            guard let index = arguments.firstIndex(of: flag), arguments.count > index + count else { return nil }
            return Array(arguments[(index + 1)...(index + count)])
        }
        if let v = values(after: "--demo-open-limit", count: 3), let limit = Int(v[2]) {
            limitOpens(of: v[1], limit: limit, directory: URL(fileURLWithPath: v[0]))
        } else if let v = values(after: "--demo-phone-server", count: 1) {
            servePhone(directory: URL(fileURLWithPath: v[0]))
        } else if let v = values(after: "--demo-pair-window", count: 1) {
            let server = PhoneRequestServer(secretURL: URL(fileURLWithPath: v[0]).appendingPathComponent("phone-pairing")) { _ in nil }
            server.pair().map(PhonePairingWindow.shared.present(link:))
        } else {
            return false
        }
        app.run()
        return true
    }

    /// Enforces a real limit on one real app, or on one site ("example.com") in Safari. Everything else is ignored.
    /// A line on standard input is submitted as a request, as if typed in the window.
    private static func limitOpens(of name: String, limit: Int, directory: URL) {
        let isSite = name.contains(".")
        WebsiteAccessManager.demo = (directory, isSite ? OpenLimits(sites: [name: limit]) : OpenLimits(apps: [name: limit]))
        let timer = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard let front = NSWorkspace.shared.frontmostApplication, let app = front.localizedName else { return }
                if app == (isSite ? "Safari" : name) {
                    WebsiteAccessManager.shared.tick(app: app, bundleID: front.bundleIdentifier ?? "")
                } else {
                    FloatingHUDController.shared.hide()
                }
                print("\(app) | \(WebsiteAccessManager.shared.opensSummary.joined()) | blocked=\(DaytimeArbitrationModal.shared.isShowing(name))")
                fflush(stdout)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        FileHandle.standardInput.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let task = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor in DaytimeArbitrationModal.shared.submitForDemo(task) }
        }
    }

    /// Reviews requests from an iPhone or Simulator with the real model, using its own pairing secret.
    private static func servePhone(directory: URL) {
        let server = PhoneRequestServer(secretURL: directory.appendingPathComponent("phone-pairing")) { request in
            let verdict = await IntentArbitrator.shared.evaluateExtraOpen(request: request)
            print("\(request) -> \(verdict.map { "\($0)" } ?? "no answer")")
            fflush(stdout)
            return verdict
        }
        print(server.pair() ?? "Could not create the pairing secret")
        fflush(stdout)
        demoServer = server
    }
    private static var demoServer: PhoneRequestServer?
}
