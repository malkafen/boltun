import Foundation
import Observation

@MainActor
enum Observe {
    static func until(timeout: Duration, _ condition: @escaping @MainActor () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !Task.isCancelled {
            if condition() { return true }
            guard clock.now < deadline, await nextChange(of: condition, deadline: deadline) else { return !Task.isCancelled && condition() }
        }
        return false
    }

    static func nextChange(of condition: @escaping @MainActor () -> Bool, deadline: ContinuousClock.Instant) async -> Bool {
        let signal = Signal()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                signal.continuation = continuation
                if Task.isCancelled {
                    signal.fire(false)
                    return
                }
                let ready = withObservationTracking {
                    condition()
                } onChange: { [weak signal] in
                    Task { @MainActor in signal?.fire(true) }
                }
                if ready {
                    signal.fire(true)
                    return
                }
                signal.timeout = Task { @MainActor in
                    do {
                        try await Task.sleep(until: deadline, clock: .continuous)
                        signal.fire(false)
                    } catch {}
                }
            }
        } onCancel: {
            Task { @MainActor in signal.fire(false) }
        }
    }

    @MainActor
    final class Signal {
        var continuation: CheckedContinuation<Bool, Never>?
        var timeout: Task<Void, Never>?

        func fire(_ changed: Bool) {
            guard let continuation else { return }
            self.continuation = nil
            timeout?.cancel()
            continuation.resume(returning: changed)
        }
    }
}
