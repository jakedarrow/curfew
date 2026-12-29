import Foundation
import Network

// Runs the real PhoneRequestServer on this Mac with a made-up reviewer, so it never calls the AI model.
// Compile it with PhoneRequestServer.swift only.

/// Stand-in for the app's own secret file code, which LocalBridgeSecurityChecks covers.
enum LocalBridgeServer {
    static func loadOrCreateToken(at url: URL) -> String? {
        if let saved = try? String(contentsOf: url, encoding: .utf8) { return saved }
        let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        return (try? token.write(to: url, atomically: true, encoding: .utf8)).map { token }
    }
}

final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var value: [String] = []
    var apps: [String] { lock.withLock { value } }
    func add(_ app: String) { lock.withLock { value.append(app) } }
}

@main
struct PhoneRequestServerChecks {
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let seen = Seen()
        let server = PhoneRequestServer(secretURL: directory.appendingPathComponent("phone-pairing")) { request in
            seen.add(request.app)
            if request.app == "Slow" { try? await Task.sleep(for: .seconds(2)) }
            return request.app == "Unavailable" ? nil : OpenVerdict(approved: request.app == "Maps", reasoning: "Because")
        }
        var passed = 0
        func check(_ condition: Bool, _ name: String) {
            guard condition else { print("FAIL: \(name)"); exit(1) }
            passed += 1
        }
        @Sendable func body(_ app: String) -> Data { try! JSONEncoder().encode(OpenRequest(app: app, task: "Task", used: 2, limit: 2)) }

        server.startIfPaired()
        check(!server.isPaired, "Off until paired")
        let link = server.pair()!
        let secret = String(link.dropFirst("curfew://pair?key=".count))
        check(secret.count == 64 && link.hasPrefix("curfew://pair?key="), "Pairing link")
        check(server.pair() == link, "Pairing again keeps the same link")
        check(!PhoneRequestServer.serviceName(secret: secret).contains(secret.prefix(12)), "The network name hides the secret")

        let approved = await ask(body("Maps"), secret: secret)
        check(approved == OpenVerdict(approved: true, reasoning: "Because"), "Approval arrives")
        let denied = await ask(body("Other"), secret: secret)
        check(denied?.approved == false, "Denial arrives")
        let none = await ask(body("Unavailable"), secret: secret)
        check(none == nil, "No model answer means no reply")

        let before = seen.apps.count
        async let wrongKey = ask(body("Maps"), secret: String(repeating: "0", count: 64), service: secret, wait: 4)
        async let junk = ask(Data("not json".utf8), secret: secret, wait: 4)
        async let big = ask(Data(repeating: 65, count: 5000), secret: secret, wait: 4)
        let refused = await [wrongKey, junk, big]
        check(refused.allSatisfy { $0 == nil }, "Wrong key, bad JSON and oversized requests get no reply")
        check(seen.apps.count == before, "None of them reach the reviewer")

        async let slow = ask(body("Slow"), secret: secret)
        try await Task.sleep(for: .seconds(1))
        let second = await ask(body("Maps"), secret: secret, wait: 4)
        let first = await slow
        check(second == nil && first != nil, "Only one review at a time")

        server.unpair()
        check(!server.isPaired, "Forgetting the iPhone deletes the secret")
        let afterwards = await ask(body("Maps"), secret: secret, wait: 4)
        check(afterwards == nil, "A forgotten iPhone can't connect")
        print("\(passed) iPhone request checks passed")
    }

    /// Finds the server over Bonjour and connects as the iPhone does.
    static func ask(_ body: Data, secret: String, service: String? = nil, wait: TimeInterval = 15) async -> OpenVerdict? {
        let name = PhoneRequestServer.serviceName(secret: service ?? secret)
        let connection = NWConnection(
            to: .service(name: name, type: PhoneRequestServer.serviceType, domain: "local.", interface: nil),
            using: PhoneRequestServer.parameters(secret: secret))
        let queue = DispatchQueue(label: "client")
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + wait) { connection.cancel() }
        defer { connection.cancel() }
        connection.send(content: withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) } + body, completion: .idempotent)
        guard let header = await receive(4, on: connection),
              let reply = await receive(header.reduce(0) { $0 << 8 | Int($1) }, on: connection) else { return nil }
        return try? JSONDecoder().decode(OpenVerdict.self, from: reply)
    }

    static func receive(_ count: Int, on connection: NWConnection) async -> Data? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in
                continuation.resume(returning: data?.count == count ? data : nil)
            }
        }
    }
}
