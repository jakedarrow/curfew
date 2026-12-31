import Foundation

/// What Jake told Curfew on the lock screen before hitting the override.
public struct CurfewConversation: Sendable {
    public enum Decision: Sendable {
        case approved(minutes: Int)
        case offered(minutes: Int)
        case declined
    }

    public let task: String
    public let consequence: String
    public let requestedMinutes: Int
    public var appeal: String?
    public var decision: Decision?

    public init(task: String, consequence: String, requestedMinutes: Int) {
        self.task = task
        self.consequence = consequence
        self.requestedMinutes = requestedMinutes
    }

    /// What he asked for and how the limiter answered, as one sentence.
    public var request: String {
        let ask = "He wanted \(requestedMinutes) more minutes for \"\(Self.clean(task))\""
        switch decision {
        case .approved(let minutes): return "\(ask) and I gave him \(minutes)."
        case .offered(let minutes): return "\(ask) and I offered \(minutes)."
        case .declined: return "\(ask) and I said no."
        case nil: return "\(ask)."
        }
    }

    /// Joins his answers into one quote, skipping blanks. Returns nil if he gave none.
    static func quote(_ answers: [String?]) -> String? {
        let sentences = answers.compactMap { $0 }.map(clean).filter { !$0.isEmpty }.map { text in
            let sentence = text.prefix(1).uppercased() + text.dropFirst()
            return ".!?".contains(sentence.last!) ? sentence : sentence + "."
        }
        return sentences.isEmpty ? nil : "He told me: \"\(sentences.joined(separator: " "))\""
    }

    /// The part of the text that comes from the conversation; `typed` is anything added on the emergency screen.
    public static func summary(of conversation: CurfewConversation?, typed: String = "") -> String {
        [
            conversation?.request,
            quote([typed, conversation?.consequence, conversation?.appeal]),
        ].compactMap { $0 }.joined(separator: " ")
    }

    static func clean(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }
}

public final class EmergencySMSBridge: @unchecked Sendable {
    public static let shared = EmergencySMSBridge()
    
    private init() {}
    
    /// Builds the text for the contact. The curfew conversation supplies the reason, plus anything typed on the emergency screen.
    /// It never says whether this is a real emergency, because the app can't know.
    public static func buildMessage(reason: String, conversation: CurfewConversation?, timeStr: String) -> String {
        let details = CurfewConversation.summary(of: conversation, typed: reason)
        return "Hi, this is Jake's screen time limiter. He asked me to text you whenever he overrides his Mac's curfew. He just did, at \(timeStr). "
            + (details.isEmpty ? "He didn't say why." : details)
    }

    /// The message as it would be sent at `date`.
    public static func currentMessage(reason: String, conversation: CurfewConversation?, at date: Date = Date()) -> String {
        let timeStr = DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short)
        return buildMessage(reason: reason, conversation: conversation, timeStr: timeStr)
    }

    /// Selects who receives an override text. In test or preview mode, only `testContact` is allowed,
    /// and only when it differs from `girlfriendContact`; otherwise returns nil so nothing is sent.
    public static func recipient(isTest: Bool, girlfriendContact: String = Config.girlfriendContact, testContact: String? = Config.testContact) -> String? {
        if isTest {
            guard let test = testContact, !test.isEmpty, test != girlfriendContact else { return nil }
            return test
        }
        return girlfriendContact
    }

    public static func escapeForAppleScript(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Triggers an accountability iMessage / SMS to the configured emergency contact via Messages.app.
    public func sendEmergencyAlert(reason: String, conversation: CurfewConversation?, to recipient: String = Config.girlfriendContact, completion: (@Sendable (Bool) -> Void)? = nil) {
        let messageText = Self.currentMessage(reason: reason, conversation: conversation)
        let escapedMessage = Self.escapeForAppleScript(messageText)
        let escapedRecipient = Self.escapeForAppleScript(recipient)
        
        let scriptSource = """
        tell application "Messages"
            set sentSuccessfully to false
            try
                set targetChat to (first chat whose id contains "\(escapedRecipient)")
                send "\(escapedMessage)" to targetChat
                set sentSuccessfully to true
            end try
            
            if not sentSuccessfully then
                try
                    set targetBuddy to buddy "\(escapedRecipient)" of (1st service whose service type is iMessage)
                    send "\(escapedMessage)" to targetBuddy
                    set sentSuccessfully to true
                end try
            end if
            
            if not sentSuccessfully then
                try
                    send "\(escapedMessage)" to buddy "\(escapedRecipient)"
                    set sentSuccessfully to true
                end try
            end if
            
            return sentSuccessfully
        end tell
        """
        
        DispatchQueue.global(qos: .userInitiated).async {
            var error: NSDictionary?
            var accepted = false
            if let script = NSAppleScript(source: scriptSource) {
                let result = script.executeAndReturnError(&error)
                if let err = error {
                    print("[EmergencySMSBridge] Error sending SMS: \(err)")
                } else {
                    // The script swallows each failed attempt, so only its return value shows whether Messages took the text.
                    accepted = result.booleanValue
                    print("[EmergencySMSBridge] \(accepted ? "Messages accepted the text" : "Every send attempt failed")")
                }
            }
            completion?(accepted)
        }
    }
}
