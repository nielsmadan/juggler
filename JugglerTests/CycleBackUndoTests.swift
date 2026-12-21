import Foundation
@testable import Juggler
import Testing

@Suite(.serialized)
@MainActor
struct CycleBackUndoTests {
    private func makeManager() -> SessionManager {
        let manager = TestFixtures.isolatedSessionManager()
        manager.testSetSessions([makeSession("A"), makeSession("B"), makeSession("C")])
        manager.isTerminalAppActive = true
        manager.testSetFocusedSessionID("A")
        return manager
    }

    private func forwardToB(_ manager: SessionManager, at t: Date) {
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: AppStorageKeys.queueOrderMode)
        #expect(manager.cycleForward(now: t)?.id == "B")
        manager.testUpdateSessionState(sessionID: "A", state: .working, allowsAutomation: false)
    }

    @Test func undoWithinWindowReturnsToTheBusyOrigin() throws {
        let restore = preserveDefaults(AppStorageKeys.queueOrderMode)
        defer { restore() }
        let manager = makeManager()
        let t = Date()
        forwardToB(manager, at: t)

        let step = try #require(manager.cycleBackUndoStep(now: t + 2))
        #expect(step.origin.id == "A")
        #expect(step.source.id == "B")
        #expect(step.origin.state == .working)
        #expect(manager.focusedSessionID == "A")
        #expect(manager.cycleBackUndoStep(now: t + 2) == nil)
    }

    @Test func undoReturnsToAnOriginWhoseConversationIdentityArrivesAfterCycling() throws {
        let restore = preserveDefaults(AppStorageKeys.queueOrderMode, AppStorageKeys.autoAdvanceOnBusy)
        defer { restore() }
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(false, forKey: AppStorageKeys.autoAdvanceOnBusy)
        let manager = TestFixtures.isolatedSessionManager()
        let provisional = makeSession("A", agentSessionID: "")
        let target = makeSession("B")
        manager.testSetSessions([provisional, target])
        manager.testSetFocusedSessionID(provisional.id)
        let now = Date()
        #expect(manager.cycleForward(now: now)?.scriptID == target.scriptID)
        manager.addOrUpdateSession(agentSessionID: "identified", terminalSessionID: "A", projectPath: "/test",
                                   state: .working, event: "SessionStart")
        let identified = try #require(manager.sessions.first { $0.agentSessionID == "identified" })
        let step = try #require(manager.cycleBackUndoStep(now: now + 1))
        #expect(step.origin.scriptID == identified.scriptID)
        #expect(step.source.scriptID == target.scriptID)
    }

    @Test func undoOutsideTheWindowDoesNothing() {
        let restore = preserveDefaults(AppStorageKeys.queueOrderMode)
        defer { restore() }
        let manager = makeManager()
        let t = Date()
        forwardToB(manager, at: t)

        #expect(manager.cycleBackUndoStep(now: t + 6) == nil)
        #expect(manager.focusedSessionID == "B")
    }

    @Test func undoIgnoresFocusThatMovedElsewhere() {
        let restore = preserveDefaults(AppStorageKeys.queueOrderMode)
        defer { restore() }
        let manager = makeManager()
        let t = Date()
        forwardToB(manager, at: t)
        manager.updateFocusedSession(terminalSessionID: "C")

        #expect(manager.cycleBackUndoStep(now: t + 2) == nil)
    }

    @Test func undoSkipsAHiddenOrigin() {
        let restore = preserveDefaults(AppStorageKeys.queueOrderMode)
        defer { restore() }
        let manager = makeManager()
        let t = Date()
        forwardToB(manager, at: t)
        manager.setSessionHidden(sessionID: "A", isHidden: true)

        #expect(manager.cycleBackUndoStep(now: t + 2) == nil)
    }

    @Test func undoSkipsABackburneredOrigin() {
        let restore = preserveDefaults(AppStorageKeys.queueOrderMode)
        defer { restore() }
        let manager = makeManager()
        let t = Date()
        forwardToB(manager, at: t)
        manager.backburnerSession(terminalSessionID: "A")

        #expect(manager.cycleBackUndoStep(now: t + 2) == nil)
    }

    @Test(arguments: ["A", "B"])
    func snoozeAndClearInvalidateUndoEvenAfterReentry(id: String) throws {
        let restore = preserveDefaults(AppStorageKeys.queueOrderMode)
        defer { restore() }
        let manager = makeManager()
        let time = Date()
        forwardToB(manager, at: time)
        let session = try #require(manager.sessions.first { $0.id == id })
        #expect(manager.setSessionSnooze(for: session, until: time + 60, now: time))
        #expect(manager.setSessionSnooze(for: session, until: nil, now: time + 1))
        #expect(manager.cycleBackUndoStep(now: time + 2) == nil)
        #expect(manager.focusedSessionID == "B")
    }

    @Test func normalBackwardCycleConsumesTheUndo() {
        let restore = preserveDefaults(AppStorageKeys.queueOrderMode)
        defer { restore() }
        let manager = makeManager()
        let t = Date()
        forwardToB(manager, at: t)

        manager.cycleBackward()

        #expect(manager.cycleBackUndoStep(now: t + 2) == nil)
    }
}
