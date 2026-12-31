import AppKit
import ApplicationServices

struct Failure: Error, CustomStringConvertible { let description: String }

/// Launches a separately identified copy of Curfew with an isolated temporary config and drives it
/// through macOS Accessibility and CGEvent, so real shortcuts, focus and clicks are exercised.
final class Driver {
    let dir: URL
    let app: NSRunningApplication
    private let root: AXUIElement
    private static let keys: [String: CGKeyCode] = [
        "a": 0, "1": 18, "2": 19, "3": 20, "4": 21, "return": 36, "tab": 48, "escape": 53,
    ]

    init(_ bundle: URL, arguments: [String], configJSON: String) throws {
        guard AXIsProcessTrusted() else {
            throw Failure(description: "Accessibility access is required in System Settings -> Privacy & Security.")
        }
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("curfew-uitest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let configURL = dir.appendingPathComponent("config.json")
        try configJSON.write(to: configURL, atomically: true, encoding: .utf8)

        let dirPath = dir.path
        let resolvedArgs = arguments.map { $0 == "$DIR" ? dirPath : $0 }
        let how = NSWorkspace.OpenConfiguration()
        how.createsNewApplicationInstance = true
        how.addsToRecentItems = false
        how.arguments = resolvedArgs
        how.environment = ["CURFEW_CONFIG": configURL.path]

        var opened: NSRunningApplication?, problem: Error?, done = false
        NSWorkspace.shared.openApplication(at: bundle, configuration: how) { running, error in
            DispatchQueue.main.async { (opened, problem, done) = (running, error, true) }
        }
        while !done { Self.pause(0.05) }
        guard let opened else { throw problem ?? Failure(description: "Curfew test app did not open.") }
        app = opened
        root = AXUIElementCreateApplication(app.processIdentifier)

        // Confirm the isolated config env var is attached before touching anything.
        let ps = try Self.output("/bin/ps", ["eww", "-o", "command=", "-p", "\(app.processIdentifier)"])
        guard ps.contains("CURFEW_CONFIG=\(configURL.path)") else {
            quit()
            throw Failure(description: "CURFEW_CONFIG was not passed to the test app; aborted.")
        }
    }

    /// Waits briefly for real user input to pause before bringing the test window to the front.
    func start(expecting text: String) throws {
        let end = Date.now.addingTimeInterval(60)
        while Date.now < end, [CGEventType.keyDown, .mouseMoved, .leftMouseDown, .scrollWheel]
            .contains(where: { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) < 3 }) {
            Self.pause(0.5)
        }
        try front()
        try see(text)
    }

    func quit() {
        if !app.isTerminated {
            app.forceTerminate()
            let end = Date.now.addingTimeInterval(3)
            while !app.isTerminated && Date.now < end { Self.pause(0.05) }
        }
        try? FileManager.default.removeItem(at: dir)
        UserDefaults.standard.removePersistentDomain(forName: "com.jakedarrow.Curfew.uitest")
    }

    // MARK: Reading

    struct Element {
        let ref: AXUIElement
        func value(_ name: String) -> AnyObject? {
            var v: AnyObject?
            return AXUIElementCopyAttributeValue(ref, name as CFString, &v) == .success ? v : nil
        }
        var role: String { value(kAXRoleAttribute) as? String ?? "" }
        var children: [Element] { (value(kAXChildrenAttribute) as? [AXUIElement] ?? []).map(Element.init) }
        var text: String {
            [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute]
                .compactMap { value($0) as? String }
                .filter { !$0.isEmpty }
                .joined(separator: " | ")
        }
        var intValue: Int? { (value(kAXValueAttribute) as? NSNumber)?.intValue }
        var frame: CGRect {
            var r = CGRect.zero
            if let v = value("AXFrame"), CFGetTypeID(v) == AXValueGetTypeID() {
                AXValueGetValue(v as! AXValue, .cgRect, &r)
            }
            return r
        }
        var all: [Element] { [self] + children.flatMap(\.all) }
    }

