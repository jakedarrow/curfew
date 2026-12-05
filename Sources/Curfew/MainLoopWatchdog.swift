import Foundation
import Darwin

/// Pure health policy: a suspended machine gets a fresh grace period; a live
/// process whose main loop stops acknowledging probes is restarted by launchd.
public struct MainLoopHealth: Sendable {
    private var pendingSince: TimeInterval?
    private var lastProbe: TimeInterval?
    public init() {}

    public mutating func probe(at now: TimeInterval) -> Bool {
        if let lastProbe, now - lastProbe > 30 { pendingSince = nil }
        lastProbe = now
        if let pendingSince, now - pendingSince >= 90 { return false }
        if pendingSince == nil { pendingSince = now }
        return true
    }
    public mutating func acknowledge() { pendingSince = nil }
}

public final class MainLoopWatchdog: @unchecked Sendable {
    public static let shared = MainLoopWatchdog()
    private let queue = DispatchQueue(label: "com.jakedarrow.curfew.main-loop-watchdog", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var health = MainLoopHealth()
    private init() {}

    public func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(deadline: .now() + 15, repeating: 15)
            source.setEventHandler { [self] in
                guard health.probe(at: ProcessInfo.processInfo.systemUptime) else {
                    let message = "[Curfew] Main loop unresponsive for 90 seconds; exiting for launchd recovery.\n"
                    FileHandle.standardError.write(Data(message.utf8))
                    _exit(EXIT_FAILURE)
                }
                DispatchQueue.main.async { [self] in
                    queue.async { [self] in health.acknowledge() }
                }
            }
            timer = source
            source.resume()
        }
    }
}
