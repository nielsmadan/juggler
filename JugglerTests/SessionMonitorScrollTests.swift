import Foundation
@testable import Juggler
import Testing

@Suite(.serialized)
@MainActor
struct SessionMonitorScrollTests {
    private let fixedTime = Date(timeIntervalSince1970: 100)

    @Test func paneFocusRequestsAnotherRevealOfTheSameRow() throws {
        let manager = TestFixtures.isolatedSessionManager()
        let pane = makeSession("w1t0p0:pane")
        manager.testSetSessions([pane])
        manager.isTerminalAppActive = true
        manager.frontmostTerminalTypeProvider = { .iterm2 }

        manager.updateFocusedSession(terminalSessionID: "pane", focusTerminalType: .iterm2)
        let first = try #require(manager.monitorReveal)
        manager.updateFocusedSession(terminalSessionID: "pane", focusTerminalType: .iterm2)
        let second = try #require(manager.monitorReveal)

        #expect(manager.focusedSessionID == pane.terminalSessionID)
        #expect(first.scriptID == pane.scriptID)
        #expect(second.scriptID == pane.scriptID)
        #expect(second.source == .terminalFocus)
        #expect(second != first)
    }

    @Test func liveKittyFocusCanRevealAnAllHiddenListBeforeAppActivationArrives() throws {
        let manager = TestFixtures.isolatedSessionManager()
        var pane = makePane("42", terminal: .kitty)
        pane.disposition.isHidden = true
        manager.testSetSessions([pane])
        manager.frontmostTerminalTypeProvider = { .kitty }
        #expect(manager.listEmptyState == .allHidden)

        manager.updateFocusedSession(terminalSessionID: pane.terminalSessionID, focusTerminalType: .kitty)
        let reveal = try #require(manager.monitorReveal)

        #expect(manager.listedSessions.map(\.id) == [pane.id])
        #expect(manager.session(for: reveal)?.id == pane.id)
    }

    @Test func kittyAppReconciliationDoesNotRequestAPaneReveal() {
        let manager = TestFixtures.isolatedSessionManager()
        let pane = makePane("42", terminal: .kitty)
        manager.testSetSessions([pane])
        manager.isTerminalAppActive = true
        manager.frontmostTerminalTypeProvider = { .kitty }

        manager.testReconcileFocusForTerminal(bundleID: TerminalType.kitty.bundleIdentifier)

        #expect(manager.focusedSessionID == pane.id)
        #expect(manager.monitorReveal == nil)
    }

    @Test func hidingTheFocusedPaneSuppressesTheQueuedRevealUntilFocusLeavesAndReturns() throws {
        let manager = TestFixtures.isolatedSessionManager()
        let pane = makePane("42", terminal: .kitty)
        manager.testSetSessions([pane])
        manager.frontmostTerminalTypeProvider = { .kitty }
        manager.updateFocusedSession(terminalSessionID: pane.terminalSessionID, focusTerminalType: .kitty)
        let first = try #require(manager.monitorReveal)

        manager.setSessionHidden(sessionID: pane.id, isHidden: true)
        manager.updateFocusedSession(terminalSessionID: pane.terminalSessionID, focusTerminalType: .kitty)
        #expect(manager.listEmptyState == .allHidden)
        #expect(manager.session(for: first) == nil)

        manager.updateFocusedSession(terminalSessionID: "untracked", focusTerminalType: .kitty)
        manager.updateFocusedSession(terminalSessionID: pane.terminalSessionID, focusTerminalType: .kitty)
        let next = try #require(manager.monitorReveal)
        #expect(manager.session(for: next)?.id == pane.id)
    }

