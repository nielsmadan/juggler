import Foundation
@testable import Juggler
import Testing

private enum SessionActivatorMockError: Error {
    case failed
}

actor SessionActivatorMockBridge: TerminalBridge {
    enum Behavior: Sendable {
        case succeeds
        case sessionNotFound
        case fails
        case suspends
        case suspendsOnce
        case suspendsThenFails
        case suspendsThenNotFound
        case commandFailsWithLookup
    }

    private let behaviors: [String: Behavior]
    private var activationCalls: [String] = []
    private var highlightCalls: [String] = []
    private var startedActivations: Set<String> = []
    private var startWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var activationContinuations: [String: CheckedContinuation<Void, Never>] = [:]
    private let probeGate = AsyncStream<Void>.makeStream()
    private(set) var probeStarted = false

    init(behaviors: [String: Behavior] = [:]) {
        self.behaviors = behaviors
    }

    func start() async throws {}
    func stop() async {}

    func activate(sessionID: String) async throws {
        activationCalls.append(sessionID)
        startedActivations.insert(sessionID)
        startWaiters.removeValue(forKey: sessionID)?.forEach { $0.resume() }

        switch behaviors[sessionID] ?? .succeeds {
        case .succeeds:
            return
        case .sessionNotFound:
            throw TerminalBridgeError.commandFailed("Session not found")
        case .fails:
            throw SessionActivatorMockError.failed
        case .commandFailsWithLookup:
            throw TerminalBridgeError.commandFailed("Temporary command failure")
        case .suspends, .suspendsOnce, .suspendsThenFails, .suspendsThenNotFound:
            if behaviors[sessionID] == .suspendsOnce, activationCalls.filter({ $0 == sessionID }).count > 1 { return }
            await withTaskCancellationHandler {
                guard !Task.isCancelled else { return }
                await withCheckedContinuation { continuation in
                    activationContinuations[sessionID] = continuation
                }
            } onCancel: {
                Task { await self.completeActivation(sessionID) }
            }
            try Task.checkCancellation()
            if behaviors[sessionID] == .suspendsThenFails { throw SessionActivatorMockError.failed }
            if behaviors[sessionID] ==
                .suspendsThenNotFound { throw TerminalBridgeError.commandFailed("Session not found") }
        }
    }

    func highlight(sessionID: String, tabConfig _: HighlightConfig?, paneConfig _: HighlightConfig?) async throws {
        highlightCalls.append(sessionID)
    }

    func recordedHighlightCalls() -> [String] {
        highlightCalls
    }

    func getSessionInfo(sessionID: String) async throws -> TerminalSessionInfo? {
        guard behaviors[sessionID] == .commandFailsWithLookup else { return nil }
        probeStarted = true
        for await _ in probeGate.stream {}
        return TerminalSessionInfo(id: sessionID, tabName: "Tab", windowName: "Window", tabIndex: 0,
                                   paneIndex: 0, paneCount: 1, isActive: false)
    }

    func releaseProbe() { probeGate.continuation.finish() }

    func recordedActivationCalls() -> [String] {
        activationCalls
    }

    func waitUntilActivationStarts(_ sessionID: String) async {
        guard !startedActivations.contains(sessionID) else { return }
        await withCheckedContinuation { continuation in
            startWaiters[sessionID, default: []].append(continuation)
        }
    }

    func completeActivation(_ sessionID: String) {
        activationContinuations.removeValue(forKey: sessionID)?.resume()
    }
}

private struct PresentedActivationBeacon: Equatable {
    let title: String
    let note: String?
    let metadata: String?
    let force: Bool
}

@Suite(.serialized)
@MainActor
struct SessionActivatorTests {
    private enum SnoozePolicy: CaseIterable {
        case cycle
        case undo
        case notification
        case explicit
    }

