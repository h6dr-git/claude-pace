import Foundation

/// Runs the official `agy usage --json` query on a timer and writes
/// `gemini-snapshot.json` (GeminiUsageCollector). Runs on its own serial queue
/// so a slow Claude poll never blocks Gemini and vice versa.
final class GeminiUsagePoller {
    static let shared = GeminiUsagePoller()

    typealias Status = ClaudePollStatus

    private let queue = DispatchQueue(label: "Cadence.GeminiUsagePoller")
    private let statusLock = NSLock()
    private var runningSinceUptime: TimeInterval?
    private var lastAttempt: Date?

    private init() {}

    var status: Status {
        statusLock.lock()
        defer { statusLock.unlock() }
        let runningFor = runningSinceUptime.map { ProcessInfo.processInfo.systemUptime - $0 }
        return Status(runningFor: runningFor, lastAttempt: lastAttempt)
    }

    func refreshIfDue(
        interval: TimeInterval = 180,
        force: Bool = false,
        completion: ((Bool) -> Void)? = nil
    ) {
        queue.async {
            let started = Date()
            self.statusLock.lock()
            let due = force || self.lastAttempt.map { started.timeIntervalSince($0) >= interval } ?? true
            if due {
                self.runningSinceUptime = ProcessInfo.processInfo.systemUptime
                self.lastAttempt = started
            }
            self.statusLock.unlock()
            guard due else { return }

            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let context = GeminiUsageCollector.Context(
                home: home,
                environment: [
                    "HOME": home,
                    "USER": NSUserName(),
                    "PATH": CollectorEnvironment.appSearchPath
                ],
                agyBin: nil
            )
            let status = GeminiUsageCollector.poll(context, io: .silent)

            self.statusLock.lock()
            self.runningSinceUptime = nil
            self.statusLock.unlock()
            DispatchQueue.main.async { completion?(status == 0) }
        }
    }
}
