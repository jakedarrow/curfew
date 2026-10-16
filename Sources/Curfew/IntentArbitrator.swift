import Foundation

public struct ArbitrationResult: Sendable {
    public let isApproved: Bool
    public let grantedMinutes: Int
    public let grantedSeconds: Int
    public let decisionSummary: String
    public let reasoning: String
    public let taskTitle: String
    public let isDivertedToReminders: Bool
    public let isCounterOffer: Bool
    public let suggestedScope: String
    public let round: Int
    
    public init(
        isApproved: Bool,
        grantedMinutes: Int,
        grantedSeconds: Int,
        decisionSummary: String,
        reasoning: String,
        taskTitle: String,
        isDivertedToReminders: Bool,
        isCounterOffer: Bool = false,
        suggestedScope: String = "",
        round: Int = 1
    ) {
        self.isApproved = isApproved
        self.grantedMinutes = grantedMinutes
        self.grantedSeconds = grantedSeconds
        self.decisionSummary = decisionSummary
        self.reasoning = reasoning
        self.taskTitle = taskTitle
        self.isDivertedToReminders = isDivertedToReminders
        self.isCounterOffer = isCounterOffer
        self.suggestedScope = suggestedScope
        self.round = round
    }
}

public final class IntentArbitrator: @unchecked Sendable {
    public static let shared = IntentArbitrator()
    
    private init() {}
    