    @Test(arguments: SnoozePolicy.allCases, [false, true])
    private func snoozingDuringBridgeInvalidatesDeferredActivation(policyKind: SnoozePolicy,
                                                                   clears: Bool) async throws {
        let restore = preserveDefaults(AppStorageKeys.highlightOnHotkey)
        defer { restore() }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.highlightOnHotkey)
        let manager = TestFixtures.isolatedSessionManager()
        let target = makeSession("target", state: policyKind == .undo ? .working : .idle)
        let source = makeSession("source")
        manager.testSetSessions([target, source])
        let bridge = SessionActivatorMockBridge(behaviors: [target.id: .suspends])
        let registry = TerminalBridgeRegistry()
        await registry.register(bridge, for: .iterm2)
        let activator = SessionActivator(sessionManager: manager, registry: registry, presentBeacon: { _, _, _, _ in })
        let policy: SessionActivationPolicy = switch policyKind {
        case .cycle: .cycleEligible
        case .undo: .cycleUndo(source: source.snoozeNavigationContext)
        case .notification: try .notification(#require(manager.makeNotificationTarget(sessionID: target.id)))
        case .explicit: .explicit
        }
        let task = Task {
            await activator.activate(session: target, trigger: .hotkey, policy: policy, presentation: .failureOnly)
        }
        await bridge.waitUntilActivationStarts(target.id)
        let now = Date()
        #expect(manager.setSessionSnooze(for: target, until: now + 60, now: now))
        if clears {
            #expect(manager.setSessionSnooze(for: target, until: nil, now: now))
        }
        await bridge.completeActivation(target.id)
        let outcome = await task.value

        if policyKind == .explicit {
            guard case .activated = outcome else {
                Issue.record("Explicit activation should survive snoozing")
                return
            }
            #expect(await bridge.recordedHighlightCalls() == [target.id])
        } else {
            guard case .unavailable = outcome else {
                Issue.record("Snoozing should invalidate activation")
                return
            }
            #expect(await bridge.recordedHighlightCalls().isEmpty)
        }
        #expect(manager.activationTarget == nil)
        #expect(await bridge.recordedActivationCalls() == [target.id])
    }

