import CryptoKit
import Foundation
import Network

/// One request from the paired iPhone for an extra open of an app.
public struct OpenRequest: Codable, Sendable {
    public let app: String
    public let task: String
    public let used: Int
    public let limit: Int
}

public struct OpenVerdict: Codable, Equatable, Sendable {
    public let approved: Bool
    public let reasoning: String
}

/// Lets a paired iPhone ask this Mac's local model for one more open. It can do nothing else: it can't read
/// or change Curfew's state on this Mac. Off until the user pairs an iPhone. See docs/phone-requests.md.
public final class PhoneRequestServer: @unchecked Sendable {
    /// Returns nil when the model can't answer, and the phone then grants nothing.
    public typealias Reviewer = @Sendable (OpenRequest) async -> OpenVerdict?

    static let serviceType = "_curfew-ask._tcp"
    static let maxMessageBytes = 4096
    private static let receiveTimeout: TimeInterval = 10

    private let secretURL: URL
    private let review: Reviewer
    private let queue = DispatchQueue(label: "com.jakedarrow.curfew.phone-requests")
    private var listener: NWListener?
    private var isReviewing = false
    /// Connections that haven't sent a full request yet. Used only on `queue`.
    private var waiting: [ObjectIdentifier: NWConnection] = [:]

    public init(secretURL: URL, review: @escaping Reviewer) {
        self.secretURL = secretURL
        self.review = review
    }

    public var isPaired: Bool { FileManager.default.fileExists(atPath: secretURL.path) }

    /// Starts only if an iPhone has been paired before.
    public func startIfPaired() {
        guard isPaired else { return }
        _ = pair()
    }

    /// Makes the secret if needed, starts listening, and returns the link to give the iPhone.
    public func pair() -> String? {
        guard let secret = LocalBridgeServer.loadOrCreateToken(at: secretURL) else { return nil }
        if listener == nil { listen(secret: secret) }
        return "curfew://pair?key=\(secret)"
    }

    /// Stops listening and deletes the secret, so the paired iPhone can no longer connect.
    public func unpair() {
        listener?.cancel()
        listener = nil
        try? FileManager.default.removeItem(at: secretURL)
    }

    // MARK: - Connection

    /// Names this Mac on the network without giving the secret away. Must match MacPairing in the iPhone app.
    static func serviceName(secret: String) -> String {
        "Curfew-" + SHA256.hash(data: Data("name:\(secret)".utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// TLS keyed by the shared secret, so only the paired iPhone can connect and nobody else can read it.
    /// Must match OpenRequestClient in the iPhone app.
    static func parameters(secret: String) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let code = HMAC<SHA256>.authenticationCode(for: Data("curfew-ask".utf8), using: SymmetricKey(data: Data(secret.utf8)))
        let psk = code.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("curfew-ask".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions, psk as __DispatchData, identity as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(
            tls.securityProtocolOptions, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        return NWParameters(tls: tls)
    }

    private func listen(secret: String) {
        do {
            let listener = try NWListener(using: Self.parameters(secret: secret))
            listener.service = NWListener.Service(name: Self.serviceName(secret: secret), type: Self.serviceType)
            listener.newConnectionHandler = { [weak self] in self?.accept($0) }
            listener.stateUpdateHandler = { state in
                if case .failed(let error) = state { print("[Curfew] iPhone requests are off: \(error)") }
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            print("[Curfew] iPhone requests are off: \(error)")
        }
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        // Don't let a connection that never sends a request stay open.
        let id = ObjectIdentifier(connection)
        waiting[id] = connection
        queue.asyncAfter(deadline: .now() + Self.receiveTimeout) { [weak self] in
            if self?.waiting[id] === connection { self?.waiting[id] = nil; connection.cancel() }
        }
        receive(4, on: connection) { [weak self] header in
            let length = header.reduce(0) { $0 << 8 | Int($1) }
            guard (1...Self.maxMessageBytes).contains(length) else { return connection.cancel() }
            self?.receive(length, on: connection) { [weak self] body in
                self?.waiting[id] = nil
                self?.answer(body, on: connection)
            }
        }
    }

    private func receive(_ count: Int, on connection: NWConnection, then handle: @escaping @Sendable (Data) -> Void) {
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in
            guard let data, data.count == count else { return connection.cancel() }
            handle(data)
        }
    }

    /// Runs on `queue`. One review at a time, so requests can't pile up on the model.
    private func answer(_ body: Data, on connection: NWConnection) {
        guard !isReviewing, let request = try? JSONDecoder().decode(OpenRequest.self, from: body) else { return connection.cancel() }
        isReviewing = true
        Task {
            let verdict = await review(request)
            queue.async {
                self.isReviewing = false
                guard let verdict, let reply = try? JSONEncoder().encode(verdict), reply.count <= Self.maxMessageBytes else {
                    return connection.cancel()
                }
                let header = withUnsafeBytes(of: UInt32(reply.count).bigEndian) { Data($0) }
                connection.send(content: header + reply, completion: .contentProcessed { _ in
                    // Give the phone a moment to read the reply before closing.
                    self.queue.asyncAfter(deadline: .now() + 1) { connection.cancel() }
                })
            }
        }
    }
}
