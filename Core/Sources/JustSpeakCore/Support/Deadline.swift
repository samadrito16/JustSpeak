import Foundation

public enum DeadlineResult<T: Sendable>: Sendable {
    case completed(T)
    case timedOut
}

/// Runs an operation with a hard wall-clock deadline. The operation is cancelled on timeout,
/// but the caller is resumed immediately even if the operation ignores cancellation.
public func withDeadline<T: Sendable>(
    seconds: Double,
    operation: @escaping @Sendable () async -> T
) async -> (result: DeadlineResult<T>, elapsedMs: Double) {
    let started = Date()
    return await withCheckedContinuation { (continuation: CheckedContinuation<(DeadlineResult<T>, Double), Never>) in
        let box = DeadlineBox(continuation: continuation, started: started)
        let work = Task {
            let value = await operation()
            box.finish(.completed(value))
        }
        let timer = Task {
            let nanoseconds = UInt64(max(0, seconds) * 1_000_000_000)
            do {
                try await Task.sleep(nanoseconds: nanoseconds)
            } catch {
                return
            }
            box.finish(.timedOut)
        }
        box.setTasks(work: work, timer: timer)
    }
}

private final class DeadlineBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(DeadlineResult<T>, Double), Never>?
    private let started: Date
    private var work: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var hasFinished = false

    init(continuation: CheckedContinuation<(DeadlineResult<T>, Double), Never>, started: Date) {
        self.continuation = continuation
        self.started = started
    }

    func setTasks(work: Task<Void, Never>, timer: Task<Void, Never>) {
        lock.lock()
        let alreadyFinished = hasFinished
        if !alreadyFinished {
            self.work = work
            self.timer = timer
        }
        lock.unlock()
        if alreadyFinished {
            work.cancel()
            timer.cancel()
        }
    }

    func finish(_ result: DeadlineResult<T>) {
        lock.lock()
        guard !hasFinished else {
            lock.unlock()
            return
        }
        hasFinished = true
        let continuation = self.continuation
        self.continuation = nil
        let work = self.work
        let timer = self.timer
        self.work = nil
        self.timer = nil
        lock.unlock()

        work?.cancel()
        timer?.cancel()
        let elapsed = Date().timeIntervalSince(started) * 1000
        continuation?.resume(returning: (result, elapsed))
    }
}