    /// Evaluates spoken or typed intent based on the Agency Template (Offline Heuristic Fallback):
    /// "I am going to go to bed [X] minutes past my bedtime so that I can [Action]. If I don't do this now, [Impact], and doing it now will [Value]."
    public func evaluate(spokenText: String, followUpHour: Int = 18, followUpMinute: Int = 0) -> ArbitrationResult {
        let sleepMetrics = HealthContextBridge.shared.fetchSleepMetrics()
        let now = Date()
        let calendar = Calendar.current
        let hour = calendar.component(.hour, from: now)
        let minute = calendar.component(.minute, from: now)
        
        var minutesPastCurfew = 0
        if hour >= Config.weeknightBedtimeStartHour {
            minutesPastCurfew = (hour - Config.weeknightBedtimeStartHour) * 60 + minute
        } else if hour < Config.weeknightBedtimeEndHour {
            minutesPastCurfew = (hour + (24 - Config.weeknightBedtimeStartHour)) * 60 + minute
        }
        
        let textLower = spokenText.lowercased()
        
        // 1. Extract requested duration (support seconds for rapid testing)
        var requestedSeconds = 10 * 60
        var isSecondsTest = false
        
        let secRegex = try? NSRegularExpression(pattern: #"(\d+)\s*(?:seconds|second|secs|sec|s)\b"#, options: .caseInsensitive)
        let minRegex = try? NSRegularExpression(pattern: #"(\d+)\s*(?:minutes|mins|min|m)\b"#, options: .caseInsensitive)
        
        if let match = secRegex?.firstMatch(in: spokenText, range: NSRange(spokenText.startIndex..., in: spokenText)),
           let range = Range(match.range(at: 1), in: spokenText), let val = Int(spokenText[range]) {
            requestedSeconds = min(val, 300)
            isSecondsTest = true
        } else if let match = minRegex?.firstMatch(in: spokenText, range: NSRange(spokenText.startIndex..., in: spokenText)),
                  let range = Range(match.range(at: 1), in: spokenText), let val = Int(spokenText[range]) {
            requestedSeconds = min(val, 30) * 60
        }
        
        // 2. Extract Action / Task Title
        var extractedAction = "Late Night Task"
        let markers = ["so that i can", "so that I can", "so i can", "so I can", "in order to", "need to", "want to"]
        for marker in markers {
            if let range = spokenText.range(of: marker, options: .caseInsensitive) {
                let after = spokenText[range.upperBound...]
                let firstSentence = after.components(separatedBy: CharacterSet(charactersIn: ".!\n"))[0]
                let clean = firstSentence.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty && clean.count > 3 {
                    extractedAction = clean
                    break
                }
            }
        }
        
        // 3. Classify Urgency & Consequence
        let highUrgencyKeywords = [
            "deadline", "client", "emergency", "release", "mix", "send", "joe",
            "handoff", "upload", "broken", "fix", "deploy", "server", "bounce", "master", "deliver", "test"
        ]
        let lowUrgencyKeywords = [
            "look at", "explore", "learn", "browse", "tweak", "scroll", "watch",
            "read", "organize", "research", "youtube", "check"
        ]
        
        var urgencyScore = 3.0 // baseline (1-5)
        for kw in highUrgencyKeywords {
            if textLower.contains(kw) {
                urgencyScore += 1.0
            }
        }
        for kw in lowUrgencyKeywords {
            if textLower.contains(kw) {
                urgencyScore -= 1.0
            }
        }
        urgencyScore = max(1.0, min(5.0, urgencyScore))
        
        // 4. Multi-Factor Scoring Math
        var netScore = urgencyScore * 20.0
        
        // Factor in tonight's existing extensions
        let summaryTonight = SessionLedgerManager.shared.summaryForTonight()
        if summaryTonight.totalMinutes > 0 {
            netScore -= Double(summaryTonight.totalMinutes) * 1.5
        }
        if summaryTonight.requests > 1 {
            netScore -= Double(summaryTonight.requests) * 8.0
        }
        
        // Penalty for minutes past curfew
        netScore -= Double(minutesPastCurfew) * 0.4
        
        // Only penalize sleep debt if sleep metrics are fresh
        if !sleepMetrics.isStale {
            netScore -= sleepMetrics.cumulativeSleepDebtHours * 4.0
            if sleepMetrics.lastNightHours < Config.minimumAcceptableSleepHours {
                let deficit = Config.minimumAcceptableSleepHours - sleepMetrics.lastNightHours
                netScore -= (deficit * 18.0)
            }
        }
        
        // 5. Decision Threshold (Passing score: 45.0)
        let isApproved = netScore >= 45.0
        
        if isApproved {
            let grantedSecs = min(requestedSeconds, 15 * 60)
            let grantedMins = max(1, grantedSecs / 60)
            let endObj = calendar.date(byAdding: .second, value: grantedSecs, to: now) ?? now
            let endTimeStr = DateFormatter.localizedString(from: endObj, dateStyle: .none, timeStyle: .short)
            
            let summary = isSecondsTest ? "Approved: \(grantedSecs)s window" : "Approved: \(grantedMins)m window"
            let reasoning = "Granted until \(endTimeStr)."
            
            return ArbitrationResult(
                isApproved: true,
                grantedMinutes: grantedMins,
                grantedSeconds: grantedSecs,
                decisionSummary: summary,
                reasoning: reasoning,
                taskTitle: extractedAction,
                isDivertedToReminders: false
            )
        } else {
            let summary = "Request Denied"
            let reasoning = "Curfew past cutoff. Protect your sleep and tackle this tomorrow when well-rested."
            
            return ArbitrationResult(
                isApproved: false,
                grantedMinutes: 0,
                grantedSeconds: 0,
                decisionSummary: summary,
                reasoning: reasoning,
                taskTitle: extractedAction,
                isDivertedToReminders: false
            )
        }
    }
    
    /// Lightweight heuristic pre-screen for obviously absurd, satirical, or physical/fictional warfare claims
    public func isClearlyAbsurdOrFictional(task: String, consequence: String) -> Bool {
        let combined = "\(task) \(consequence)".lowercased()
        let absurdPatterns = [
            "nuke", "nuking", "nuclear strike", "apocalypse", "alien invasion",
            "take over seattle", "breach the cascades", "military invasion",
            "zombie", "world war", "fight off", "assassinate", "conquer the world"
        ]
        return absurdPatterns.contains { combined.contains($0) }
    }
    
    /// Evaluates late-night intent using local Ollama model (llama3.1:8b) with continuous multi-turn memory
    public func evaluateWithAI(
        task: String,
        consequence: String,
        requestedMinutes: Int,
        concession: String? = nil,
        appealReason: String? = nil,
        round: Int = 1,
        activeAppName: String? = nil,
        followUpHour: Int = 18,
        followUpMinute: Int = 0
    ) async -> ArbitrationResult {
        // Fast-path deterministic denial for absurd/fictional claims
        if isClearlyAbsurdOrFictional(task: task, consequence: consequence) {
            return ArbitrationResult(
                isApproved: false,
                grantedMinutes: 0,
                grantedSeconds: 0,
                decisionSummary: "Request Denied",
                reasoning: "Curfew is a recovery guardian, not a crisis center. This request does not appear to be an authentic, verifiable real-world life or work deliverable. Time to get some sleep.",
                taskTitle: task,
                isDivertedToReminders: false,
                isCounterOffer: false,
                suggestedScope: "",
                round: round
            )
        }
        
        do {
            let aiResponse = try await OllamaBridge.shared.evaluateIntent(
                task: task,
                consequence: consequence,
                requestedMinutes: requestedMinutes,
                concession: concession,
                appealReason: appealReason,
                round: round,
                activeAppName: activeAppName
            )
            
            let rawGranted = aiResponse.granted_minutes
            let isCounterFromModel = aiResponse.decision.lowercased() == "counter_offer"
            let isApprovedFromModel = aiResponse.decision.lowercased() == "approved"
            
            // Any positive grant of fewer minutes than requested is logically a counter-offer
            let isCounter = isCounterFromModel || (rawGranted > 0 && rawGranted < requestedMinutes)
            let isApproved = (isApprovedFromModel || isCounter) && rawGranted > 0
            
            let title = aiResponse.task_title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? aiResponse.task_title! : task
            let scope = aiResponse.suggested_scope?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? aiResponse.suggested_scope! : task
            
            if isApproved {
                let grantedMins = max(1, min(30, rawGranted))
                let summary = isCounter ? "AI Counter-Offer: \(grantedMins)m" : "Approved: \(grantedMins)m window"
                
                return ArbitrationResult(
                    isApproved: true,
                    grantedMinutes: grantedMins,
                    grantedSeconds: grantedMins * 60,
                    decisionSummary: summary,
                    reasoning: aiResponse.reasoning,
                    taskTitle: title,
                    isDivertedToReminders: false,
                    isCounterOffer: isCounter,
                    suggestedScope: scope,
                    round: round
                )
            } else {
                let summary = "Request Denied"
                
                return ArbitrationResult(
                    isApproved: false,
                    grantedMinutes: 0,
                    grantedSeconds: 0,
                    decisionSummary: summary,
                    reasoning: aiResponse.reasoning,
                    taskTitle: title,
                    isDivertedToReminders: false,
                    isCounterOffer: false,
                    suggestedScope: "",
                    round: round
                )
            }
        } catch {
            print("[IntentArbitrator] Ollama evaluation unavailable (\(error.localizedDescription)). Falling back to heuristic reasoning.")
            let spoken = "I am going to go to bed \(requestedMinutes) minutes past my bedtime so that I can \(task). If I don't do this now, \(consequence)."
            let heuristic = evaluate(spokenText: spoken, followUpHour: followUpHour, followUpMinute: followUpMinute)
            return ArbitrationResult(
                isApproved: heuristic.isApproved,
                grantedMinutes: heuristic.grantedMinutes,
                grantedSeconds: heuristic.grantedSeconds,
                decisionSummary: heuristic.decisionSummary,
                reasoning: heuristic.reasoning,
                taskTitle: heuristic.taskTitle,
                isDivertedToReminders: heuristic.isDivertedToReminders,
                isCounterOffer: heuristic.isCounterOffer,
                suggestedScope: heuristic.suggestedScope,
                round: round
            )
        }
    }
    
    /// Evaluates daytime distraction intent requests via Ollama with heuristic fallback.
    public func evaluateDaytime(
        domain: String,
        task: String,
        requestedMinutes: Int,
        lastActiveApp: String
    ) async -> ArbitrationResult {
        do {
            let aiResponse = try await OllamaBridge.shared.evaluateDaytimeFocusIntent(
                domain: domain,
                task: task,
                requestedMinutes: requestedMinutes,
                lastActiveApp: lastActiveApp
            )
            
            let isApproved = aiResponse.decision.lowercased() == "approved"
            let isCounter = aiResponse.decision.lowercased() == "counter_offer"
            let granted = isApproved || isCounter ? max(5, min(15, aiResponse.granted_minutes)) : 0
            let scope = aiResponse.suggested_scope ?? task
            let title = aiResponse.task_title ?? "Focus Extension"
            
            return ArbitrationResult(
                isApproved: isApproved || isCounter,
                grantedMinutes: granted,
                grantedSeconds: granted * 60,
                decisionSummary: isApproved ? "Extension Approved (\(granted)m)" : (isCounter ? "Counter-Offer (\(granted)m)" : "Request Denied"),
                reasoning: aiResponse.reasoning,
                taskTitle: title,
                isDivertedToReminders: false,
                isCounterOffer: isCounter,
                suggestedScope: scope
            )
        } catch {
            print("[IntentArbitrator] Ollama daytime evaluation unavailable (\(error.localizedDescription)). Using heuristic fallback.")
            return evaluateDaytimeOffline(domain: domain, task: task, requestedMinutes: requestedMinutes, lastActiveApp: lastActiveApp)
        }
    }
    
    public func evaluateDaytimeOffline(
        domain: String,
        task: String,
        requestedMinutes: Int,
        lastActiveApp: String
    ) -> ArbitrationResult {
        let taskLower = task.lowercased()
        
        // High utility keywords (technical, educational, critical)
        let highUtility = [
            "tutorial", "swift", "xcode", "code", "programming", "bug", "error", "doc", "documentation",
            "how to", "api", "wwdc", "lecture", "guide", "issue", "crash", "fix", "learn", "pickup", "listing", "message"
        ]
        
        // Low utility keywords (passive entertainment, casual browsing)
        let lowUtility = [
            "browse", "scroll", "shorts", "reels", "funny", "meme", "vlog", "game", "deal", "guitar", "explore", "watch"
        ]
        
        var score = 0
        for kw in highUtility {
            if taskLower.contains(kw) { score += 2 }
        }
        for kw in lowUtility {
            if taskLower.contains(kw) { score -= 2 }
        }
        
        let isApproved = score > 0
        let grantedMins = isApproved ? min(10, max(5, requestedMinutes)) : 0
        
        if isApproved {
            return ArbitrationResult(
                isApproved: true,
                grantedMinutes: grantedMins,
                grantedSeconds: grantedMins * 60,
                decisionSummary: "Extension Approved (\(grantedMins)m)",
                reasoning: "Task aligns with technical learning or work deliverable.",
                taskTitle: task,
                isDivertedToReminders: false,
                isCounterOffer: false,
                suggestedScope: task
            )
        } else {
            return ArbitrationResult(
                isApproved: false,
                grantedMinutes: 0,
                grantedSeconds: 0,
                decisionSummary: "Request Denied",
                reasoning: "Passive entertainment and open-ended browsing are blocked during daytime focus hours.",
                taskTitle: task,
                isDivertedToReminders: false,
                isCounterOffer: false,
                suggestedScope: ""
            )
        }
    }
}
