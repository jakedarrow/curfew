import Foundation

// Runs the real LocalBridgeServer on a spare port against the made-up state below.
// The stand-ins replace the app's own types, so this can't read or change live data,
// call the AI model, or start any enforcement. Compile it with LocalBridgeServer.swift only.

struct AppState: Sendable {
    var focusModeActive = false
    var currentSessionName = "Made-up session"
    var todayMinutesSpent = 7
    var dailyLimitMinutes = 60
}

final class StorageManager: @unchecked Sendable {
    static let shared = StorageManager()
    private let lock = NSLock()
    private var value = AppState()
    var state: AppState { lock.withLock { value } }
    func update(_ block: (inout AppState) -> Void) { lock.withLock { block(&value) } }
}

@MainActor final class AppTracker {
    static let shared = AppTracker()
    let activeAppName = "Made-up app"
}

struct ArbitrationResult: Sendable {
    let isApproved = false
    let grantedMinutes = 0
    let decisionSummary = "Made-up decision"
    let reasoning = ""
    let taskTitle = ""
    let suggestedScope = ""
    let isCounterOffer = false
}

final class IntentArbitrator: @unchecked Sendable {
    static let shared = IntentArbitrator()
    private let lock = NSLock()
    private var count = 0
    var calls: Int { lock.withLock { count } }
    func evaluateWithAI(task: String, consequence: String, requestedMinutes: Int, round: Int, activeAppName: String?) async -> ArbitrationResult {
        lock.withLock { count += 1 }
        return ArbitrationResult()
    }
}

/// Sends raw bytes so each check controls Host and Origin exactly. Returns nil if it can't connect.
func send(_ request: String, to address: String = "127.0.0.1", port: UInt16) async -> String? {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
            var hints = addrinfo()
            hints.ai_socktype = SOCK_STREAM
            hints.ai_flags = AI_NUMERICHOST
            var info: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(address, String(port), &hints, &info) == 0, let ai = info?.pointee else {
                return continuation.resume(returning: nil)
            }
            defer { freeaddrinfo(info) }
            let fd = socket(ai.ai_family, SOCK_STREAM, 0)
            defer { close(fd) }
            var timeout = timeval(tv_sec: 3, tv_usec: 0)
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            // Some virtual interfaces never answer, so give up on connecting after two seconds.
            let flags = fcntl(fd, F_GETFL)
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            if connect(fd, ai.ai_addr, ai.ai_addrlen) != 0 {
                var ready = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                var error: Int32 = 0
                var length = socklen_t(MemoryLayout<Int32>.size)
                guard errno == EINPROGRESS, poll(&ready, 1, 2000) == 1,
                      getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0, error == 0 else {
                    return continuation.resume(returning: nil)
                }
            }
            _ = fcntl(fd, F_SETFL, flags)
            let bytes = Array(request.utf8)
            var sent = 0
            while sent < bytes.count {
                let n = bytes[sent...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
                if n <= 0 { break }
                sent += n
            }
            var response = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = read(fd, &buffer, buffer.count)
                if n <= 0 { break }
                response.append(contentsOf: buffer[0..<n])
            }
            continuation.resume(returning: String(decoding: response, as: UTF8.self))
        }
    }
}

/// This Mac's own non-loopback addresses: the ones another device would connect to.
func networkAddresses() -> [String] {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return [] }
    defer { freeifaddrs(list) }
    var result: [String] = []
    var next = list
    while let item = next {
        next = item.pointee.ifa_next
        guard let address = item.pointee.ifa_addr, item.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
              [AF_INET, AF_INET6].contains(Int32(address.pointee.sa_family)) else { continue }
        var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        if getnameinfo(address, socklen_t(address.pointee.sa_len), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 {
            result.append(String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
        }
    }
    return result
}

func listeningSockets(port: UInt16) throws -> [String] {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
    process.arguments = ["-nP", "-a", "-p", "\(getpid())", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fn"]
    process.standardOutput = pipe
    try process.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return output.split(separator: "\n").filter { $0.hasPrefix("n") }.map { String($0.dropFirst()) }
}

func sparePort() -> UInt16 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            precondition(bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0)
        }
    }
    return UInt16(bigEndian: address.sin_port)
}

