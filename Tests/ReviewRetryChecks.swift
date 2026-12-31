import Foundation

/// Stands in for the network, so no request leaves this process.
final class FakeModel: URLProtocol {
    nonisolated(unsafe) static var reply: String?
    nonisolated(unsafe) static var sent: [[String]] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body.append(contentsOf: buffer[..<count]) }
        }
        let messages = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["messages"] as? [[String: String]] ?? []
        Self.sent.append(messages.filter { $0["role"] == "user" }.compactMap { $0["content"] })
        guard let reply = Self.reply else { client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: ["message": ["content": reply]]))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Checks that a review the model never answered leaves nothing in tonight's ledger. Needs a throwaway home folder.
@main
struct ReviewRetryChecks {
    static func check(_ ok: Bool, _ name: String) {
        guard ok else { print("FAIL: \(name)"); exit(1) }
    }

    static func review(round: Int = 1, answer: String? = nil) async -> ArbitrationResult {
        await IntentArbitrator.shared.evaluateWithAI(task: "Pay bill", consequence: "Late fee", requestedMinutes: 20, appealReason: answer, round: round, activeAppName: "Test")
    }

    static func main() async {
        guard ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil else { print("Set CFFIXED_USER_HOME to a throwaway folder."); exit(1) }
        try? FileManager.default.removeItem(at: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/curfew/session_ledger.json"))
        URLProtocol.registerClass(FakeModel.self)
        let ledger = SessionLedgerManager.shared
        let offer = #"{"decision":"counter_offer","granted_minutes":5,"suggested_scope":"Pay it","reasoning":"Enough.","task_title":"Pay bill"}"#

        for broken in [nil, "not JSON"] {
            FakeModel.reply = broken
            let result = await review()
            check(result.isUnavailable, "A failed review decides nothing")
            check(ledger.getMessagesForOllama().isEmpty && ledger.summaryForTonight().requests == 0, "A failed request isn't in the ledger")
        }

        FakeModel.reply = offer
        let offered = await review()
        check(offered.grantedMinutes == 5 && FakeModel.sent.last?.count == 1, "The model sees a retried request once")
        check(ledger.getMessagesForOllama().map { $0["role"] } == ["user", "assistant"], "The answered request is saved")
        check(ledger.summaryForTonight().requests == 1, "It counts as one request")

        FakeModel.reply = nil
        let failed = await review(round: 2, answer: "Two forms")
        check(failed.isUnavailable && ledger.getMessagesForOllama().count == 2, "A failed answer isn't in the ledger")
        FakeModel.reply = offer
        _ = await review(round: 2, answer: "Two forms")
        check(FakeModel.sent.last?.filter { $0.contains("Two forms") }.count == 1, "The model sees a retried answer once")
        check(ledger.getMessagesForOllama().count == 4 && ledger.summaryForTonight().requests == 1, "The answer joins the same request")
        print("PASS: review retry checks")
    }
}
