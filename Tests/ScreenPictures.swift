import Cocoa

/// Saves a picture of every screen, using made-up data. Nothing is locked, sent, saved or asked of the AI model.
/// It needs a throwaway home folder, so it can't read or change real settings. See README.md.
@main @MainActor
struct ScreenPictures {
    static let folder = URL(fileURLWithPath: CommandLine.arguments[1])

    static func save(_ view: NSView, _ name: String) {
        RunLoop.main.run(until: Date() + 0.2)
        view.layoutSubtreeIfNeeded()
        let size = view.bounds.size
        let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        picture.size = size
        view.cacheDisplay(in: view.bounds, to: picture)
        try! picture.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name + ".png"))
    }

    static func main() {
        guard ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil, Config.girlfriendContact.contains("555") else {
            print("Set CFFIXED_USER_HOME to a throwaway folder whose config has a made-up contact.")
            exit(1)
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        lockScreen()
        floatingBar()
        websiteWindow()
    }

    static func lockScreen() {
        let window = KeyableLockWindow(contentRect: NSRect(x: -5000, y: -5000, width: 1000, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        let background = NSView(frame: window.contentView!.bounds)
        background.wantsLayer = true
        background.layer?.backgroundColor = Theme.background.cgColor
        window.contentView = background
        let card = LockCard(frame: background.bounds)
        card.now = { Calendar.current.date(bySettingHour: 22, minute: 42, second: 0, of: Date())! }
        background.addSubview(card)
        func shoot(_ screen: LockCard.Screen, _ name: String) { card.show(screen); save(background, name) }

        let offer = ArbitrationResult(isApproved: true, grantedMinutes: 10, grantedSeconds: 600, decisionSummary: "You can have 10 minutes",
                                      reasoning: "Ten minutes is enough for a short reply. Accept the offer and leave the details for tomorrow.",
                                      taskTitle: "Reply to landlord", isDivertedToReminders: false, isCounterOffer: true)
        let no = ArbitrationResult(isApproved: false, grantedMinutes: 0, grantedSeconds: 0, decisionSummary: "Not tonight",
                                   reasoning: "Nothing is lost if your photos wait. Sorting them will go faster in the morning.",
                                   taskTitle: "Sort photos", isDivertedToReminders: false)
        let down = ArbitrationResult(isApproved: false, grantedMinutes: 0, grantedSeconds: 0, decisionSummary: "Couldn't check your request",
                                     reasoning: "The AI model on this Mac didn't answer.", taskTitle: "", isDivertedToReminders: false, isUnavailable: true)
        shoot(.home, "1-lock")
        card.emergencyMode = .real(contact: Config.girlfriendContact)
        shoot(.emergency, "7b-emergency-no-request")
        card.request = CurfewConversation(task: "Reply to the landlord about the lease", consequence: "The renewal offer expires at 9 AM", requestedMinutes: 20)
        shoot(.ask, "2-ask")
        shoot(.checking, "3-checking")
        shoot(.answer(offer), "4-offer")
        shoot(.answer(no), "5-no")
        shoot(.answer(down), "5b-no-answer")
        shoot(.reply(offer), "6-reply")
        shoot(.reminder(saved: true), "6b-reminder")
        card.request?.decision = .offered(minutes: 10)
        shoot(.emergency, "7-emergency")
        card.emergencyMode = .testOnly
        shoot(.emergency, "7c-emergency-test")
    }

    static func floatingBar() {
        let bar = FloatingHUDController.shared
        func shoot(_ name: String) { save(bar.contentView!, name); bar.hide() }
        bar.show(taskName: "Reply to landlord", initialSeconds: 581); shoot("bar-1-task")
        bar.showPreLockWarning(minutesRemaining: 5); shoot("bar-2-warning")
        bar.showWebsiteQuota(domain: "youtube.com", secondsRemaining: 200); shoot("bar-3-website")
        bar.showWebsiteQuota(domain: "facebook.com/marketplace", secondsRemaining: 42, opens: "2 of 5 opens left"); shoot("bar-4-website-opens")
        bar.showOpens(name: "Discord", summary: "2 of 5 opens left"); shoot("bar-5-app")
        bar.showEmergency(); shoot("bar-6-emergency")
    }

    static func websiteWindow() {
        let window = DaytimeArbitrationModal.shared
        func shoot(_ name: String) {
            let view = window.contentView!
            view.wantsLayer = true
            view.layer?.backgroundColor = Theme.background.cgColor
            save(view, name)
            window.close()
        }
        window.present(for: "youtube.com", reason: "You can browse again in 3 minutes."); shoot("8-website")
        window.present(for: "Discord", reason: "You've used all 5 opens of Discord today. Opens reset at midnight.", openKey: "app:Discord"); shoot("8b-open")
        window.present(for: "youtube.com", reason: nil); shoot("8c-website-not-paused")
    }
}