@main
struct LocalBridgeSecurityChecks {
    static func main() async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        alarm(60) // Fail rather than hang.
        var passed = 0
        var failures: [String] = []
        func check(_ value: Bool, _ name: String) {
            if value { passed += 1 } else { failures.append(name); print("FAIL: \(name)") }
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("curfew-bridge-checks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let tokenFile = folder.appendingPathComponent("control-token")
        let port = sparePort()
        precondition(port != 48200, "Never use the live port")
        let server = LocalBridgeServer(port: port, tokenURL: tokenFile)
        server.start()
        for _ in 0..<50 where try listeningSockets(port: port).isEmpty { try await Task.sleep(nanoseconds: 100_000_000) }

        let storage = StorageManager.shared
        let local = "127.0.0.1:\(port)"
        let token = (try? String(contentsOf: tokenFile, encoding: .utf8)) ?? ""
        let secret = "Authorization: Bearer \(token)"
        let focus = #"{"active":true,"sessionName":"Changed"}"#

        func request(_ method: String, _ path: String, host: String?, headers: [String] = [], body: String = "") -> String {
            var lines = ["\(method) \(path) HTTP/1.1"]
            if let host { lines.append("Host: \(host)") }
            lines += headers
            if !body.isEmpty { lines.append("Content-Length: \(body.utf8.count)") }
            return lines.joined(separator: "\r\n") + "\r\n\r\n" + body
        }
        func reset() { storage.update { $0 = AppState() } }
        func unchanged() -> Bool {
            let s = storage.state
            return !s.focusModeActive && s.currentSessionName == "Made-up session" && s.todayMinutesSpent == 7
        }
        func status(_ response: String?) -> Int {
            guard let parts = response?.split(separator: " "), parts.count > 1 else { return 0 }
            return Int(parts[1]) ?? 0
        }
        /// Refused, nothing changed, nothing private returned, and no permission given to web pages.
        func refused(_ name: String, _ text: String, expect code: Int) async {
            reset()
            let calls = IntentArbitrator.shared.calls
            let response = await send(text, port: port)
            check(status(response) == code, "\(name): refused with \(code), got \(status(response))")
            check(unchanged() && IntentArbitrator.shared.calls == calls, "\(name): state unchanged")
            check(response?.contains("Made-up") != true, "\(name): nothing private returned")
            check(response?.lowercased().contains("access-control-allow") != true, "\(name): no cross-site permission")
        }

        // 1. Another device on the network.
        let sockets = try listeningSockets(port: port)
        check(sockets == [local], "Listens on 127.0.0.1 only, got \(sockets)")
        let addresses = networkAddresses()
        if addresses.isEmpty { print("NOTE: no network address on this Mac; only the listening address was checked") }
        reset()
        let reached = await withTaskGroup(of: Bool.self) { group in
            for address in addresses {
                let host = address.contains(":") ? "[\(address)]:\(port)" : "\(address):\(port)"
                let text = request("POST", "/api/focus", host: host, body: focus)
                group.addTask { await send(text, to: address, port: port) != nil }
            }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        check(reached == 0, "Another device can't connect (\(reached) of \(addresses.count) network addresses answered)")
        check(unchanged(), "Another device can't change state")

        // 2. A web page open in a browser on this Mac.
        let site = "Origin: https://example.org"
        await refused("Cross-site JSON post", request("POST", "/api/focus", host: local, headers: [site, "Content-Type: application/json"], body: focus), expect: 403)
        await refused("Cross-site simple form post", request("POST", "/api/focus", host: local, headers: [site, "Content-Type: text/plain"], body: focus), expect: 403)
        await refused("Sandboxed page post", request("POST", "/api/focus", host: local, headers: ["Origin: null", "Content-Type: text/plain"], body: focus), expect: 403)
        await refused("Cross-site watch time", request("POST", "/api/watch-event", host: local, headers: [site], body: #"{"totalMinutesToday":999}"#), expect: 403)
        await refused("Cross-site AI request", request("POST", "/api/arbitrate", host: local, headers: [site], body: #"{"task":"x"}"#), expect: 403)
        await refused("Cross-site preflight", request("OPTIONS", "/api/focus", host: local, headers: [site, "Access-Control-Request-Method: POST"]), expect: 403)
        await refused("Cross-site status read", request("GET", "/api/status", host: local, headers: [site]), expect: 403)
        await refused("Origin is refused even with the secret", request("POST", "/api/focus", host: local, headers: [site, secret], body: focus), expect: 403)
        // Image and link requests carry no Origin header.
        await refused("GET without Origin", request("GET", "/api/focus?active=true&sessionName=Changed", host: local), expect: 401)

        // 3. DNS rebinding: the browser believes this server is the attacker's own site.
        for host in ["rebind.example.org:\(port)", "127.0.0.1.example.org:\(port)", "rebind.example.org", "127.0.0.1", "127.0.0.1:1", "localhost.:\(port)"] {
            await refused("Rebinding post", request("POST", "/api/focus", host: host, body: focus), expect: 403)
            await refused("Rebinding read, even with the secret", request("GET", "/api/status", host: host, headers: [secret]), expect: 403)
        }
        await refused("Missing Host", request("POST", "/api/focus", host: nil, headers: [secret], body: focus), expect: 403)
        await refused("Two Hosts", request("POST", "/api/focus", host: local, headers: ["Host: example.org", secret], body: focus), expect: 403)

        // 4. The secret.
        await refused("No secret", request("POST", "/api/focus", host: local, body: focus), expect: 401)
        await refused("No secret, status", request("GET", "/api/status", host: local), expect: 401)
        for wrong in ["", "x", String(repeating: "0", count: 64), String(token.dropLast()), token + "0"] {
            await refused("Wrong secret", request("POST", "/api/focus", host: local, headers: ["Authorization: Bearer \(wrong)"], body: focus), expect: 401)
        }
        await refused("Secret in the URL", request("POST", "/api/focus?token=\(token)", host: local, body: focus), expect: 401)
        await refused("GET can't change state, even with the secret", request("GET", "/api/focus", host: local, headers: [secret], body: focus), expect: 405)
        // The server may hang up before it has read everything, so the 413 itself can be lost.
        reset()
        let big = await send(request("POST", "/api/focus", host: local, headers: [secret], body: focus + String(repeating: " ", count: 200_000)), port: port)
        check([0, 413].contains(status(big)) && unchanged(), "Oversized request is refused")

        // 5. The proper caller still works.
        for host in [local, "localhost:\(port)"] {
            reset()
            let response = await send(request("POST", "/api/focus", host: host, headers: [secret], body: focus), port: port)
            check(status(response) == 200 && storage.state.focusModeActive && storage.state.currentSessionName == "Changed", "Focus works with the secret")
        }
        reset()
        let read = await send(request("GET", "/api/status", host: local, headers: [secret]), port: port)
        check(status(read) == 200 && read?.contains("Made-up session") == true, "Status works with the secret")
        let watch = await send(request("POST", "/api/watch-event", host: local, headers: [secret], body: #"{"totalMinutesToday":9}"#), port: port)
        check(status(watch) == 200 && storage.state.todayMinutesSpent == 9, "Watch time works with the secret")
        let ask = await send(request("POST", "/api/arbitrate", host: local, headers: [secret], body: #"{"task":"x"}"#), port: port)
        check(status(ask) == 200 && ask?.contains("Made-up decision") == true, "AI request works with the secret")

        // 6. The secret's file.
        func mode(_ url: URL) throws -> Int {
            try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int ?? -1
        }
        check(token.count == 64 && token.allSatisfy(\.isHexDigit), "256-bit secret")
        check((try? mode(tokenFile)) == 0o600, "Secret is readable only by its owner")
        check(LocalBridgeServer.loadOrCreateToken(at: tokenFile) == token, "Secret survives a restart")
        check(LocalBridgeServer.loadOrCreateToken(at: folder.appendingPathComponent("other")) != token, "Each install gets its own secret")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let exposed = folder.appendingPathComponent("exposed")
        FileManager.default.createFile(atPath: exposed.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o644])
        let replaced = LocalBridgeServer.loadOrCreateToken(at: exposed)
        check(replaced != nil && replaced != token && (try? mode(exposed)) == 0o600, "A secret others could read is replaced")
        let empty = folder.appendingPathComponent("empty")
        FileManager.default.createFile(atPath: empty.path, contents: Data(), attributes: [.posixPermissions: 0o600])
        check(LocalBridgeServer.loadOrCreateToken(at: empty)?.count == 64, "A damaged secret is replaced")
        let target = folder.appendingPathComponent("target")
        FileManager.default.createFile(atPath: target.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600])
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let viaLink = LocalBridgeServer.loadOrCreateToken(at: link)
        check(viaLink != nil && viaLink != token && (try? String(contentsOf: target, encoding: .utf8)) == token, "A link is replaced, not followed")
        // With nowhere safe to keep a secret, the server must stay off rather than run open.
        let closedPort = sparePort()
        let closed = LocalBridgeServer(port: closedPort, tokenURL: URL(fileURLWithPath: "/dev/null/control-token"))
        closed.start()
        try await Task.sleep(nanoseconds: 500_000_000)
        check(try listeningSockets(port: closedPort).isEmpty, "No secret means no server")

        guard failures.isEmpty else {
            print("FAILED: \(failures.count) of \(passed + failures.count) checks")
            exit(1)
        }
        print("PASS: \(passed) local control server security checks")
    }
}
