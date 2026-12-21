import AppKit

@MainActor
final class SnoozeDeadlineScheduler {
    typealias Callback = @MainActor @Sendable () -> Void
    typealias Cancellation = @Sendable () -> Void
    typealias Schedule = @MainActor (TimeInterval, @escaping Callback) -> Cancellation

    let now: () -> Date
    private let schedule: Schedule
    private let clockCenter: NotificationCenter
    private let wakeCenter: NotificationCenter
    private var deadline: Date?
    private var generation = UUID()
    private var cancellation: Cancellation?
    private var observers: [ClockObservation] = []
    private var observationGeneration: UUID?

    init(
        now: @escaping () -> Date = Date.init,
        schedule: @escaping Schedule = SnoozeDeadlineScheduler.scheduleOnce,
        clockCenter: NotificationCenter = .default,
        wakeCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.now = now
        self.schedule = schedule
        self.clockCenter = clockCenter
        self.wakeCenter = wakeCenter
    }

    deinit {
        cancellation?()
    }

    func observeClockChanges(_ reconcile: @escaping @MainActor @Sendable (Date) -> Void) {
        let token = UUID()
        observationGeneration = token
        let callback: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.observationGeneration == token else { return }
                self.cancelTimer()
                reconcile(self.now())
            }
        }
        observers = [
            ClockObservation(center: clockCenter, name: .NSSystemClockDidChange, callback: callback),
            ClockObservation(center: wakeCenter, name: NSWorkspace.didWakeNotification, callback: callback)
        ]
    }

    func update(deadline: Date?, onFire: @escaping @MainActor @Sendable (Date) -> Void) {
        guard self.deadline != deadline else { return }
        cancelTimer()
        guard let deadline else { return }
        self.deadline = deadline
        let token = generation
        let delay = Self.delay(until: deadline, now: now())
        cancellation = schedule(delay) { [weak self] in
            guard let self, generation == token else { return }
            cancelTimer()
            onFire(now())
        }
    }

    func stop() {
        cancelTimer()
        observationGeneration = nil
        observers.removeAll()
    }

    private func cancelTimer() {
        generation = UUID()
        cancellation?()
        cancellation = nil
        deadline = nil
    }

    private static func delay(until deadline: Date, now: Date) -> TimeInterval {
        let maximumDelay = TimeInterval(Int64.max / 2 / 1_000_000_000)
        return min(maximumDelay, max(0, deadline.timeIntervalSince(now)))
    }

    private static func scheduleOnce(delay: TimeInterval, callback: @escaping Callback) -> Cancellation {
        let task = Task {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            callback()
        }
        return { task.cancel() }
    }
}

private final nonisolated class ClockObservation {
    private let center: NotificationCenter
    private let token: NSObjectProtocol

    init(center: NotificationCenter, name: Notification.Name, callback: @escaping @Sendable (Notification) -> Void) {
        self.center = center
        token = center.addObserver(forName: name, object: nil, queue: .main, using: callback)
    }

    deinit {
        center.removeObserver(token)
    }
}