    @Test(arguments: [true, false])
    func queuedNotificationOrUndoCannotOutliveSnoozeRoundTrip(notification: Bool) async throws {
        let manager = TestFixtures.isolatedSessionManager()
        let blocker = makeSession("blocker", state: .working)
        let source = makeSession("source")
        let target = makeSession("target", state: notification ? .idle : .working)
        manager.testSetSessions([blocker, source, target])
        let bridge = SessionActivatorMockBridge(behaviors: [blocker.id: .suspends])
        let registry = TerminalBridgeRegistry()
        await registry.register(bridge, for: .iterm2)
        let activator = SessionActivator(sessionManager: manager, registry: registry, presentBeacon: { _, _, _, _ in })
        let policy: SessionActivationPolicy = if notification {
            try .notification(#require(manager.makeNotificationTarget(sessionID: target.id)))
        } else {
            .cycleUndo(source: source.snoozeNavigationContext)
        }
        let blocking = Task { await activator.activate(session: blocker, trigger: .guiSelect, policy: .explicit) }
        await bridge.waitUntilActivationStarts(blocker.id)
        let queued = Task {
            await activator.activate(
                session: target, trigger: .hotkey, policy: policy, presentation: .failureOnly
            )
        }
        for _ in 0 ..< 1000 where activator.queuedActivationCount == 0 { await Task.yield() }
        #expect(activator.queuedActivationCount == 1)
        let edited = notification ? target : source
        let now = Date()
        #expect(manager.setSessionSnooze(for: edited, until: now + 60, now: now))
        #expect(manager.setSessionSnooze(for: edited, until: nil, now: now))
        await bridge.completeActivation(blocker.id)
        _ = await blocking.value
        guard case .unavailable = await queued.value else {
            Issue.record("Queued activation survived snooze")
            return
        }
        #expect(await bridge.recordedActivationCalls() == [blocker.id])
    }

    @Test(arguments: [false, true])
    func cycleUndoDoesNotRetryAfterSourceSnooze(sharedTerminal: Bool) async throws {
        let restore = preserveDefaults(AppStorageKeys.queueOrderMode, AppStorageKeys.autoAdvanceOnBusy,
                                       AppStorageKeys.highlightOnHotkey)
        defer { restore() }
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(false, forKey: AppStorageKeys.autoAdvanceOnBusy)
        UserDefaults.standard.set(true, forKey: AppStorageKeys.highlightOnHotkey)
        let manager = TestFixtures.isolatedSessionManager()
        let origin = makeSession("origin")
        var source = makeSession("source")
        if sharedTerminal { source.tmuxPane = "%1" }
        var alias = makeSession("source", agentSessionID: "alias")
        alias.tmuxPane = "%2"
        manager.testSetSessions(sharedTerminal ? [origin, source, alias] : [origin, source])
        manager.testSetFocusedSessionID(origin.id)
        let now = Date()
        #expect(manager.cycleForward(now: now)?.id == source.id)
        if sharedTerminal {
            manager.testUpdateSessionState(sessionID: source.id, state: .working, allowsAutomation: false)
            manager.testSetFocusedSessionID(source.terminalFocusID)
            #expect(manager.resolvedFocusedSession?.id == alias.id)
        }

        let bridge = SessionActivatorMockBridge(behaviors: [origin.id: .suspendsOnce])
        let registry = TerminalBridgeRegistry()
        await registry.register(bridge, for: .iterm2)
        let activator = SessionActivator(sessionManager: manager, registry: registry, presentBeacon: { _, _, _, _ in })
        let hotkeys = HotkeyManager(sessionManager: manager, activator: activator, now: { now + 1 })
        let task = Task { await hotkeys.handleCycleBackward(wasTerminalFrontmost: true) }
        await bridge.waitUntilActivationStarts(origin.id)
        #expect(manager.setSessionSnooze(for: source, until: now + 60, now: now + 1))
        if sharedTerminal {
            #expect(manager.setSessionSnooze(for: source, until: nil, now: now + 2))
        }
        await bridge.completeActivation(origin.id)
        await task.value
        #expect(await bridge.recordedActivationCalls() == [origin.id])
        #expect(await bridge.recordedHighlightCalls().isEmpty)
    }

    @Test(arguments: [false, true])
    func ordinaryCycleSourceRemovalPreservesCompletionUnlessSnoozed(snoozes: Bool) async throws {
        let restore = preserveDefaults(AppStorageKeys.queueOrderMode, AppStorageKeys.highlightOnHotkey)
        defer { restore() }
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(true, forKey: AppStorageKeys.highlightOnHotkey)
        let manager = TestFixtures.isolatedSessionManager()
        let source = makeSession("source")
        let target = makeSession("target")
        manager.testSetSessions([source, target])
        manager.testSetFocusedSessionID(source.id)
        let bridge = SessionActivatorMockBridge(behaviors: [target.id: .suspendsOnce])
        let registry = TerminalBridgeRegistry()
        await registry.register(bridge, for: .iterm2)
        let activator = SessionActivator(sessionManager: manager, registry: registry, presentBeacon: { _, _, _, _ in })
        let hotkeys = HotkeyManager(sessionManager: manager, activator: activator)
        let task = Task { await hotkeys.handleCycleForward(wasTerminalFrontmost: true) }
        await bridge.waitUntilActivationStarts(target.id)
        if snoozes {
            let now = Date()
            #expect(manager.setSessionSnooze(for: source, until: now + 60, now: now))
        }
        manager.removeSession(sessionID: source.id)
        await bridge.completeActivation(target.id)
        await task.value
        #expect(await bridge.recordedHighlightCalls() == (snoozes ? [] : [target.id]))
    }

    @Test func ordinaryCycleCompletesWhenReplacementSourceIsSnoozed() async {
        let restore = preserveDefaults(AppStorageKeys.queueOrderMode, AppStorageKeys.highlightOnHotkey)
        defer { restore() }
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(true, forKey: AppStorageKeys.highlightOnHotkey)
        let manager = TestFixtures.isolatedSessionManager()
        let source = makeSession("source")
        let target = makeSession("target")
        manager.testSetSessions([source, target])
        manager.testSetFocusedSessionID(source.id)
        let bridge = SessionActivatorMockBridge(behaviors: [target.id: .suspendsOnce])
        let registry = TerminalBridgeRegistry()
        await registry.register(bridge, for: .iterm2)
        let activator = SessionActivator(sessionManager: manager, registry: registry, presentBeacon: { _, _, _, _ in })
        let hotkeys = HotkeyManager(sessionManager: manager, activator: activator)
        let task = Task { await hotkeys.handleCycleForward(wasTerminalFrontmost: true) }
        await bridge.waitUntilActivationStarts(target.id)
        let now = Date()
        #expect(manager.addOrUpdateSession(
            agentSessionID: "replacement",
            terminalSessionID: source.terminalSessionID,
            projectPath: source.projectPath,
            state: .idle,
            event: "SessionStart",
            now: now
        ))
        if let replacement = manager.sessions.first(where: { $0.id == source.id }) {
            #expect(replacement.agentSessionID == "replacement")
            #expect(manager.setSessionSnooze(for: replacement, until: now + 60, now: now))
        } else {
            Issue.record("Expected replacement source")
        }
        await bridge.completeActivation(target.id)
        await task.value
        #expect(await bridge.recordedHighlightCalls() == [target.id])
    }

    @Test func activate_success_returnsActivatedAndClearsGuard() async {
        let manager = SessionManager()
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge()
        await registry.register(bridge, for: .iterm2)
        let session = makeSession("s1")
        manager.testSetSessions([session])
        let activator = SessionActivator(
            sessionManager: manager,
            registry: registry,
            presentBeacon: { _, _, _, _ in }
        )

        let outcome = await activator.activate(session: session, trigger: .guiSelect, policy: .explicit)

        guard case let .activated(activated) = outcome else {
            Issue.record("Expected activation to succeed")
            return
        }
        #expect(activated.id == "s1")
        #expect(manager.activationTarget == nil)
        #expect(await bridge.recordedActivationCalls() == ["s1"])
    }

    @Test func activate_failure_clearsGuardAndForcesFailureBeacon() async {
        let manager = SessionManager()
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge(behaviors: ["s1": .fails])
        await registry.register(bridge, for: .iterm2)
        let session = makeSession("s1")
        manager.testSetSessions([session])
        var beacons: [PresentedActivationBeacon] = []
        let activator = SessionActivator(
            sessionManager: manager,
            registry: registry,
            presentBeacon: { beacons.append(.init(title: $0, note: $1, metadata: $2, force: $3)) }
        )

        let outcome = await activator.activate(session: session, trigger: .guiSelect, policy: .explicit)

        guard case .failed = outcome else {
            Issue.record("Expected activation to fail")
            return
        }
        #expect(manager.activationTarget == nil)
        #expect(beacons == [.init(title: "Activation Failed", note: nil, metadata: nil, force: true)])
    }

    @Test func activateFirstAvailable_skipsStaleSessionAndPresentsSuccessfulTarget() async {
        let manager = SessionManager()
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge(behaviors: ["stale": .sessionNotFound])
        await registry.register(bridge, for: .iterm2)
        let stale = makeSession("stale")
        let live = makeSession("live")
        manager.testSetSessions([stale, live])
        var candidates = [stale, live]
        var beacons: [PresentedActivationBeacon] = []
        let activator = SessionActivator(
            sessionManager: manager,
            registry: registry,
            presentBeacon: { beacons.append(.init(title: $0, note: $1, metadata: $2, force: $3)) }
        )

        let outcome = await activator.activateFirstAvailable(
            trigger: .hotkey,
            presentation: .cycle,
            nextSession: { candidates.isEmpty ? nil : candidates.removeFirst() }
        )

        guard case let .activated(activated) = outcome else {
            Issue.record("Expected a live session to activate")
            return
        }
        let rawTitleMode = UserDefaults.standard.string(forKey: AppStorageKeys.sessionTitleMode) ?? ""
        let titleMode = SessionTitleMode(rawValue: rawTitleMode) ?? .default
        let expectedTitle = manager.disambiguatedDisplayName(for: live, titleMode: titleMode)
        #expect(activated.id == "live")
        #expect(manager.sessions.map(\.id) == ["live"])
        #expect(await bridge.recordedActivationCalls() == ["stale", "live"])
        #expect(beacons == [.init(title: expectedTitle, note: nil, metadata: nil, force: false)])
    }

    @Test func activate_successfulCycleForwardsNoteAndMetadata() async {
        let manager = SessionManager()
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge()
        await registry.register(bridge, for: .iterm2)
        var target = makeSession("target")
        target.note = "Review parser edge cases"
        let other = Session(
            agentSessionID: "other",
            terminalSessionID: "other",
            terminalType: .kitty,
            agent: "codex",
            projectPath: "/test/other",
            state: .idle,
            startedAt: Date()
        )
        manager.testSetSessions([target, other])
        var beacons: [PresentedActivationBeacon] = []
        let activator = SessionActivator(
            sessionManager: manager,
            registry: registry,
            presentBeacon: {
                beacons.append(.init(title: $0, note: $1, metadata: $2, force: $3))
            }
        )

        _ = await activator.activate(session: target, trigger: .hotkey, policy: .cycleEligible, presentation: .cycle)

        #expect(beacons.count == 1)
        #expect(beacons[0].note == "Review parser edge cases")
        #expect(beacons[0].metadata == "iTerm2 · Claude Code")
        #expect(beacons[0].force == false)
    }

    @Test func activateFirstAvailable_singleCyclableSession_presentsOnlySessionBeacon() async {
        let manager = SessionManager()
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge()
        await registry.register(bridge, for: .iterm2)
        var session = makeSession("s1")
        session.note = "Keep the parser context"
        manager.testSetSessions([session])
        var candidates = [session]
        var beacons: [PresentedActivationBeacon] = []
        let activator = SessionActivator(
            sessionManager: manager,
            registry: registry,
            presentBeacon: { beacons.append(.init(title: $0, note: $1, metadata: $2, force: $3)) }
        )

        let outcome = await activator.activateFirstAvailable(
            trigger: .hotkey,
            presentation: .onlySessionCycle,
            nextSession: { candidates.isEmpty ? nil : candidates.removeFirst() }
        )

        guard case let .activated(activated) = outcome else {
            Issue.record("Expected the single cyclable session to activate")
            return
        }
        let rawTitleMode = UserDefaults.standard.string(forKey: AppStorageKeys.sessionTitleMode) ?? ""
        let titleMode = SessionTitleMode(rawValue: rawTitleMode) ?? .default
        let expectedSubtitle = manager.disambiguatedDisplayName(for: session, titleMode: titleMode)
        #expect(activated.id == "s1")
        #expect(await bridge.recordedActivationCalls() == ["s1"])
        #expect(beacons == [
            .init(
                title: "Only 1 Session",
                note: "Keep the parser context",
                metadata: expectedSubtitle,
                force: false
            )
        ])
    }

    @Test func activate_singleCyclable_usesOnlySessionPresentation() async {
        let manager = SessionManager()
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge()
        await registry.register(bridge, for: .iterm2)
        let session = makeSession("s1")
        manager.testSetSessions([session])
        var beacons: [PresentedActivationBeacon] = []
        let activator = SessionActivator(
            sessionManager: manager,
            registry: registry,
            presentBeacon: { beacons.append(.init(title: $0, note: $1, metadata: $2, force: $3)) }
        )

        let outcome = await activator.activate(
            session: session,
            trigger: .hotkey,
            policy: .cycleEligible,
            presentation: .onlySessionCycle
        )

        guard case let .activated(activated) = outcome else {
            Issue.record("Expected the single cyclable session to activate")
            return
        }
        let rawTitleMode = UserDefaults.standard.string(forKey: AppStorageKeys.sessionTitleMode) ?? ""
        let titleMode = SessionTitleMode(rawValue: rawTitleMode) ?? .default
        let expectedSubtitle = manager.disambiguatedDisplayName(for: session, titleMode: titleMode)
        #expect(activated.id == "s1")
        #expect(beacons == [
            .init(title: "Only 1 Session", note: nil, metadata: expectedSubtitle, force: false)
        ])
    }

    @Test func forCyclableCount_singleSessionFocused_usesOnlySessionPresentation() {
        #expect(SessionActivationPresentation.forCyclableCount(1, returnsToFocusedSession: true) == .onlySessionCycle)
    }

    @Test func forCyclableCount_singleSessionNotFocused_usesCyclePresentation() {
        #expect(SessionActivationPresentation.forCyclableCount(1, returnsToFocusedSession: false) == .cycle)
    }

    @Test func forCyclableCount_multipleSessions_usesCyclePresentation() {
        #expect(SessionActivationPresentation.forCyclableCount(2, returnsToFocusedSession: true) == .cycle)
        #expect(SessionActivationPresentation.forCyclableCount(2, returnsToFocusedSession: false) == .cycle)
    }

    @Test func forCyclableCount_noSessions_usesCyclePresentation() {
        #expect(SessionActivationPresentation.forCyclableCount(0, returnsToFocusedSession: true) == .cycle)
        #expect(SessionActivationPresentation.forCyclableCount(0, returnsToFocusedSession: false) == .cycle)
    }

    @Test func activate_staleNotificationTarget_presentsNoNotification() async {
        let manager = SessionManager()
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge(behaviors: ["stale": .sessionNotFound])
        await registry.register(bridge, for: .iterm2)
        let session = makeSession("stale")
        manager.testSetSessions([session])
        var beacons: [PresentedActivationBeacon] = []
        let activator = SessionActivator(
            sessionManager: manager,
            registry: registry,
            presentBeacon: { beacons.append(.init(title: $0, note: $1, metadata: $2, force: $3)) }
        )

        let outcome = await activator.activate(
            session: session,
            trigger: .hotkey,
            policy: .notification(manager.makeNotificationTarget(sessionID: session.id)!),
            presentation: .notificationJump
        )

        guard case .unavailable = outcome else {
            Issue.record("Expected the stale target to be unavailable")
            return
        }
        #expect(beacons == [.init(title: "No Notification", note: nil, metadata: nil, force: false)])
    }

    @Test func activate_guardSuppressesIntermediateFocusWhileBridgeIsSuspended() async {
        let manager = SessionManager()
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge(behaviors: ["s1": .suspends])
        await registry.register(bridge, for: .iterm2)
        let initial = makeSession("initial")
        let target = makeSession("s1")
        let intermediate = makeSession("intermediate")
        manager.testSetSessions([initial, target, intermediate])
        manager.updateFocusedSession(terminalSessionID: initial.id)
        let activator = SessionActivator(
            sessionManager: manager,
            registry: registry,
            presentBeacon: { _, _, _, _ in }
        )

        let task = Task {
            await activator.activate(session: target, trigger: .guiSelect, policy: .explicit)
        }
        await bridge.waitUntilActivationStarts(target.id)

        #expect(manager.activationTarget == target.id)

        manager.updateFocusedSession(terminalSessionID: intermediate.id)

        #expect(manager.focusedSessionID == initial.id)
        #expect(manager.activationTarget == target.id)

        await bridge.completeActivation(target.id)
        _ = await task.value

        #expect(manager.activationTarget == nil)
    }

    @Test func activate_serializesOverlappingRequestsAndPresentsInRequestOrder() async {
        let manager = SessionManager()
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge(behaviors: ["s1": .suspends, "s2": .suspends])
        await registry.register(bridge, for: .iterm2)
        let firstSession = makeSession("s1")
        let secondSession = makeSession("s2")
        manager.testSetSessions([firstSession, secondSession])
        var beacons: [PresentedActivationBeacon] = []
        let activator = SessionActivator(
            sessionManager: manager,
            registry: registry,
            presentBeacon: { beacons.append(.init(title: $0, note: $1, metadata: $2, force: $3)) }
        )

        let firstTask = Task {
            await activator.activate(
                session: firstSession,
                trigger: .hotkey,
                policy: .cycleEligible,
                presentation: .cycle
            )
        }
        await bridge.waitUntilActivationStarts(firstSession.id)

        let secondTask = Task {
            await activator.activate(
                session: secondSession,
                trigger: .hotkey,
                policy: .cycleEligible,
                presentation: .cycle
            )
        }
        await Task.yield()

        #expect(await bridge.recordedActivationCalls() == [firstSession.id])

        await bridge.completeActivation(firstSession.id)
        await bridge.waitUntilActivationStarts(secondSession.id)

        #expect(manager.activationTarget == secondSession.id)
        #expect(beacons.count == 1)

        await bridge.completeActivation(secondSession.id)
        _ = await firstTask.value
        _ = await secondTask.value

        #expect(await bridge.recordedActivationCalls() == [firstSession.id, secondSession.id])
        #expect(beacons.count == 2)
        #expect(manager.activationTarget == nil)
    }

    @Test func activateFirstAvailable_allStale_presentsAllAtWork() async {
        let manager = SessionManager()
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge(
            behaviors: ["stale-1": .sessionNotFound, "stale-2": .sessionNotFound]
        )
        await registry.register(bridge, for: .iterm2)
        let first = makeSession("stale-1")
        let second = makeSession("stale-2")
        manager.testSetSessions([first, second])
        var candidates = [first, second]
        var beacons: [PresentedActivationBeacon] = []
        let activator = SessionActivator(
            sessionManager: manager,
            registry: registry,
            presentBeacon: { beacons.append(.init(title: $0, note: $1, metadata: $2, force: $3)) }
        )

        let outcome = await activator.activateFirstAvailable(
            trigger: .hotkey,
            presentation: .cycle,
            nextSession: { candidates.isEmpty ? nil : candidates.removeFirst() }
        )

        guard case .unavailable = outcome else {
            Issue.record("Expected all stale candidates to be unavailable")
            return
        }
        #expect(await bridge.recordedActivationCalls() == [first.id, second.id])
        #expect(beacons == [.init(title: "All At Work", note: nil, metadata: nil, force: false)])
    }

    @Test func activateFirstAvailable_failureOnlyExhaustion_presentsNothing() async {
        let manager = SessionManager()
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge(behaviors: ["stale": .sessionNotFound])
        await registry.register(bridge, for: .iterm2)
        let session = makeSession("stale")
        manager.testSetSessions([session])
        var candidates = [session]
        var beacons: [PresentedActivationBeacon] = []
        let activator = SessionActivator(
            sessionManager: manager,
            registry: registry,
            presentBeacon: { beacons.append(.init(title: $0, note: $1, metadata: $2, force: $3)) }
        )

        let outcome = await activator.activateFirstAvailable(
            trigger: .hotkey,
            presentation: .failureOnly,
            nextSession: { candidates.isEmpty ? nil : candidates.removeFirst() }
        )

        guard case .unavailable = outcome else {
            Issue.record("Expected the stale candidate to be unavailable")
            return
        }
        #expect(beacons.isEmpty)
    }

    @Test func activateFirstAvailable_genericFailureStopsRetry() async {
        let manager = SessionManager()
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge(behaviors: ["failed": .fails])
        await registry.register(bridge, for: .iterm2)
        let failed = makeSession("failed")
        let untried = makeSession("untried")
        manager.testSetSessions([failed, untried])
        var candidates = [failed, untried]
        var beacons: [PresentedActivationBeacon] = []
        let activator = SessionActivator(
            sessionManager: manager,
            registry: registry,
            presentBeacon: { beacons.append(.init(title: $0, note: $1, metadata: $2, force: $3)) }
        )

        let outcome = await activator.activateFirstAvailable(
            trigger: .hotkey,
            presentation: .failureOnly,
            nextSession: { candidates.isEmpty ? nil : candidates.removeFirst() }
        )

        guard case .failed = outcome else {
            Issue.record("Expected activation to fail")
            return
        }
        #expect(await bridge.recordedActivationCalls() == [failed.id])
        #expect(candidates.map(\.id) == [untried.id])
        #expect(beacons == [.init(title: "Activation Failed", note: nil, metadata: nil, force: true)])
    }
}
