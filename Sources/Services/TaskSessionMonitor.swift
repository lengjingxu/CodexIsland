import Foundation

/// Owns the periodic read-only App Server observation loop. It deliberately
/// knows nothing about tasks or Agent messages; the client supplies the poll
/// action, which can project the returned thread summaries into the task store.
@MainActor
public final class TaskSessionMonitor {
    private var timer: Timer?

    public init() {}

    deinit {
        timer?.invalidate()
    }

    public func start(interval: TimeInterval = 5, poll: @escaping @MainActor () -> Void) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
            Task { @MainActor in
                poll()
            }
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }
}
