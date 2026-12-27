import Foundation
import Network

/// A small control API for programs on this Mac. Every request needs the per-install
/// secret, and browser requests are always refused. See docs/local-control-server.md.
public final class LocalBridgeServer: @unchecked Sendable {
    public static let shared = LocalBridgeServer(
        port: 48200,
        tokenURL: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Curfew/control-token")
    )
    
    private static let maxRequestBytes = 65536
    
    private var listener: NWListener?
    private let port: UInt16
    private let tokenURL: URL
    private var token = ""
    private let queue = DispatchQueue(label: "com.smartscreen.bridgeserver")
    
    init(port: UInt16, tokenURL: URL) {
        self.port = port
        self.tokenURL = tokenURL
    }
    
    public func start() {
        // Without a secret the server stays off; it never runs unprotected.
        guard let token = Self.loadOrCreateToken(at: tokenURL) else {
            print("[Curfew] Local bridge is off: its secret could not be read or saved")
            return
        }
        self.token = token
        
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            // Loopback only, so other devices can't connect.
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: self.port)!)
            let l = try NWListener(using: params)
            self.listener = l
            
            l.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }
            
            l.stateUpdateHandler = { [port] state in
                switch state {
                case .ready:
                    print("[Curfew] Local bridge listening on http://127.0.0.1:\(port)")
                case .failed(let error):
                    print("[Curfew] Local bridge failed: \(error)")
                default:
                    break
                }
            }
            
            l.start(queue: queue)
        } catch {
            print("[Curfew] Could not start NWListener on port \(port): \(error)")
        }
    }
    
    // MARK: - Secret
    
    /// Reads the per-install secret, or makes a new one if it is missing, damaged,
    /// a link, or readable by other users of this Mac.
    static func loadOrCreateToken(at url: URL) -> String? {
        let existing = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if existing >= 0 {
            defer { close(existing) }
            var info = stat()
            var buffer = [UInt8](repeating: 0, count: 65)
            if fstat(existing, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
               info.st_uid == getuid(), info.st_mode & 0o077 == 0,
               read(existing, &buffer, buffer.count) == 64 {
                let saved = String(decoding: buffer.prefix(64), as: UTF8.self)
                if saved.allSatisfy(\.isHexDigit) { return saved }
            }
        }
        
        // SystemRandomNumberGenerator is cryptographically secure on Apple platforms.
        let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary = folder.appendingPathComponent(".control-token-\(UUID().uuidString)").path
        // Private from the moment it exists, then moved into place whole.
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return nil }
        let written = write(fd, token, token.utf8.count)
        close(fd)
        guard written == token.utf8.count, rename(temporary, url.path) == 0 else {
            unlink(temporary)
            return nil
        }
        return token
    }
    
    /// The status to refuse a request with, or nil if it may go ahead.
    private func refusal(headerLines: ArraySlice<String>) -> Int? {
        var headers: [String: [String]] = [:]
        for line in headerLines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased(), default: []]
                .append(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
        // A rebinding site reaches this address under its own name, so only accept ours.
        guard let hosts = headers["host"], hosts.count == 1,
              ["127.0.0.1:\(port)", "localhost:\(port)"].contains(hosts[0].lowercased()) else { return 403 }
        // Only browsers send Origin, and no web page is meant to use this server.
        guard headers["origin"] == nil else { return 403 }
        guard let auth = headers["authorization"], auth.count == 1,
              Self.matches(auth[0], "Bearer \(token)") else { return 401 }
        return nil
    }
    
    /// Compares without stopping at the first difference, so timing reveals nothing useful.
    private static func matches(_ given: String, _ expected: String) -> Bool {
        let a = Array(given.utf8), b = Array(expected.utf8)
        return a.count == b.count && zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
    
    // MARK: - Requests
    
    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        readRequest(connection: connection)
    }
    
    private func readRequest(connection: NWConnection, accumulatedData: Data = Data()) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] content, _, isComplete, error in
            guard let self = self else {
                connection.cancel()
                return
            }
            
            var currentData = accumulatedData
            if let data = content {
                currentData.append(data)
            }
            
            guard error == nil else {
                connection.cancel()
                return
            }
            guard currentData.count <= Self.maxRequestBytes else {
                self.sendResponse(connection: connection, status: 413, body: "Too Large")
                return
            }
            
            guard let reqStr = String(data: currentData, encoding: .utf8) else {
                if isComplete {
                    connection.cancel()
                } else {
                    self.readRequest(connection: connection, accumulatedData: currentData)
                }
                return
            }
            
            if let headerEndRange = reqStr.range(of: "\r\n\r\n") {
                let headers = String(reqStr[..<headerEndRange.lowerBound])
                let body = String(reqStr[headerEndRange.upperBound...])
                
                var expectedContentLength = 0
                for line in headers.components(separatedBy: "\r\n") {
                    if line.lowercased().hasPrefix("content-length:") {
                        let valStr = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                        expectedContentLength = Int(valStr) ?? 0
                        break
                    }
                }
                
                if body.utf8.count < expectedContentLength && !isComplete {
                    self.readRequest(connection: connection, accumulatedData: currentData)
                    return
                }
                
                self.processHttpRequest(reqStr: reqStr, connection: connection)
            } else {
                if isComplete {
                    self.processHttpRequest(reqStr: reqStr, connection: connection)
                } else {
                    self.readRequest(connection: connection, accumulatedData: currentData)
                }
            }
        }
    }
    
    private func processHttpRequest(reqStr: String, connection: NWConnection) {
        let head = reqStr.range(of: "\r\n\r\n").map { String(reqStr[..<$0.lowerBound]) } ?? reqStr
        let lines = head.components(separatedBy: "\r\n")
        let firstLine = lines[0]
        
        let parts = firstLine.components(separatedBy: " ")
        guard parts.count >= 2 else {
            sendResponse(connection: connection, status: 400, body: "Bad Request")
            return
        }
        
        let method = parts[0].uppercased()
        let path = parts[1]
        
        if let status = refusal(headerLines: lines.dropFirst()) {
            sendResponse(connection: connection, status: status, body: "Refused")
            return
        }
        
        // Reading is GET; anything that changes state is POST.
        let methods = ["/api/status": "GET", "/api/focus": "POST", "/api/watch-event": "POST", "/api/arbitrate": "POST"]
        guard let allowed = methods[path] else {
            sendResponse(connection: connection, status: 404, body: "Not Found")
            return
        }
        guard method == allowed else {
            sendResponse(connection: connection, status: 405, body: "Method Not Allowed")
            return
        }
        
        if path == "/api/status" {
            let state = StorageManager.shared.state
            DispatchQueue.main.async { [weak self] in
                let activeApp = AppTracker.shared.activeAppName
                let responseObj: [String: Any] = [
                    "focusModeActive": state.focusModeActive,
                    "activeApp": activeApp,
                    "sessionName": state.currentSessionName,
                    "todayMinutes": state.todayMinutesSpent,
                    "dailyLimitMinutes": state.dailyLimitMinutes
                ]
                if let jsonData = try? JSONSerialization.data(withJSONObject: responseObj),
                   let jsonString = String(data: jsonData, encoding: .utf8) {
                    self?.sendResponse(connection: connection, status: 200, contentType: "application/json", body: jsonString)
                } else {
                    self?.sendResponse(connection: connection, status: 500, body: "{}")
                }
            }
            return
        }
        
        if path == "/api/focus" {
            if let bodyData = extractBody(reqStr: reqStr) {
                if let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] {
                    if let active = json["active"] as? Bool {
                        StorageManager.shared.update { s in
                            s.focusModeActive = active
                            if let name = json["sessionName"] as? String {
                                s.currentSessionName = name
                            }
                        }
                    }
                }
            }
            sendResponse(connection: connection, status: 200, contentType: "application/json", body: "{\"success\":true}")
            return
        }
        
        if path == "/api/watch-event" {
            if let bodyData = extractBody(reqStr: reqStr) {
                if let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] {
                    if let totalMin = json["totalMinutesToday"] as? Int {
                        StorageManager.shared.update { s in
                            s.todayMinutesSpent = totalMin
                        }
                    }
                }
            }
            sendResponse(connection: connection, status: 200, contentType: "application/json", body: "{\"success\":true}")
            return
        }
        
        if path == "/api/arbitrate" {
            if let bodyData = extractBody(reqStr: reqStr),
               let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] {
                let task = json["task"] as? String ?? "Mobile Intent"
                let consequence = json["consequence"] as? String ?? ""
                let requestedMinutes = json["requestedMinutes"] as? Int ?? 10
                let round = json["round"] as? Int ?? 1
                
                Task { [weak self] in
                    let result = await IntentArbitrator.shared.evaluateWithAI(
                        task: task,
                        consequence: consequence,
                        requestedMinutes: requestedMinutes,
                        round: round,
                        activeAppName: "iPhone Companion"
                    )
                    let responseObj: [String: Any] = [
                        "isApproved": result.isApproved,
                        "grantedMinutes": result.grantedMinutes,
                        "decisionSummary": result.decisionSummary,
                        "reasoning": result.reasoning,
                        "taskTitle": result.taskTitle,
                        "suggestedScope": result.suggestedScope,
                        "isCounterOffer": result.isCounterOffer
                    ]
                    if let resData = try? JSONSerialization.data(withJSONObject: responseObj),
                       let resStr = String(data: resData, encoding: .utf8) {
                        self?.sendResponse(connection: connection, status: 200, contentType: "application/json", body: resStr)
                    } else {
                        self?.sendResponse(connection: connection, status: 500, body: "{}")
                    }
                }
                return
            }
            sendResponse(connection: connection, status: 400, body: "Bad Request")
        }
    }
    
    private func extractBody(reqStr: String) -> Data? {
        let parts = reqStr.components(separatedBy: "\r\n\r\n")
        if parts.count > 1 {
            return parts[1].data(using: .utf8)
        }
        return nil
    }
    
    private func sendResponse(connection: NWConnection, status: Int, contentType: String = "text/plain", body: String) {
        let statusText = status == 200 ? "OK" : (status == 404 ? "Not Found" : "Error")
        let bodyData = body.data(using: .utf8) ?? Data()
        let resp = "HTTP/1.1 \(status) \(statusText)\r\n" +
                   "Content-Type: \(contentType)\r\n" +
                   "Content-Length: \(bodyData.count)\r\n" +
                   "Connection: close\r\n\r\n" + body
        
        connection.send(content: resp.data(using: .utf8), completion: .contentProcessed({ _ in
            connection.cancel()
        }))
    }
}
