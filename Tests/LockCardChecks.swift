import Cocoa

/// Drives the lock screen with real key presses in an offscreen window. Nothing is locked, sent or saved.
@main @MainActor
struct LockCardChecks {
    static let window = KeyableLockWindow(contentRect: NSRect(x: -5000, y: -5000, width: 1000, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
    static let card = LockCard(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
    static var log: [String] = []
    static var passed = 0

    static func check(_ ok: Bool, _ name: String) {
        guard ok else { print("FAIL: \(name). Log: \(log)"); exit(1) }
        passed += 1
    }

    static func settle() { RunLoop.main.run(until: Date() + 0.05) }

    static func press(_ characters: String, code: UInt16 = 0, shift: Bool = false) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [], timestamp: 0, windowNumber: window.windowNumber,
                                     context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        window.firstResponder?.keyDown(with: event)
        settle()
    }
    static func tab(back: Bool = false) { press(back ? "\u{19}" : "\t", code: 48, shift: back) }
    static func enter() { press("\r", code: 36) }
    static func type(_ text: String) { text.forEach { press(String($0)) } }
    static func show(_ screen: LockCard.Screen) { log = []; card.show(screen); settle(); settle() }
    static var focus: String { (window.firstResponder as? NSButton)?.title ?? (window.firstResponder is NSTextView ? "field" : "\(Swift.type(of: window.firstResponder!))") }
    static func labels(in view: NSView = card) -> [String] {
        ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap { labels(in: $0) }
    }

    static func main() {
        guard ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil else { print("Set CFFIXED_USER_HOME to a throwaway folder."); exit(1) }
        NSApplication.shared.setActivationPolicy(.prohibited)
        window.contentView!.addSubview(card)
        card.actions = LockCard.Actions(
            sleep: { log.append("sleep") }, show: { log.append("show \($0)") }, ask: { log.append("ask \($0)|\($1)|\($2)") },
            reply: { log.append("reply \($0)") }, accept: { log.append("accept \($0.grantedMinutes)") },
            remind: { log.append("remind") }, emergency: { log.append("emergency \($0)") })

        show(.home)
        check(focus == "Sleep", "Sleep has focus on the lock screen")
        enter(); check(log == ["sleep"], "Return sleeps")
        tab(); check(focus == "Ask for more time", "Tab moves to asking")
        tab(); tab(); check(focus == "Sleep", "Tab wraps around")

        show(.ask)
        enter(); check(log.isEmpty, "An empty request isn't sent")
        type("Pay bill"); enter(); check(log.isEmpty && focus == "field", "Return moves on to the missing answer")
        type("Late fee"); tab(); check(focus.contains("Segmented"), "Tab reaches the minutes")
        press("3"); enter(); check(log == ["ask Pay bill|Late fee|15"], "Number keys pick minutes and Return asks")
        tab(back: true); check(focus == "field", "Shift-Tab goes back")

        let offer = ArbitrationResult(isApproved: true, grantedMinutes: 10, grantedSeconds: 600, decisionSummary: "You can have 10 minutes", reasoning: "Because.", taskTitle: "Pay bill", isDivertedToReminders: false, isCounterOffer: true)
        let no = ArbitrationResult(isApproved: false, grantedMinutes: 0, grantedSeconds: 0, decisionSummary: "Not tonight", reasoning: "Because.", taskTitle: "Pay bill", isDivertedToReminders: false, round: 2)
        show(.answer(offer)); enter(); check(log == ["accept 10"], "Return takes the offer")
        tab(); check(focus == "Ask again", "An offer can be answered")
        tab(); enter(); check(log.last == "remind", "The reminder button works")
        show(.answer(no)); check(focus == "Sleep", "A no leads with Sleep")
        tab(); check(focus == "Remind me tomorrow", "Only one answer back is allowed")

        show(.reply(offer)); enter(); check(log.isEmpty, "An empty answer isn't sent")
        type("Two forms"); enter(); check(log == ["reply Two forms"], "Return sends the answer")

        let down = ArbitrationResult(isApproved: false, grantedMinutes: 0, grantedSeconds: 0, decisionSummary: "Couldn't check your request", reasoning: "No answer.", taskTitle: "Pay bill", isDivertedToReminders: false, round: 2, isUnavailable: true)
        var shown: LockCard.Screen?
        card.actions.show = { shown = $0 }
        show(.answer(down)); tab(); enter()
        if case .ask = shown {} else { check(false, "Trying a request again goes back to the request") }
        show(.answer(down, retrying: offer)); tab(); enter()
        if case .reply(let earlier) = shown { check(earlier.grantedMinutes == 10, "Trying an answer again keeps the offer") } else { check(false, "Trying an answer again goes back to the answer") }
        card.request = CurfewConversation(task: "Pay bill", consequence: "Late fee", requestedMinutes: 20)
        card.request?.appeal = "Two forms"
        show(.reply(offer)); enter(); check(log == ["reply Two forms"], "The typed answer is still there")
        card.request = nil

        card.emergencyMode = .testOnly
        card.now = { Calendar.current.date(bySettingHour: 22, minute: 42, second: 0, of: Date())! }
        show(.emergency); type("Flood")
        card.now = { Calendar.current.date(bySettingHour: 22, minute: 44, second: 0, of: Date())! }
        RunLoop.main.run(until: Date() + 1.2)
        check(labels().contains(EmergencySMSBridge.currentMessage(reason: "Flood", conversation: nil, at: card.now())), "The text's time stays current")
        card.now = { Date() }
        show(.emergency); type("Flood"); enter()
        check(log.isEmpty, "A test with no test number sends nothing")
        check(labels().contains { $0.contains("Flood") && $0.hasPrefix("Hi") }, "The text shows the reason as it's typed")
        card.emergencyMode = .real(contact: "(555) 010-0123")
        show(.emergency); check(log.isEmpty && focus == "field", "Opening the emergency screen sends nothing")
        type("Flood"); tab(); check(focus == "Send and unlock", "Tab reaches the send button")
        enter(); check(log == ["emergency Flood"], "The reason is passed on")

        let website = DaytimeArbitrationModal.shared
        website.present(for: "youtube.com", reason: nil, readError: "Can't read Safari.")
        var words = labels(in: website.contentView!)
        check(words.contains("More time on youtube.com") && words.contains("Can't read Safari."), "A browser problem isn't called a pause")
        website.present(for: "youtube.com", reason: "Back in 3 minutes.", readError: "Can't read Safari.")
        words = labels(in: website.contentView!)
        check(words.contains("youtube.com is paused") && words.contains("Back in 3 minutes."), "A browser problem doesn't hide why a site is paused")
        website.close()
        print("PASS: \(passed) lock screen checks")
    }
}