    @Test func pendingFocusRevealDoesNotFollowFocusAwayOrRevealAReplacementConversation() throws {
        let manager = TestFixtures.isolatedSessionManager()
        let pane = makeSession("pane")
        manager.testSetSessions([pane])
        manager.frontmostTerminalTypeProvider = { .iterm2 }
        manager.updateFocusedSession(terminalSessionID: pane.id, focusTerminalType: .iterm2)
        let first = try #require(manager.monitorReveal)

        manager.updateFocusedSession(terminalSessionID: "untracked", focusTerminalType: .iterm2)
        #expect(manager.session(for: first) == nil)

        manager.updateFocusedSession(terminalSessionID: pane.id, focusTerminalType: .iterm2)
        let second = try #require(manager.monitorReveal)
        var replacement = pane
        replacement.replaceAgentSessionIdentity(with: .init(agent: pane.agent, agentSessionID: "other-conversation"))
        manager.testSetSessions([replacement])
        #expect(manager.session(for: second) == nil)
    }

    @Test func cyclingToTheSameRowRequestsAnotherReveal() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        let pane = makeSession("pane")
        manager.testSetSessions([pane])
        let hotkeys = await makeHotkeys(for: manager, bridge: SessionActivatorMockBridge())

        await hotkeys.handleCycleForward(wasTerminalFrontmost: true)
        let first = try #require(manager.monitorReveal)
        await hotkeys.handleCycleForward(wasTerminalFrontmost: false)
        let second = try #require(manager.monitorReveal)

