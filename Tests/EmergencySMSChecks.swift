import Foundation

@main
struct EmergencySMSChecks {
    static func main() {
        func message(_ reason: String, _ conversation: CurfewConversation?) -> String {
            EmergencySMSBridge.buildMessage(reason: reason, conversation: conversation, timeStr: "10:15 PM")
        }

        var talk = CurfewConversation(task: "Finishing a deploy\nfor work", consequence: "The site stays down", requestedMinutes: 20)
        talk.appeal = "The rollback takes 15 minutes"
        talk.decision = .offered(minutes: 5)

        let fromTalk = message("  \n ", talk)
        print(fromTalk, terminator: "\n\n")
        precondition(fromTalk.contains("Jake's screen time limiter"), "Identifies sender")
        precondition(fromTalk.contains("He asked me to text you"), "Explains why they were texted")
        precondition(fromTalk.contains("10:15 PM"), "Includes time")
        precondition(fromTalk.contains("20 more minutes for \"Finishing a deploy for work\" and I offered 5."), "Includes request and decision")
        precondition(fromTalk.hasSuffix("He told me: \"The site stays down. The rollback takes 15 minutes.\""), "Quotes his answers")
        precondition(!fromTalk.contains("not an actual emergency"), "Never claims it isn't an emergency")

        let both = message("production is down!", talk)
        print(both, terminator: "\n\n")
        precondition(both.contains("He told me: \"Production is down! The site stays down."), "Typed reason leads the quote")

        let minimal = message("", CurfewConversation(task: "Email", consequence: "", requestedMinutes: 5))
        precondition(minimal.hasSuffix("5 more minutes for \"Email\"."), "Blank answers are left out")

        let typedOnly = message("Family call", nil)
        print(typedOnly, terminator: "\n\n")
        precondition(typedOnly.hasSuffix("He told me: \"Family call.\""), "Typed reason works without a conversation")
        precondition(message(" \n", nil).hasSuffix("He didn't say why."), "Blank reason without a conversation")

        let escaped = EmergencySMSBridge.escapeForAppleScript(#"say "hi" \ now"#)
        precondition(escaped == #"say \"hi\" \\ now"#, "Escapes backslashes and quotes for AppleScript")

        // Compile and run only a string literal: the text must survive AppleScript. Nothing is sent.
        var error: NSDictionary?
        let result = NSAppleScript(source: "return \"\(EmergencySMSBridge.escapeForAppleScript(both))\"")?.executeAndReturnError(&error)
        precondition(error == nil && result?.stringValue == both, "Message survives AppleScript unchanged")

        // Test/preview mode must pick only a distinct testContact and never fall back to girlfriendContact.
        precondition(EmergencySMSBridge.recipient(isTest: true, girlfriendContact: "+14255550199", testContact: "+14255550100") == "+14255550100", "Test mode picks testContact")
        precondition(EmergencySMSBridge.recipient(isTest: true, girlfriendContact: "+14255550199", testContact: "+14255550199") == nil, "Test mode refuses when testContact matches girlfriendContact")
        precondition(EmergencySMSBridge.recipient(isTest: true, girlfriendContact: "+14255550199", testContact: nil) == nil, "Test mode refuses when testContact is nil")
        precondition(EmergencySMSBridge.recipient(isTest: true, girlfriendContact: "+14255550199", testContact: "") == nil, "Test mode refuses when testContact is empty")
        precondition(EmergencySMSBridge.recipient(isTest: false, girlfriendContact: "+14255550199", testContact: "+14255550100") == "+14255550199", "Production mode picks girlfriendContact")

        print("PASS: Emergency SMS checks")
    }
}
