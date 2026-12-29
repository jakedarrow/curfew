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
            let isCounter = isCounterFromModel || (isApprovedFromModel && rawGranted > 0 && rawGranted < requestedMinutes)
            let isApproved = (isApprovedFromModel || isCounter) && rawGranted > 0
            
            let title = aiResponse.task_title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? aiResponse.task_title! : task
            let scope = aiResponse.suggested_scope?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? aiResponse.suggested_scope! : task
            
            if isApproved {
                let grantedMins = max(1, min(30, requestedMinutes, rawGranted))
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
            return ArbitrationResult(
                isApproved: false, grantedMinutes: 0, grantedSeconds: 0,
                decisionSummary: "Curfew remains active",
                reasoning: "The local reviewer is unavailable. Your bedtime boundary stays in place. The existing emergency controls remain available if needed.",
                taskTitle: task, isDivertedToReminders: false, round: round
            )
        }
    }
    
    /// The model recommends; deterministic rules enforce duration, attempts and site scope.
    public func evaluateDaytime(domain: String, task: String, requestedMinutes: Int, lastActiveApp: String) async -> ArbitrationResult {
        do {
            let response = try await OllamaBridge.shared.evaluateDaytimeFocusIntent(domain: domain, task: task, requestedMinutes: min(5, max(1, requestedMinutes)), lastActiveApp: lastActiveApp)
            return Self.validatedDaytimeDecision(response, requestedMinutes: requestedMinutes, task: task)
        } catch {
            return ArbitrationResult(isApproved: false, grantedMinutes: 0, grantedSeconds: 0, decisionSummary: "Website paused", reasoning: "The local reviewer is unavailable. Your browsing limits stay in place; try again later or take an off-screen break.", taskTitle: task, isDivertedToReminders: false)
        }
    }

    /// Reviews one more open for this Mac or the paired iPhone. Returns nil, which grants nothing, if the model can't answer.
    public func evaluateExtraOpen(request: OpenRequest) async -> OpenVerdict? {
        try? await OllamaBridge.shared.evaluateExtraOpen(
            app: String(request.app.prefix(60)), task: String(request.task.prefix(1000)))
    }

    public static func validatedDaytimeDecision(_ response: OllamaDecisionResponse, requestedMinutes: Int, task: String) -> ArbitrationResult {
        let decision = response.decision.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let minutes = WebsitePolicy.validatedGrant(decision: decision, granted: response.granted_minutes, requested: requestedMinutes)
        let approved = minutes > 0
        let counter = approved && (decision == "counter_offer" || minutes < requestedMinutes)
        return ArbitrationResult(isApproved: approved, grantedMinutes: minutes, grantedSeconds: minutes * 60,
            decisionSummary: approved ? "Task access: \(minutes)m" : "Website paused",
            reasoning: String(response.reasoning.prefix(500)), taskTitle: String((response.task_title ?? task).prefix(100)),
            isDivertedToReminders: false, isCounterOffer: counter, suggestedScope: String((response.suggested_scope ?? task).prefix(200)))
    }
}