        #expect(first.scriptID == pane.scriptID)
        #expect(second.scriptID == pane.scriptID)
        #expect(second.source == .cycle)
        #expect(second != first)
    }

    @Test func ordinaryBackwardCycleRevealsThePreviousSession() async {
        let manager = TestFixtures.isolatedSessionManager()
        let first = makeSession("first")
        let second = makeSession("second")
        manager.testSetSessions([first, second])
        manager.testSetFocusedSessionID(second.id)
        let bridge = SessionActivatorMockBridge()
        let hotkeys = await makeHotkeys(for: manager, bridge: bridge)

        await hotkeys.handleCycleBackward(wasTerminalFrontmost: true)

        #expect(await bridge.recordedActivationCalls() == [first.id])
        #expect(manager.monitorReveal?.scriptID == first.scriptID)
    }

    @Test func cyclingBackToTheForwardOriginRevealsItEvenIfItIsNowWorking() async {
        let manager = TestFixtures.isolatedSessionManager()
        let origin = makeSession("origin")
        let other = makeSession("other")
        manager.testSetSessions([origin, other])
        manager.testSetFocusedSessionID(origin.id)
        let bridge = SessionActivatorMockBridge()
        let hotkeys = await makeHotkeys(for: manager, bridge: bridge)
        await hotkeys.handleCycleForward(wasTerminalFrontmost: true)
        manager.testUpdateSessionState(sessionID: origin.id, state: .working, allowsAutomation: false)

        await hotkeys.handleCycleBackward(wasTerminalFrontmost: true)

        #expect(await bridge.recordedActivationCalls() == [other.id, origin.id])
        #expect(manager.monitorReveal?.scriptID == origin.scriptID)
    }

    @Test func queuedUndoRevealsTheActivatedOriginWithoutAFocusEventFromItsTerminal() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        let origin = makePane("1", terminal: .wezterm)
        let target = makeSession("target")
        manager.testSetSessions([origin, target])
        manager.testSetFocusedSessionID(origin.id)
        manager.frontmostTerminalTypeProvider = { .iterm2 }
        let iterm = SessionActivatorMockBridge(behaviors: [target.id: .suspends])
        let wezterm = SessionActivatorMockBridge()
        let registry = TerminalBridgeRegistry()
        await registry.register(iterm, for: .iterm2)
        await registry.register(wezterm, for: .wezterm)
        let activator = SessionActivator(sessionManager: manager, registry: registry, presentBeacon: { _, _, _, _ in })
        let hotkeys = HotkeyManager(
            sessionManager: manager,
            activator: activator,
            now: { fixedTime },
            showBeacon: { _ in }
        )

        let forward = Task { await hotkeys.handleCycleForward(wasTerminalFrontmost: true) }
        guard await waitForBridgeCall(target.id, on: iterm) else {
            forward.cancel()
            await forward.value
            Issue.record("Forward cycle did not reach the iTerm2 bridge")
            return
        }
        let backward = Task { await hotkeys.handleCycleBackward(wasTerminalFrontmost: true) }
        for _ in 0 ..< 1000 {
            if activator.queuedActivationCount == 1 { break }
            await Task.yield()
        }
        #expect(activator.queuedActivationCount == 1)
        #expect(manager.focusedSessionID == origin.id)

        manager.updateFocusedSession(terminalSessionID: target.id, focusTerminalType: .iterm2)
        #expect(manager.focusedSessionID == target.id)
        #expect(manager.isFocusFromCycle)
        #expect(manager.monitorReveal == nil)
        await iterm.completeActivation(target.id)
        await forward.value
        await backward.value

        let reveal = try #require(manager.monitorReveal)
        #expect(await wezterm.recordedActivationCalls() == [origin.terminalSessionID])
        #expect(reveal.source == .cycle)
        #expect(manager.session(for: reveal)?.id == origin.id)

        manager.frontmostTerminalTypeProvider = { .wezterm }
        manager.updateFocusedSession(terminalSessionID: target.id, focusTerminalType: .iterm2)
        #expect(manager.session(for: reveal)?.id == origin.id)
    }

    @Test func ordinaryActivationAcknowledgementCanSyncSelectionAfterCycling() async {
        let manager = TestFixtures.isolatedSessionManager()
        let clicked = makeSession("clicked")
        let cycleTarget = makeSession("cycle-target")
        manager.testSetSessions([clicked, cycleTarget])
        manager.testSetFocusedSessionID(clicked.id)
        manager.frontmostTerminalTypeProvider = { .iterm2 }
        let bridge = SessionActivatorMockBridge(behaviors: [clicked.id: .suspends])
        let registry = TerminalBridgeRegistry()
        await registry.register(bridge, for: .iterm2)
        let activator = SessionActivator(sessionManager: manager, registry: registry, presentBeacon: { _, _, _, _ in })
        let hotkeys = HotkeyManager(
            sessionManager: manager, activator: activator, now: { fixedTime }, showBeacon: { _ in }
        )

        await hotkeys.handleCycleForward(wasTerminalFrontmost: true)
        #expect(manager.monitorReveal?.scriptID == cycleTarget.scriptID)
        let click = Task { await activator.activate(session: clicked, trigger: .guiSelect, policy: .explicit) }
        guard await waitForBridgeCall(clicked.id, on: bridge) else {
            click.cancel()
            _ = await click.value
            Issue.record("Row click did not reach the iTerm2 bridge")
            return
        }

        manager.updateFocusedSession(terminalSessionID: clicked.id, focusTerminalType: .iterm2)
        #expect(manager.focusedSessionID == clicked.id)
        #expect(!manager.isFocusFromCycle)
        await bridge.completeActivation(clicked.id)
        _ = await click.value
    }

    @Test func cycleRetryRevealsTheSessionThatActivated() async {
        let manager = TestFixtures.isolatedSessionManager()
        let stale = makeSession("stale")
        let live = makeSession("live")
        manager.testSetSessions([stale, live])
        let bridge = SessionActivatorMockBridge(behaviors: [stale.id: .sessionNotFound])
        let hotkeys = await makeHotkeys(for: manager, bridge: bridge)

        await hotkeys.handleCycleForward(wasTerminalFrontmost: true)

        #expect(await bridge.recordedActivationCalls() == [stale.id, live.id])
        #expect(manager.monitorReveal?.scriptID == live.scriptID)
    }

    @Test func failedCycleDoesNotRequestAReveal() async {
        let manager = TestFixtures.isolatedSessionManager()
        let pane = makeSession("pane")
        manager.testSetSessions([pane])
        let bridge = SessionActivatorMockBridge(behaviors: [pane.id: .fails])
        let hotkeys = await makeHotkeys(for: manager, bridge: bridge)

        await hotkeys.handleCycleBackward(wasTerminalFrontmost: true)

        #expect(await bridge.recordedActivationCalls() == [pane.id])
        #expect(manager.monitorReveal == nil)
    }

    @Test func newHeadKeepsTheViewportAtTheTopOnlyIfItWasAlreadyThere() {
        let old = SessionMonitorViewport.Head(headerID: "idle", rowID: "old", followsLeadingHeader: true)
        let new = SessionMonitorViewport.Head(headerID: "idle", rowID: "new", followsLeadingHeader: true)
        let atTop = SessionMonitorViewport(head: old, isAtTop: true)
        let scrolledDown = SessionMonitorViewport(head: old, isAtTop: false)

        #expect(atTop.correction(for: new, isScrolling: false) == .keepTop(new))
        #expect(scrolledDown.correction(for: new, isScrolling: false) == nil)
        #expect(atTop.correction(for: new, isScrolling: true) == nil)
        #expect(atTop.correction(for: old, isScrolling: false) == nil)
        #expect(SessionMonitorViewport().correction(for: new, isScrolling: false) == nil)
    }

    @Test func headFollowTargetsTheFirstRowWhenTheLeadingSectionIsEmpty() {
        let idle = SessionMonitorViewport.Head(headerID: "idle", rowID: "pane", followsLeadingHeader: true)
        let working = SessionMonitorViewport.Head(headerID: "working", rowID: "pane", followsLeadingHeader: false)
        let viewport = SessionMonitorViewport(head: idle)

        #expect(idle.targetID == "idle")
        #expect(working.targetID == "pane")
        #expect(viewport.correction(for: working, isScrolling: false) == .keepTop(working))
    }

    @Test func focusRevealOutranksTopCorrectionAndKeepsItsAnimationOnSelectionSync() {
        let top = SessionMonitorScrollRequest.keepTop(.init(headerID: "idle", rowID: "row", followsLeadingHeader: true))
        let focus = SessionMonitorScrollRequest.focus(sessionID: "pane", revealID: UUID())
        let sync = SessionMonitorScrollRequest.selection(sessionID: "pane")
        let next = SessionMonitorScrollRequest.focus(sessionID: "next", revealID: UUID())

        #expect(top.coalesced(replacingPending: focus) == focus)
        #expect(focus.coalesced(replacingPending: top) == focus)
        #expect(sync.coalesced(replacingPending: focus) == focus)
        #expect(next.coalesced(replacingPending: focus) == next)
    }

    private func waitForBridgeCall(_ id: String, on bridge: SessionActivatorMockBridge) async -> Bool {
        for _ in 0 ..< 1000 {
            if await bridge.recordedActivationCalls().contains(id) { return true }
            await Task.yield()
        }
        return false
    }

    private func makeHotkeys(for manager: SessionManager, bridge: SessionActivatorMockBridge) async -> HotkeyManager {
        let registry = TerminalBridgeRegistry()
        await registry.register(bridge, for: .iterm2)
        let activator = SessionActivator(sessionManager: manager, registry: registry, presentBeacon: { _, _, _, _ in })
        return HotkeyManager(sessionManager: manager, activator: activator, now: { fixedTime }, showBeacon: { _ in })
    }

    private func makePane(_ id: String, terminal: TerminalType) -> Session {
        Session(
            agentSessionID: id,
            terminalSessionID: id,
            terminalType: terminal,
            agent: "claude-code",
            projectPath: "/test/\(id)",
            terminalTabName: nil,
            terminalWindowName: nil,
            customName: nil,
            state: .idle,
            startedAt: fixedTime
        )
    }
}