    var window: Element? {
        (Element(ref: root).value(kAXWindowsAttribute) as? [AXUIElement])?.first.map(Element.init)
    }

    func find(_ text: String, role: String? = nil) -> Element? {
        window?.all.first { (role == nil || $0.role == role) && $0.text.contains(text) }
    }

    func dump() -> String {
        func lines(_ e: Element, _ depth: Int) -> [String] {
            let val = e.intValue.map { " [val=\($0)]" } ?? ""
            return [String(repeating: "  ", count: depth) + "\(e.role) \(e.text)\(val)"]
                + e.children.flatMap { lines($0, depth + 1) }
        }
        return window.map { lines($0, 0).joined(separator: "\n") } ?? "no window"
    }

    func record(_ name: String) -> String {
        let path = CommandLine.arguments[0] + "-" + name.replacingOccurrences(of: " ", with: "-")
        try? dump().write(toFile: path + ".txt", atomically: true, encoding: .utf8)
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[CFString: Any]] ?? []
        if let w = windows.first(where: { $0[kCGWindowOwnerPID] as? pid_t == app.processIdentifier }),
           let id = w[kCGWindowNumber] as? Int {
            _ = try? Self.output("/usr/sbin/screencapture", ["-x", "-l\(id)", path + ".png"])
        }
        return path
    }

    @discardableResult
    func wait<T>(_ what: String, _ seconds: Double = 8, for check: () throws -> T?) throws -> T {
        let end = Date.now.addingTimeInterval(seconds)
        repeat {
            if let found = try check() { return found }
            Self.pause(0.1)
        } while Date.now < end
        throw Failure(description: "expected \(what)")
    }

    func see(_ text: String, role: String? = nil) throws {
        try wait("to see “\(text)”") { find(text, role: role) }
    }

    func waitTerminated() throws {
        try wait("test app to close") { app.isTerminated ? true : nil }
    }

    // MARK: Pressing and clicking

    func front() throws {
        try wait("the test app to stay in front", 5) {
            if Element(ref: root).value(kAXFrontmostAttribute) as? Bool == true { return true }
            app.activate(options: .activateAllWindows)
            AXUIElementSetAttributeValue(root, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            Self.pause(0.25)
            return nil
        }
    }

    func press(_ key: String, _ flags: CGEventFlags = []) throws {
        try front()
        guard let code = Self.keys[key] else { throw Failure(description: "unknown key \(key)") }
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
            e.flags = flags
            e.post(tap: .cghidEventTap)
            Self.pause(0.05)
        }
    }

    func type(_ text: String) throws {
        for c in text {
            try front()
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)!
                e.flags = []
                e.keyboardSetUnicodeString(stringLength: c.utf16.count, unicodeString: Array(c.utf16))
                e.post(tap: .cghidEventTap)
            }
            Self.pause(0.025)
        }
    }

    func click(_ text: String, role: String = kAXButtonRole) throws {
        let target = try wait("to find \(role) “\(text)”") { find(text, role: role) }
        try front()
        Self.pause(0.2)
        let f = target.frame
        let at = CGPoint(x: f.midX, y: f.midY)
        var hit: AXUIElement?, owner: pid_t = 0
        AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(at.x), Float(at.y), &hit)
        if let hit { AXUIElementGetPid(hit, &owner) }
        guard owner == app.processIdentifier else {
            throw Failure(description: "“\(text)” is off screen or covered, so it wasn't clicked")
        }
        let before = CGEvent(source: nil)?.location
        for kind in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: at, mouseButton: .left)!.post(tap: .cghidEventTap)
            Self.pause(0.05)
        }
        if let before { CGWarpMouseCursorPosition(before) }
    }

    // MARK: Helpers

    static func pause(_ seconds: Double) { RunLoop.main.run(until: .now.addingTimeInterval(seconds)) }

    @discardableResult
    static func output(_ program: String, _ arguments: [String]) throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: program)
        p.arguments = arguments
        p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw Failure(description: "\(program) \(arguments.joined(separator: " ")) failed")
        }
        return String(decoding: data, as: UTF8.self)
    }
}
