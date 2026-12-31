import Cocoa

// Private WindowServer calls, used only here to put the clock in the broken state seen on 2026-12-31.
@_silgen_name("CGSMainConnectionID") private func CGSMainConnectionID() -> Int32
@_silgen_name("CGSCopySpacesForWindows") private func CGSCopySpacesForWindows(_ c: Int32, _ mask: Int32, _ windows: CFArray) -> CFArray?
@_silgen_name("CGSCopyManagedDisplaySpaces") private func CGSCopyManagedDisplaySpaces(_ c: Int32) -> CFArray?
@_silgen_name("CGSRemoveWindowsFromSpaces") private func CGSRemoveWindowsFromSpaces(_ c: Int32, _ windows: CFArray, _ spaces: CFArray)

/// Shows the real clock for a few seconds. Run it from a full-screen app, with at least one other desktop.
@main @MainActor
struct ClockSpaceChecks {
    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let c = CGSMainConnectionID()
        let display = (CGSCopyManagedDisplaySpaces(c) as! [[String: Any]])[0]
        let current = (display["Current Space"] as! [String: Any])["id64"] as! Int
        func spaces() -> [Int] {
            CGSCopySpacesForWindows(c, 7, [FloatingHUDController.shared.windowNumber!] as CFArray) as? [Int] ?? []
        }
        func show() {
            FloatingHUDController.shared.showWebsiteQuota(domain: "youtube.com", secondsRemaining: 200, isException: false)
            RunLoop.main.run(until: Date() + 0.7)
        }
        func check(_ ok: Bool, _ name: String) {
            print(ok ? "PASS" : "FAIL", name, spaces())
            if !ok { exit(1) }
        }
        func breakIt() {
            CGSRemoveWindowsFromSpaces(c, [FloatingHUDController.shared.windowNumber!] as CFArray, [current] as CFArray)
            RunLoop.main.run(until: Date() + 0.5)
        }
        show()
        check(spaces().contains(current), "Clock shows on the current Space")
        let first = FloatingHUDController.shared.windowNumber
        show()
        check(FloatingHUDController.shared.windowNumber == first, "A visible clock is not rebuilt every second")
        breakIt()
        check(!spaces().contains(current), "Setup: clock removed from the current Space")
        show()
        check(spaces().contains(current), "Recovers while showing")
        breakIt()
        FloatingHUDController.shared.hide()
        show()
        check(spaces().contains(current), "Recovers after being hidden")
        FloatingHUDController.shared.hide()
    }
}
