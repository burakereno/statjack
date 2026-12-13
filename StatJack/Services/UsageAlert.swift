import Foundation

/// Tracks one CPU, RAM or disk episode. Only an accepted notification consumes it.
@MainActor
final class UsageAlert {
    private var lastDelivered: TimeInterval?
    private var snoozed = false
    private var pending: UUID?
    private var failureCount = 0
    private var retryAt: TimeInterval = 0
    private var task: Task<Void, Never>?

    func submit(value: Double, threshold: Double, deliver: @escaping @MainActor () async throws -> Void) {
        if value < threshold {
            if value == 0 || value < threshold - 5 {
                task?.cancel()
                task = nil
                pending = nil
                recover()
            }
            return
        }
        guard task == nil, !snoozed, failureCount < 4,
              ProcessInfo.processInfo.systemUptime >= retryAt else { return }
        task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.evaluate(value: value, threshold: threshold, authorized: true, deliver: deliver)
            if !Task.isCancelled { self.task = nil }
        }
    }

    private func recover() {
        snoozed = false
        failureCount = 0
        retryAt = 0
    }

    func reset() {
        task?.cancel()
        task = nil
        recover()
        lastDelivered = nil
        pending = nil
    }

    func evaluate(value: Double, threshold: Double, authorized: Bool,
                  now: TimeInterval = ProcessInfo.processInfo.systemUptime,
                  deliver: () async throws -> Void) async {
        if value < threshold && (value < threshold - 5 || value == 0) {
            recover()
            return
        }
        guard authorized, threshold > 0, now >= retryAt, failureCount < 4, value >= threshold, !snoozed, pending == nil,
              lastDelivered.map({ now - $0 >= 300 }) ?? true else { return }
        let id = UUID()
        pending = id
        defer { if pending == id { pending = nil } }
        do {
            try await deliver()
            guard pending == id else { return }
            failureCount = 0
            retryAt = 0
            lastDelivered = now
            snoozed = true
        } catch {
            guard pending == id else { return }
            // A sustained high episode gets three retries, then waits for recovery.
            retryAt = now + [5.0, 30, 120, .infinity][failureCount]
            failureCount += 1
        }
    }
}
