import Foundation
@testable import Juggler
import Synchronization
import Testing

@Suite(.serialized)
@MainActor
struct SessionScriptingTests {
    private func settings(_ mode: QueueOrderMode, permissionFirst: Bool = false) -> () -> Void {
        let restore = preserveDefaults(AppStorageKeys.queueOrderMode, AppStorageKeys.prioritizePermissionSessions)
        UserDefaults.standard.set(mode.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(permissionFirst, forKey: AppStorageKeys.prioritizePermissionSessions)
        return restore
    }

    @discardableResult
    private func receive(
        _ manager: SessionManager,
        _ pane: String,
        conversation: String? = nil,
        state: SessionState = .idle,
        event: String = "SessionStart",
        turns: Int? = nil
    ) -> Bool {
        manager.addOrUpdateSession(
            agentSessionID: conversation ?? pane, terminalSessionID: pane, projectPath: "/test/\(pane)",
            state: state, event: event, bindingID: pane, detailsChange: .replace(SessionDetails(reportedTurns: turns))
        )
    }

    private func ids(_ panes: [String], in manager: SessionManager) throws -> [UUID] {
        try panes.map { id in
            try #require(manager.sessions.first { $0.id == id }).scriptID
        }
    }

    private struct UnexpectedScriptResponse: Error {}

    @discardableResult
    private func executeSnapshot(_ command: ScriptCommand, in manager: SessionManager) throws -> ScriptSnapshot {
        let response = try manager.execute(command)
        guard case let .snapshot(snapshot) = response else {
            throw UnexpectedScriptResponse()
        }
        return snapshot
    }

    @discardableResult
    private func executeControls(_ command: ScriptCommand, in manager: SessionManager) throws -> ScriptControls {
        let response = try manager.execute(command)
        guard case let .controls(controls) = response else {
            throw UnexpectedScriptResponse()
        }
        return controls
    }

    @discardableResult
    private func order(_ panes: [String], in manager: SessionManager) throws -> ScriptSnapshot {
        try executeSnapshot(.order(ids(panes, in: manager)), in: manager)
    }

    @Test func snapshotEncodesOnlyCuratedFieldsAndResolvesITermLayoutAddresses() throws {
        let restore = settings(.static)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        let localPane = UUID().uuidString
        let boundPane = UUID().uuidString
        var local = makeSession("w1t0p0:\(localPane)", state: .permission)
        local.tmuxPane = "%1"
        local.customName = "Display name"
        local.terminalWindowName = "Window"
        local.terminalTabName = "Tab"
        local.transcriptPath = "/test/private"
        local.note = "Private note"
        local.disposition.isHidden = true
        local.disposition.isPrioritized = true
        var bound = makeSession("w2t0p0:stale")
        bound.remoteHost = "remote"
        bound.tmuxPane = "%1"
        bound.liveHostPaneID = boundPane
        var unbound = makeSession("w2t0p0:stale")
        unbound.remoteHost = "remote"
        unbound.tmuxPane = "%2"
        let bare = makeSession(UUID().uuidString)
        let kitty = makeSession("123", terminalType: .kitty)
        let ghostty = makeSession("ghostty", terminalType: .ghostty)
        let wezterm = makeSession("wezterm", terminalType: .wezterm)
        manager.testSetSessions([local, bound, unbound, bare, kitty, ghostty, wezterm])
        manager.updateFocusedSession(terminalSessionID: local.id)

        let snapshot = try executeSnapshot(.list, in: manager)
        #expect(snapshot.mode == "static")
        #expect(snapshot.sessions.map(\.id) == [
            local.scriptID, bound.scriptID, unbound.scriptID, bare.scriptID, kitty.scriptID,
            ghostty.scriptID, wezterm.scriptID
        ])
        #expect(snapshot.sessions.map(\.layoutPaneID) == [
            localPane,
            boundPane,
            nil,
            bare.terminalSessionID,
            nil,
            nil,
            nil
        ])
        #expect(snapshot.sessions[0].terminalSessionID == local.terminalSessionID)
        #expect(snapshot.sessions[0].state == "permission")
        #expect(snapshot.sessions[0].agent == "claude-code")
        #expect(snapshot.sessions[0].terminalType == "iterm2")
        #expect(snapshot.sessions.map(\.tmuxPane) == ["%1", "%1", "%2", nil, nil, nil, nil])
        #expect(snapshot.sessions[0].displayName == "Display name")
        #expect(snapshot.sessions[0].customName == "Display name")
        #expect(snapshot.sessions[0].note == "Private note")
        #expect(snapshot.sessions[0].isFocused)
        #expect(snapshot.sessions.dropFirst().allSatisfy { !$0.isFocused })
        #expect(snapshot.sessions[0].projectPath == local.projectPath)
        #expect(snapshot.sessions[0].terminalWindowName == "Window")
        #expect(snapshot.sessions[0].isHidden && snapshot.sessions[0].isPrioritized)

        let encoded = try JSONEncoder().encode(snapshot)
        let payload = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let rows = try #require(payload["sessions"] as? [[String: Any]])
        #expect(Set(rows[0].keys) == [
            "id", "agent", "state", "isHidden", "isPrioritized", "isFocused", "terminalType", "terminalSessionID",
            "layoutPaneID", "tmuxPane", "displayName", "customName", "note", "projectPath", "terminalWindowName",
            "terminalTabName"
        ])
        #expect(rows[0]["terminalTabName"] as? String == "Tab")
        #expect(rows[1]["customName"] == nil)
        #expect(rows[1]["note"] == nil)
        #expect(rows[2]["layoutPaneID"] == nil)
        #expect(rows.map { $0["terminalType"] as? String } == [
            "iterm2", "iterm2", "iterm2", "iterm2", "kitty", "ghostty", "wezterm"
        ])
        #expect(rows[4]["layoutPaneID"] == nil)
    }

    @Test func snapshotEncodesSnoozeDeadlineAndOmitsItAfterClear() throws {
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, "pane", state: .permission)
        let now = Date()
        let deadline = now + 60
        let patched = try executeSnapshot(
            .patchSessions(.all, ScriptSessionPatch(snoozedUntil: .set(deadline))), in: manager
        )
        let row = try #require(patched.sessions.first)
        #expect(row.snoozedUntil == ScriptTimestamp.format(deadline))
        #expect(row.state == "backburner")
        let encoded = try JSONEncoder().encode(row)
        let payload = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(payload["snoozedUntil"] as? String == row.snoozedUntil)
        let cleared = try executeSnapshot(
            .patchSessions(.ids([row.id]), ScriptSessionPatch(snoozedUntil: .clear)), in: manager
        )
        let restored = try #require(cleared.sessions.first)
        #expect(restored.state == "permission")
        let restoredPayload = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(restored)) as? [String: Any]
        )
        #expect(restoredPayload["snoozedUntil"] == nil)
    }

    @Test func scriptIdentityIsFreshAfterDecodingAnEqualSession() throws {
        let row = makeSession("pane")
        let data = try JSONEncoder().encode(row)
        let restored = try JSONDecoder().decode(Session.self, from: data)

        #expect(restored == row)
        #expect(restored.scriptID != row.scriptID)
        let encoded = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(encoded["scriptID"] == nil)
    }

    @Test func identityFillReplacementAndReappearanceInvalidateAnOldScriptID() throws {
        let restore = settings(.static)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, "pane", conversation: "")
        let transient = try #require(executeSnapshot(.list, in: manager).sessions.first).id

        receive(manager, "pane", conversation: "first", event: "Stop")
        let filled = try #require(executeSnapshot(.list, in: manager).sessions.first).id
        receive(manager, "pane", conversation: "first", event: "Stop")
        #expect(try executeSnapshot(.list, in: manager).sessions.first?.id == filled)

        receive(manager, "pane", conversation: "second")
        let replaced = try #require(executeSnapshot(.list, in: manager).sessions.first).id
        manager.removeSession(sessionID: "pane")
        receive(manager, "pane", conversation: "second")
        let reappeared = try #require(executeSnapshot(.list, in: manager).sessions.first).id
        #expect(Set([transient, filled, replaced, reappeared]).count == 4)
        for stale in [transient, filled, replaced] {
            #expect(throws: ScriptError.staleSessions) {
                try manager.execute(.patchSessions(.ids([stale]), ScriptSessionPatch(backburnered: true)))
            }
        }
        #expect(try executeSnapshot(.list, in: manager).sessions.first?.state == "idle")
    }

    @Test func invalidBatchesLeaveRowsDispositionsAndPendingAnimationsUntouched() throws {
        let restore = settings(.fair)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, "idle")
        receive(manager, "shelved")
        manager.backburnerSession(terminalSessionID: "shelved")
        receive(manager, "moving")
        receive(manager, "moving", state: .working, event: "UserPromptSubmit")
        let before = manager.sessions
        let tracked = before.map(\.scriptID)
        let unknown = UUID()
        let animation = try #require(manager.animationController.downAnimation)
        let idle = try #require(before.first { $0.id == "idle" }).scriptID
        let shelved = try #require(before.first { $0.id == "shelved" && $0.state == .backburner }).scriptID
        let dispositions = manager.dispositionStore.dispositions

        for command in [
            ScriptCommand.order([tracked[0], tracked[0]]),
            .patchSessions(.ids([idle, idle]), ScriptSessionPatch(backburnered: true)),
            .patchSessions(.ids([shelved, shelved]), ScriptSessionPatch(backburnered: false)),
            .dismissSessions(.ids([idle, idle]))
        ] {
            #expect(throws: ScriptError.invalidRequest) { try manager.execute(command) }
        }
        for command in [
            ScriptCommand.order([tracked[0]]), .order(tracked + [unknown]),
            .order(Array(tracked.dropLast()) + [unknown]),
            .patchSessions(.ids([idle, unknown]), ScriptSessionPatch(backburnered: true)),
            .patchSessions(.ids([shelved, unknown]), ScriptSessionPatch(backburnered: false)),
            .dismissSessions(.ids([idle, unknown])),
            .sendToBack(unknown)
        ] {
            #expect(throws: ScriptError.staleSessions) { try manager.execute(command) }
        }
        #expect(
            try executeSnapshot(.patchSessions(.ids([]), ScriptSessionPatch(backburnered: true)), in: manager)
                .sessions.map(\.id) == tracked
        )
        #expect(
            try executeSnapshot(.patchSessions(.ids([]), ScriptSessionPatch(backburnered: false)), in: manager)
                .sessions.map(\.id) == tracked
        )
        #expect(try executeSnapshot(.dismissSessions(.ids([])), in: manager).sessions.map(\.id) == tracked)
        #expect(manager.sessions == before)
        #expect(manager.dispositionStore.dispositions == dispositions)
        #expect(manager.animationController.downAnimation == animation)

        manager.clearAllSessions()
        #expect(try executeSnapshot(.order([]), in: manager).sessions.isEmpty)
    }

    @Test(arguments: [(QueueOrderMode.fair, "fair"), (.prio, "prio"), (.static, "static")])
    func explicitOrderUsesCurrentSectionsAndKeepsFlagsAndTimestamps(mode: QueueOrderMode, wireMode: String) throws {
        let restore = settings(mode, permissionFirst: true)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        var permission = makeSession("permission", state: .permission)
        permission.disposition.isHidden = true
        permission.disposition.isPrioritized = true
        var idle = makeSession("idle")
        idle.lastBecameIdle = Date(timeIntervalSince1970: 42)
        var working = makeSession("working", state: .working)
        working.lastBecameWorking = Date(timeIntervalSince1970: 43)
        let compacting = makeSession("compacting", state: .compacting)
        let shelved = makeSession("shelved", state: .backburner)
        let another = makeSession("another")
        manager.testSetSessions([idle, working, permission, shelved, compacting, another])

        let submitted = ["shelved", "another", "compacting", "idle", "working", "permission"]
        let result = try order(submitted, in: manager)
        let expected = mode == .static ? submitted : [
            "another",
            "idle",
            "permission",
            "compacting",
            "working",
            "shelved"
        ]
        #expect(result.mode == wireMode)
        let states = Dictionary(uniqueKeysWithValues: result.sessions.map { ($0.terminalSessionID, $0.state) })
        #expect(states == [
            "another": "idle", "idle": "idle", "permission": "permission",
            "compacting": "compacting", "working": "working", "shelved": "backburner"
        ])
        #expect(result.sessions.map(\.terminalSessionID) == expected)
        #expect(manager.sessions.map(\.id) == expected)
        let projected = try #require(result.sessions.first { $0.id == permission.scriptID })
        #expect(projected.isPrioritized && projected.isHidden)
        #expect(manager.sessions.first { $0.id == idle.id }?.lastBecameIdle == idle.lastBecameIdle)
        #expect(manager.sessions.first { $0.id == working.id }?.lastBecameWorking == working.lastBecameWorking)
        #expect(QueueOrderMode.stored() == mode)
    }

    @Test(arguments: [QueueOrderMode.fair, .prio])
    func futurePlacementUsesWaitingBoundariesWithoutReorderingUnchangedRows(mode: QueueOrderMode) throws {
        let restore = settings(mode, permissionFirst: true)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, "plain-idle")
        receive(manager, "plain-permission", state: .permission)
        receive(manager, "prio-idle")
        receive(manager, "prio-permission", state: .permission)
        receive(manager, "working", state: .working)
        manager.setSessionPrioritized(sessionID: "prio-idle", isPrioritized: true)
        manager.setSessionPrioritized(sessionID: "prio-permission", isPrioritized: true)
        let arranged = ["plain-idle", "plain-permission", "prio-idle", "prio-permission"]
        try order(arranged + ["working"], in: manager)

        manager.dispositionStore.setDisposition(
            .init(isHidden: false, isPrioritized: true),
            for: .init(agent: "claude-code", agentSessionID: "new-idle")
        )
        receive(manager, "new-idle")
        receive(manager, "new-permission", state: .permission)
        receive(manager, "working", state: .idle, event: "Stop")

        let expected = if mode == .fair {
            ["new-idle"] + arranged + ["new-permission", "working"]
        } else {
            ["new-permission"] + arranged + ["working", "new-idle"]
        }
        #expect(manager.sessions.map(\.id) == expected)
    }

    @Test func groupedOrderingUsesHiddenRowsForGroupPositionAndAppendsNewGroups() throws {
        let restore = settings(.grouped)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        var alpha = makeSession("a")
        alpha.terminalWindowName = "Alpha"
        var visible = makeSession("z1")
        visible.terminalWindowName = "Zulu"
        var hidden = makeSession("z2")
        hidden.terminalWindowName = "Zulu"
        hidden.disposition.isHidden = true
        manager.testSetSessions([alpha, visible, hidden])
        #expect(manager.sessionsByWindowGroup().map(\.key) == ["Alpha", "Zulu"])

        let result = try order(["z2", "a", "z1"], in: manager)
        #expect(result.mode == "grouped")
        #expect(result.sessions.map(\.terminalSessionID) == ["z2", "z1", "a"])
        #expect(manager.orderedVisibleSessions().map(\.id) == ["z1", "a"])
        manager.showsHiddenSessions = true
        #expect(manager.orderedVisibleSessions().map(\.id) == ["z2", "z1", "a"])

        receive(manager, "new")
        manager.updateSessionTerminalInfo(
            terminalSessionID: "new",
            terminalType: .iterm2,
            tabName: nil,
            windowName: "Able",
            paneIndex: 0,
            paneCount: 1
        )
        #expect(manager.sessionsByWindowGroup().map(\.key) == ["Zulu", "Alpha", "Able"])
        manager.updateSessionTerminalInfo(
            terminalSessionID: "z1",
            terminalType: .iterm2,
            tabName: nil,
            windowName: "Beta",
            paneIndex: 0,
            paneCount: 1
        )
        #expect(manager.sessionsByWindowGroup().map(\.key) == ["Zulu", "Alpha", "Able", "Beta"])

        UserDefaults.standard.set(QueueOrderMode.static.rawValue, forKey: AppStorageKeys.queueOrderMode)
        manager.applyQueueOrderSettings()
        UserDefaults.standard.set(QueueOrderMode.grouped.rawValue, forKey: AppStorageKeys.queueOrderMode)
        manager.applyQueueOrderSettings()
        #expect(manager.sessionsByWindowGroup().map(\.key) == ["Able", "Alpha", "Beta", "Zulu"])
    }

    @Test(arguments: [false, true])
    func groupedOrderingResetsWhenRowsAreCleared(reset: Bool) throws {
        let restore = settings(.grouped)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        manager.testSetSessions([makeSession("a"), makeSession("z")])
        try order(["z", "a"], in: manager)
        if reset {
            manager.completeSessionReset()
        } else {
            manager.removeSession(sessionID: "z")
            manager.removeSession(sessionID: "a")
        }
        receive(manager, "z")
        manager.updateSessionTerminalInfo(
            terminalSessionID: "z",
            terminalType: .iterm2,
            tabName: nil,
            windowName: "Zulu",
            paneIndex: 0,
            paneCount: 1
        )
        receive(manager, "a")
        manager.updateSessionTerminalInfo(
            terminalSessionID: "a",
            terminalType: .iterm2,
            tabName: nil,
            windowName: "Alpha",
            paneIndex: 0,
            paneCount: 1
        )
        #expect(manager.sessionsByWindowGroup().map(\.key) == ["Alpha", "Zulu"])
    }

    @Test func delayedSettingsCallbacksPreserveAcceptedOrderAndExplicitReorderStillWorks() throws {
        let restore = settings(.static)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        manager.testSetSessions([makeSession("permission", state: .permission), makeSession("idle")])
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(true, forKey: AppStorageKeys.prioritizePermissionSessions)
        try order(["idle", "permission"], in: manager)

        manager.applyQueueOrderSettings()
        manager.applyQueueOrderSettings()
        #expect(manager.sessions.map(\.id) == ["idle", "permission"])

        manager.reorderForMode(.fair)
        #expect(manager.sessions.map(\.id) == ["permission", "idle"])
    }

    @Test func changingOnlyPermissionFirstRestoresTheWaitingOrderThroughSettings() {
        let restore = settings(.fair)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        var idle = makeSession("idle")
        idle.lastBecameIdle = Date(timeIntervalSince1970: 10)
        var permission = makeSession("permission", state: .permission)
        permission.lastBecameIdle = Date(timeIntervalSince1970: 20)
        manager.testSetSessions([idle, permission])

        UserDefaults.standard.set(true, forKey: AppStorageKeys.prioritizePermissionSessions)
        manager.applyQueueOrderSettings()
        #expect(manager.sessions.map(\.id) == ["permission", "idle"])

        UserDefaults.standard.set(false, forKey: AppStorageKeys.prioritizePermissionSessions)
        manager.applyQueueOrderSettings()
        #expect(manager.sessions.map(\.id) == ["idle", "permission"])
    }

    @Test func orderSettlesAnimationsAndPartitionsByAlreadyAppliedHookStates() throws {
        let restore = settings(.fair)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, "down")
        receive(manager, "up", state: .working)
        let previous = try ids(["down", "up"], in: manager)

        receive(manager, "down", state: .working, event: "UserPromptSubmit")
        receive(manager, "up", state: .idle, event: "Stop")
        #expect(manager.animationController.downAnimation?.sessionID == "down")
        #expect(manager.animationController.upAnimation?.sessionID == "up")
        let result = try executeSnapshot(.order(previous), in: manager)

        #expect(result.sessions.map(\.terminalSessionID) == ["up", "down"])
        #expect(manager.sessionsBySection().map { $0.sessions.map(\.id) } == [["up"], ["down"], []])
        #expect(manager.animationController.downAnimation == nil)
        #expect(manager.animationController.upAnimation == nil)
    }

    @Test func orderPreservesFallbackCursorAndForwardUndoThroughAReorder() throws {
        let restore = settings(.static)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        var a = makeSession("outer")
        a.tmuxPane = "%1"
        var b = makeSession("outer")
        b.tmuxPane = "%2"
        manager.testSetSessions([a, b, makeSession("c")])
        manager.updateFocusedSession(terminalSessionID: b.id)
        manager.updateFocusedSession(terminalSessionID: nil)

        try order([a.id, "c", b.id], in: manager)
        #expect(manager.currentCyclableSession?.id == b.id)
        #expect(manager.focusedSessionID == nil)

        manager.updateFocusedSession(terminalSessionID: a.id)
        let now = Date()
        #expect(manager.cycleForward(now: now)?.id == "c")
        try order(["c", b.id, a.id], in: manager)
        #expect(manager.focusedSessionID == "c")
        #expect(manager.currentCyclableSession?.id == "c")
        let step = try #require(manager.cycleBackUndoStep(now: now + 1))
        #expect(step.origin.id == a.id)
        #expect(step.source.id == "c")
    }

    @Test func scriptedBackburnerKeepsMonitorSelectionWhenTheFallbackCursorChanges() throws {
        let restore = settings(.static)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        manager.testSetSessions([makeSession("a"), makeSession("b")])
        let controller = SessionListController()
        controller.syncMonitorSelection(sessionManager: manager)
        let previous = SessionListController.SelectionSource(sessionManager: manager)
        #expect(controller.selectedSessionID == "a")

        _ = try executeSnapshot(
            .patchSessions(.ids(ids(["a"], in: manager)), ScriptSessionPatch(backburnered: true)),
            in: manager
        )
        let current = SessionListController.SelectionSource(sessionManager: manager)
        controller.syncMonitorSelection(sessionManager: manager)
        controller.syncCurrentSelection(from: previous, to: current, sessions: manager.listedSessions)

        #expect(manager.currentCyclableSession?.id == "b")
        #expect(controller.selectedSessionID == "a")
    }

    @Test func firstForwardCycleAfterOrderPreservesTheUndoOriginOfAnOuterPaneFocus() throws {
        let restore = settings(.static)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        var a = makeSession("outer")
        a.tmuxPane = "%1"
        var b = makeSession("outer")
        b.tmuxPane = "%2"
        manager.testSetSessions([a, b, makeSession("c")])
        manager.isTerminalAppActive = true
        manager.updateFocusedSession(terminalSessionID: "outer")
        try order([b.id, a.id, "c"], in: manager)
        #expect(manager.currentCyclableSession?.id == a.id)
        #expect(manager.focusedCommandSession?.id == a.id)
        let popover = SessionListController()
        popover.syncPopoverSelection(sessionManager: manager)
        #expect(popover.selectedSessionID == a.id)

        manager.isTerminalAppActive = false
        let monitor = SessionListController()
        monitor.setSelection(toSessionID: b.id, syncColor: false)
        manager.isTerminalAppActive = true
        monitor.syncMonitorFocus(sessionManager: manager)
        #expect(monitor.selectedSessionID == a.id)
        #expect(SessionListController.SelectionSource(sessionManager: manager).currentSessionID == a.id)

        let now = Date()
        #expect(manager.cycleForward(now: now)?.id == "c")
        try order([b.id, "c", a.id], in: manager)
        let step = try #require(manager.cycleBackUndoStep(now: now + 1))
        #expect(step.origin.id == a.id)
        #expect(step.source.id == "c")
    }

    @Test(arguments: [QueueOrderMode.fair, .prio], [false, true])
    func cyclingFromASharedOuterPaneStartsAtTheHeadAndAdvancesAfterAcknowledgement(
        mode: QueueOrderMode, acknowledgesDuringActivation: Bool
    ) {
        let restore = settings(mode)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        var busy = makeSession("w1t0p0:pane", state: .working)
        busy.tmuxPane = "%1"
        var waiting = makeSession("w1t0p0:pane", agentSessionID: "waiting")
        waiting.tmuxPane = "%2"
        manager.testSetSessions([waiting, makeSession("next"), busy])
        manager.frontmostTerminalTypeProvider = { .iterm2 }
        manager.updateFocusedSession(terminalSessionID: "pane", focusTerminalType: .iterm2)

        #expect(manager.currentCyclableSession?.id == waiting.id)
        let now = Date()
        #expect(manager.cycleForward(now: now)?.id == waiting.id)
        let token = manager.beginActivation(targetSessionID: waiting.id, trigger: .cycleHotkey)
        if !acknowledgesDuringActivation { manager.endActivation(token) }
        manager.updateFocusedSession(terminalSessionID: "pane", focusTerminalType: .iterm2)
        if acknowledgesDuringActivation { manager.endActivation(token) }

        #expect(manager.cycleForward(now: now + 1)?.id == "next")
        let step = manager.cycleBackUndoStep(now: now + 2)
        #expect(step?.origin.id == waiting.id)
        #expect(step?.source.id == "next")
    }

    @Test(arguments: [false, true])
    func cyclingFromABackburneredRowAccountsForWhetherFocusNamesItsPane(explicitRowFocus: Bool) throws {
        let restore = settings(.static)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        var a = makeSession("outer", agentSessionID: "a")
        a.tmuxPane = "%1"
        var b = makeSession("outer", agentSessionID: "b")
        b.tmuxPane = "%2"
        manager.testSetSessions([a, b, makeSession("c")])
        manager.updateFocusedSession(terminalSessionID: explicitRowFocus ? a.id : "outer")
        _ = try executeSnapshot(.patchSessions(.ids([a.scriptID]), ScriptSessionPatch(backburnered: true)), in: manager)

        #expect(manager.cycleForward()?.id == (explicitRowFocus ? b.id : "c"))
    }

    @Test func reorderKeepsDuplicateTitleNumbersWithTheirRows() throws {
        let restore = settings(.static)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        var a = makeSession("a")
        var b = makeSession("b")
        a.customName = "Shared"
        b.customName = "Shared"
        b.startedAt = a.startedAt
        manager.testSetSessions([a, b])
        #expect(manager.disambiguatedDisplayName(for: a) == "Shared (1)")
        #expect(manager.disambiguatedDisplayName(for: b) == "Shared (2)")

        try order([b.id, a.id], in: manager)
        #expect(manager.disambiguatedDisplayName(for: a) == "Shared (1)")
        #expect(manager.disambiguatedDisplayName(for: b) == "Shared (2)")
    }

    @Test func firstBackwardCycleAfterOrderStartsFromTheResolvedOuterPaneRow() throws {
        let restore = settings(.static)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        var a = makeSession("outer")
        a.tmuxPane = "%1"
        var b = makeSession("outer")
        b.tmuxPane = "%2"
        manager.testSetSessions([a, b, makeSession("c")])
        manager.updateFocusedSession(terminalSessionID: "outer")
        try order([b.id, a.id, "c"], in: manager)

        #expect(manager.cycleBackward()?.id == b.id)
    }

    @Test func hookOnAnUnfocusedRowKeepsTheResolvedOuterPaneRowCurrent() {
        let restore = settings(.static)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        var a = makeSession("outer")
        a.tmuxPane = "%1"
        var b = makeSession("outer")
        b.tmuxPane = "%2"
        manager.testSetSessions([makeSession("c"), a, b])
        manager.updateFocusedSession(terminalSessionID: "outer")
        #expect(manager.currentCyclableSession?.id == a.id)

        receive(manager, "c", state: .working, event: "UserPromptSubmit")

        #expect(manager.cyclableSessions.map(\.id) == [a.id, b.id])
        #expect(manager.focusedSessionID == "outer")
        #expect(manager.currentCyclableSession?.id == a.id)
    }

    @Test func bulkTransitionsDeduplicateConversationsAndWriteEachBatchOnce() throws {
        let restore = settings(.fair)
        defer { restore() }
        let suite = "JugglerTests.Scripting.BulkDispositions"
        let defaults = try #require(SessionStoreCountingDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SessionDispositionStore(defaults: defaults)
        let manager = TestFixtures.isolatedSessionManager(dispositionStore: store)
        receive(manager, "waiting", conversation: "shared", state: .permission, turns: 2)
        receive(manager, "alias", conversation: "shared", turns: 4)
        receive(manager, "alias", conversation: "shared", state: .working, event: "UserPromptSubmit", turns: 4)
        receive(manager, "hidden")
        manager.setSessionHidden(sessionID: "hidden", isHidden: true)
        manager.setSessionPrioritized(sessionID: "hidden", isPrioritized: true)
        receive(manager, "transient", conversation: "")
        receive(manager, "other-transient", conversation: "", state: .working)
        manager.updateFocusedSession(terminalSessionID: "waiting")
        #expect(manager.animationController.downAnimation?.sessionID == "alias")

        let selected = try ids(["alias", "waiting", "hidden", "transient"], in: manager)
        let writesBeforeBackburner = defaults.dispositionWrites
        let backburnered = try executeSnapshot(
            .patchSessions(.ids(selected), ScriptSessionPatch(backburnered: true)), in: manager
        )
        #expect(Set(backburnered.sessions.filter { $0.state == "backburner" }.map(\.id)) == Set(selected))
        #expect(defaults.dispositionWrites == writesBeforeBackburner + 1)
        let reloaded = SessionDispositionStore(defaults: defaults)
        let shared = reloaded.disposition(for: .init(agent: "claude-code", agentSessionID: "shared"))
        let hidden = reloaded.disposition(for: .init(agent: "claude-code", agentSessionID: "hidden"))
        let backburner = try #require(shared.backburner)
        #expect(backburner.wasAwaitingUser)
        #expect(backburner.turnsByBinding == ["waiting": 2, "alias": 4])
        #expect(hidden.backburner?.backburneredAt == backburner.backburneredAt)
        #expect(manager.animationController.downAnimation == nil)
        #expect(manager.focusedSessionID == "waiting")

        let reactivating = try ids(["alias", "hidden", "other-transient"], in: manager)
        let result = try executeSnapshot(
            .patchSessions(.ids(reactivating), ScriptSessionPatch(backburnered: false)), in: manager
        )
        #expect(result.sessions.filter { $0.state == "idle" }.map(\.terminalSessionID).sorted() == [
            "alias", "hidden", "waiting"
        ])
        #expect(result.sessions.first { $0.terminalSessionID == "other-transient" }?.state == "working")
        #expect(result.sessions.first { $0.terminalSessionID == "transient" }?.state == "backburner")
        #expect(defaults.dispositionWrites == writesBeforeBackburner + 2)
        #expect(SessionDispositionStore(defaults: defaults).dispositions == [
            .init(agent: "claude-code", agentSessionID: "hidden"): .init(isHidden: true, isPrioritized: true)
        ])
        #expect(manager.animationController.upAnimation == nil)
    }

    @Test func bulkBackburnerCreditsEachBusyStretchAndWritesDailyStatsOnce() throws {
        let restore = settings(.fair)
        defer { restore() }
        let suite = "JugglerTests.Scripting.BulkDailyStats"
        let defaults = try #require(SessionStoreCountingDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let stats = DailyStatsStore(defaults: defaults)
        let manager = TestFixtures.isolatedSessionManager(dailyStats: stats)
        var busy = makeSession("busy", state: .working, agentSessionID: "shared")
        let waiting = makeSession("waiting", agentSessionID: "shared")
        var compacting = makeSession("compacting", state: .compacting)
        let start = Date().addingTimeInterval(-30)
        busy.lastBecameWorking = start
        compacting.lastBecameWorking = start.addingTimeInterval(-20)
        manager.testSetSessions([waiting, busy, compacting])

        _ = try executeSnapshot(
            .patchSessions(.ids([compacting.scriptID, waiting.scriptID]), ScriptSessionPatch(backburnered: true)),
            in: manager
        )

        #expect(manager.sessions.map(\.id) == [waiting.id, busy.id, compacting.id])
        #expect(manager.sessions.map(\.state) == [.backburner, .backburner, .backburner])
        let elapsed = manager.sessions.map(\.busyTimeToday)
        #expect(elapsed[1] >= 30)
        #expect(abs(elapsed[2] - elapsed[1] - 20) < 0.001)
        let creditedOn = try #require(manager.sessions.first?.disposition.backburner?.backburneredAt)
        let day = DailyStatsStore.dayKey(for: creditedOn)
        #expect(DailyStatsStore(defaults: defaults).dailyBusySeconds == [day: elapsed[1] + elapsed[2]])
        #expect(defaults.busyStatsWrites == 1)
    }

    @Test(arguments: [false, true])
    func scriptedReactivationSuppressesAutomationAndOnlyAllClearsDormantBackburners(all: Bool) throws {
        let restore = settings(.static)
        let restoreAutomation = preserveDefaults(AppStorageKeys.autoRestartOnIdle)
        defer {
            restoreAutomation()
            restore()
        }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.autoRestartOnIdle)
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, "dormant")
        manager.setSessionHidden(sessionID: "dormant", isHidden: true)
        manager.backburnerSession(terminalSessionID: "dormant")
        manager.removeSession(sessionID: "dormant")
        receive(manager, "live")
        _ = try executeSnapshot(.patchSessions(.all, ScriptSessionPatch(backburnered: true)), in: manager)
        let notifications = Mutex(0)
        let token = NotificationCenter.default.addObserver(forName: .shouldAutoRestart, object: nil, queue: nil) { _ in
            notifications.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let selection: ScriptSelection = try all ? .all : .ids(ids(["live"], in: manager))
        #expect(
            try executeSnapshot(.patchSessions(selection, ScriptSessionPatch(backburnered: false)), in: manager)
                .sessions.map(\.state) == ["idle"]
        )
        #expect(notifications.withLock { $0 } == 0)
        receive(manager, "dormant")
        let restored = try #require(
            executeSnapshot(.list, in: manager).sessions.first { $0.terminalSessionID == "dormant" }
        )
        #expect(restored.state == (all ? "idle" : "backburner"))
        #expect(restored.isHidden)
    }

    @Test func patchUpdatesFlagsRenameAndNoteAtomicallyAcrossSharedConversations() throws {
        let restore = settings(.fair)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, "first", conversation: "shared")
        receive(manager, "alias", conversation: "shared")
        receive(manager, "other", conversation: "other")
        let firstID = try #require(manager.sessions.first { $0.id == "first" }).scriptID

        let patched = try executeSnapshot(
            .patchSessions(
                .ids([firstID]),
                ScriptSessionPatch(
                    isHidden: true,
                    isPrioritized: true,
                    customName: .set("  Renamed\nSession  "),
                    note: .set("  Check logs  ")
                )
            ),
            in: manager
        )
        let firstRow = try #require(patched.sessions.first { $0.terminalSessionID == "first" })
        let aliasRow = try #require(patched.sessions.first { $0.terminalSessionID == "alias" })
        let otherRow = try #require(patched.sessions.first { $0.terminalSessionID == "other" })
        #expect(firstRow.isHidden && aliasRow.isHidden && !otherRow.isHidden)
        #expect(firstRow.isPrioritized && aliasRow.isPrioritized && !otherRow.isPrioritized)
        #expect(firstRow.customName == "Renamed Session" && aliasRow.customName == "Renamed Session")
        #expect(firstRow.displayName == "Renamed Session" && aliasRow.displayName == "Renamed Session")
        #expect(firstRow.note == "Check logs" && aliasRow.note == "Check logs")
        #expect(otherRow.customName == nil && otherRow.note == nil)

        let cleared = try executeSnapshot(
            .patchSessions(
                .ids([firstID]),
                ScriptSessionPatch(customName: .clear, note: .set("   "))
            ),
            in: manager
        )
        let clearedFirst = try #require(cleared.sessions.first { $0.terminalSessionID == "first" })
        let clearedAlias = try #require(cleared.sessions.first { $0.terminalSessionID == "alias" })
        #expect(clearedFirst.customName == nil && clearedAlias.customName == nil)
        #expect(clearedFirst.displayName == "first" && clearedAlias.displayName == "alias")
        #expect(clearedFirst.note == nil && clearedAlias.note == nil)
        #expect(clearedFirst.isHidden && clearedFirst.isPrioritized)

        let clearedWithWhitespaceAndNull = try executeSnapshot(
            .patchSessions(.ids([firstID]), ScriptSessionPatch(customName: .set("Temp"), note: .set("Note"))),
            in: manager
        )
        #expect(clearedWithWhitespaceAndNull.sessions.first { $0.terminalSessionID == "first" }?.note == "Note")
        let clearedAgain = try executeSnapshot(
            .patchSessions(.ids([firstID]), ScriptSessionPatch(customName: .set("   "), note: .clear)),
            in: manager
        )
        let finalFirst = try #require(clearedAgain.sessions.first { $0.terminalSessionID == "first" })
        #expect(finalFirst.customName == nil && finalFirst.note == nil)
    }

    @Test func patchHandlesCombinedBackburnerFlagsEmptyAllClearAndAnimationCancellation() throws {
        let restore = settings(.fair)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, "dormant")
        manager.backburnerSession(terminalSessionID: "dormant")
        manager.removeSession(sessionID: "dormant")
        #expect(manager.sessions.isEmpty)

        _ = try executeSnapshot(.patchSessions(.all, ScriptSessionPatch(backburnered: false)), in: manager)
        receive(manager, "dormant")
        #expect(manager.sessions.first?.state == .idle)
        manager.clearAllSessions()

        receive(manager, "first")
        receive(manager, "second")
        receive(manager, "working", state: .working)
        receive(manager, "moving")
        receive(manager, "moving", state: .working, event: "UserPromptSubmit")
        #expect(manager.animationController.downAnimation?.sessionID == "moving")

        let movingID = try #require(manager.sessions.first { $0.id == "moving" }).scriptID
        _ = try executeSnapshot(.patchSessions(.ids([movingID]), ScriptSessionPatch(isHidden: true)), in: manager)
        #expect(manager.animationController.downAnimation == nil)

        let workingID = try #require(manager.sessions.first { $0.id == "working" }).scriptID
        let workingPatched = try executeSnapshot(
            .patchSessions(.ids([workingID]), ScriptSessionPatch(backburnered: false, isPrioritized: true)),
            in: manager
        )
        let workingRow = try #require(workingPatched.sessions.first { $0.id == workingID })
        #expect(workingRow.state == "working" && workingRow.isPrioritized)

        let secondID = try #require(manager.sessions.first { $0.id == "second" }).scriptID
        _ = try executeSnapshot(
            .patchSessions(.ids([secondID]), ScriptSessionPatch(backburnered: true, isPrioritized: true)),
            in: manager
        )
        let originalTimestamp = try #require(
            manager.sessions.first { $0.id == "second" }?.disposition.backburner?.backburneredAt
        )
        _ = try executeSnapshot(
            .patchSessions(.ids([secondID]), ScriptSessionPatch(backburnered: true, isHidden: true)),
            in: manager
        )
        #expect(manager.sessions.first { $0.id == "second" }?.disposition.backburner?
            .backburneredAt == originalTimestamp)
        #expect(manager.sessions.first { $0.id == "second" }?.isHidden == true)

        let woken = try executeSnapshot(
            .patchSessions(.ids([secondID]), ScriptSessionPatch(backburnered: false, isHidden: false)),
            in: manager
        )
        #expect(woken.sessions.first?.id == secondID)
        #expect(woken.sessions.first?.state == "idle")

        let unprioritized = try executeSnapshot(
            .patchSessions(.ids([secondID]), ScriptSessionPatch(isPrioritized: false)),
            in: manager
        )
        #expect(unprioritized.sessions.first { $0.id == secondID }?.isPrioritized == false)
    }

    @Test func patchPrioritizeReordersFairQueueWithoutAnimation() throws {
        let restore = settings(.fair)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        let first = makeSession("first")
        let second = makeSession("second")
        manager.testSetSessions([first, second])

        let result = try executeSnapshot(
            .patchSessions(.ids([second.scriptID]), ScriptSessionPatch(isPrioritized: true)),
            in: manager
        )
        #expect(result.sessions.map(\.id) == [second.scriptID, first.scriptID])
        #expect(manager.animationController.upAnimation == nil)
    }

    @Test func patchOnTransientConversationsStaysIsolatedAndSurvivesIdentityFill() throws {
        let restore = settings(.static)
        defer { restore() }
        let suite = "JugglerTests.Scripting.TransientOverrides"
        let defaults = try #require(SessionStoreCountingDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let dispositionStore = SessionDispositionStore(defaults: defaults)
        let nameStore = SessionNameStore(defaults: defaults)
        let noteStore = SessionNoteStore(defaults: defaults)
        let storedIdentity = AgentSessionIdentity(agent: "claude-code", agentSessionID: "conv1")
        dispositionStore.setDisposition(
            SessionDisposition(
                isHidden: false,
                isPrioritized: false,
                backburner: BackburnerDisposition(wasAwaitingUser: true, backburneredAt: Date())
            ),
            for: storedIdentity
        )
        let manager = TestFixtures.isolatedSessionManager(
            noteStore: noteStore,
            dispositionStore: dispositionStore,
            nameStore: nameStore
        )
        receive(manager, "t1", conversation: "")
        receive(manager, "t2", conversation: "")
        let t1ID = try #require(manager.sessions.first { $0.id == "t1" }).scriptID

        let nameWritesBefore = defaults.customNameWrites
        let noteWritesBefore = defaults.noteWrites
        _ = try executeSnapshot(
            .patchSessions(
                .ids([t1ID]),
                ScriptSessionPatch(
                    backburnered: false,
                    isHidden: true,
                    isPrioritized: true,
                    customName: .set("Temp Name"),
                    note: .set("Temp Note")
                )
            ),
            in: manager
        )
        let t2 = try #require(manager.sessions.first { $0.id == "t2" })
        #expect(!t2.isHidden && !t2.isPrioritized && t2.customName == nil && t2.note == nil)
        #expect(defaults.customNameWrites == nameWritesBefore)
        #expect(defaults.noteWrites == noteWritesBefore)

        receive(manager, "t1", conversation: "conv1", event: "Stop")
        let filled = try #require(manager.sessions.first { $0.id == "t1" })
        #expect(filled.state == .idle)
        #expect(filled.isHidden && filled.isPrioritized)
        #expect(SessionDispositionStore(defaults: defaults).disposition(for: storedIdentity) == SessionDisposition(
            isHidden: true,
            isPrioritized: true,
            backburner: nil
        ))

        _ = try executeSnapshot(.patchSessions(.all, ScriptSessionPatch(note: .set("Batch Note"))), in: manager)
        #expect(manager.sessions.allSatisfy { $0.note == "Batch Note" })
    }

    @Test func bulkMetadataPatchAndDismissBatchStoreWritesOnce() throws {
        let restore = settings(.static)
        defer { restore() }
        let suite = "JugglerTests.Scripting.BulkStoreWrites"
        let defaults = try #require(SessionStoreCountingDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let nameStore = SessionNameStore(defaults: defaults)
        let noteStore = SessionNoteStore(defaults: defaults)
        let hiddenBindings = HiddenBindingStore(defaults: defaults)
        let dailyStats = DailyStatsStore(defaults: defaults)
        let manager = TestFixtures.isolatedSessionManager(
            hiddenBindings: hiddenBindings,
            dailyStats: dailyStats,
            noteStore: noteStore,
            nameStore: nameStore
        )
        let start = Date().addingTimeInterval(-30)
        var first = makeSession("first", state: .working, agentSessionID: "c1")
        first.lastBecameWorking = start
        first.hooklinesinkerBindingIDs = ["b1"]
        var second = makeSession("second", state: .working, agentSessionID: "c2")
        second.lastBecameWorking = start.addingTimeInterval(-20)
        second.hooklinesinkerBindingIDs = ["b2"]
        manager.testSetSessions([first, second])

        _ = try executeSnapshot(
            .patchSessions(.all, ScriptSessionPatch(customName: .set("Shared"), note: .set("Batch"))),
            in: manager
        )
        #expect(defaults.customNameWrites == 1)
        #expect(defaults.noteWrites == 1)
        let reloadedNames = SessionNameStore(defaults: defaults)
        let reloadedNotes = SessionNoteStore(defaults: defaults)
        #expect(reloadedNames.name(for: .init(agent: "claude-code", agentSessionID: "c1")) == "Shared")
        #expect(reloadedNames.name(for: .init(agent: "claude-code", agentSessionID: "c2")) == "Shared")
        #expect(reloadedNotes.note(for: .init(agent: "claude-code", agentSessionID: "c1")) == "Batch")
        #expect(reloadedNotes.note(for: .init(agent: "claude-code", agentSessionID: "c2")) == "Batch")

        _ = try executeSnapshot(.dismissSessions(.all), in: manager)
        #expect(defaults.hiddenBindingWrites == 1)
        #expect(defaults.busyStatsWrites == 1)
        let reloadedHidden = HiddenBindingStore(defaults: defaults)
        #expect(reloadedHidden.hides("b1", observedAt: start))
        #expect(reloadedHidden.hides("b2", observedAt: start))
        #expect(DailyStatsStore(defaults: defaults).dailyBusySeconds.values.reduce(0, +) >= 80)
    }

    @Test func dismissRemovesRowsHidesBindingsAndRefreshesGroupedOrder() throws {
        let restore = settings(.grouped)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, "a")
        receive(manager, "b")
        receive(manager, "z")
        manager.updateSessionTerminalInfo(
            terminalSessionID: "a", terminalType: .iterm2, tabName: nil, windowName: "Alpha", paneIndex: 0, paneCount: 1
        )
        manager.updateSessionTerminalInfo(
            terminalSessionID: "b", terminalType: .iterm2, tabName: nil, windowName: "Beta", paneIndex: 0, paneCount: 1
        )
        manager.updateSessionTerminalInfo(
            terminalSessionID: "z", terminalType: .iterm2, tabName: nil, windowName: "Zulu", paneIndex: 0, paneCount: 1
        )
        try order(["z", "a", "b"], in: manager)
        #expect(manager.sessionsByWindowGroup().map(\.key) == ["Zulu", "Alpha", "Beta"])

        let zID = try #require(manager.sessions.first { $0.id == "z" }).scriptID
        let aID = try #require(manager.sessions.first { $0.id == "a" }).scriptID
        let bID = try #require(manager.sessions.first { $0.id == "b" }).scriptID

        let afterSingle = try executeSnapshot(.dismissSessions(.ids([zID])), in: manager)
        #expect(afterSingle.sessions.map(\.id) == [aID, bID])
        #expect(manager.sessionsByWindowGroup().map(\.key) == ["Alpha", "Beta"])
        let statusJSON = TestFixtures.statusJSON(
            bindingId: "z",
            agent: "claude-code",
            event: "Stop",
            phase: "idle",
            observedAt: ISO8601DateFormatter().string(from: Date().addingTimeInterval(-10)),
            sessionID: "z",
            cwd: "/test/z"
        )
        let hydratedStatus = try JSONDecoder().decode(HooklinesinkerStatus.self, from: Data(statusJSON.utf8))
        #expect(manager.isHiddenFromHydration(hydratedStatus))

        receive(manager, "z2")
        manager.updateSessionTerminalInfo(
            terminalSessionID: "z2", terminalType: .iterm2, tabName: nil, windowName: "Zulu", paneIndex: 0, paneCount: 1
        )
        #expect(manager.sessionsByWindowGroup().map(\.key) == ["Alpha", "Beta", "Zulu"])

        let afterAll = try executeSnapshot(.dismissSessions(.all), in: manager)
        #expect(afterAll.sessions.isEmpty)
        receive(manager, "z3")
        receive(manager, "a2")
        manager.updateSessionTerminalInfo(
            terminalSessionID: "z3", terminalType: .iterm2, tabName: nil, windowName: "Zulu", paneIndex: 0, paneCount: 1
        )
        manager.updateSessionTerminalInfo(
            terminalSessionID: "a2", terminalType: .iterm2, tabName: nil, windowName: "Alpha", paneIndex: 0,
            paneCount: 1
        )
        #expect(manager.sessionsByWindowGroup().map(\.key) == ["Alpha", "Zulu"])
    }

    @Test func sendToBackMovesEligibleSessionAcrossModesBandsAndNoOps() throws {
        let restore = settings(.fair, permissionFirst: true)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        let perm1 = makeSession("perm1", state: .permission)
        let perm2 = makeSession("perm2", state: .permission)
        let idle1 = makeSession("idle1")
        let idle2 = makeSession("idle2")
        var hidden = makeSession("hidden")
        hidden.disposition.isHidden = true
        let working = makeSession("working", state: .working)
        let shelved = makeSession("shelved", state: .backburner)
        manager.testSetSessions([perm1, perm2, idle1, idle2, hidden, working, shelved])
        manager.updateFocusedSession(terminalSessionID: perm1.id)

        let movedPerm = try executeSnapshot(.sendToBack(perm1.scriptID), in: manager)
        #expect(movedPerm.sessions.map(\.id) == [
            perm2.scriptID, perm1.scriptID, idle1.scriptID, idle2.scriptID,
            hidden.scriptID, working.scriptID, shelved.scriptID
        ])
        #expect(manager.focusedSessionID == perm1.id)

        for nonEligible in [hidden.scriptID, working.scriptID, shelved.scriptID] {
            let noOp = try executeSnapshot(.sendToBack(nonEligible), in: manager)
            #expect(noOp.sessions.map(\.id) == movedPerm.sessions.map(\.id))
        }

        receive(manager, "animated", state: .working)
        receive(manager, "animated", state: .idle, event: "Stop")
        #expect(manager.animationController.upAnimation?.sessionID == "animated")
        let animatedID = try #require(manager.sessions.first { $0.id == "animated" }).scriptID
        _ = try executeSnapshot(.sendToBack(animatedID), in: manager)
        #expect(manager.animationController.upAnimation == nil)

        UserDefaults.standard.set(QueueOrderMode.prio.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(false, forKey: AppStorageKeys.prioritizePermissionSessions)
        manager.applyQueueOrderSettings()
        let prioFirst = try #require(manager.sessions.first { $0.isCycleEligible }).scriptID
        let prioMoved = try executeSnapshot(.sendToBack(prioFirst), in: manager)
        #expect(prioMoved.sessions.first?.id != prioFirst)

        for mode in [QueueOrderMode.static, .grouped] {
            UserDefaults.standard.set(mode.rawValue, forKey: AppStorageKeys.queueOrderMode)
            manager.applyQueueOrderSettings()
            let before = manager.sessions.map(\.scriptID)
            let noOp = try executeSnapshot(.sendToBack(before[0]), in: manager)
            #expect(noOp.sessions.map(\.id) == before)
        }
    }

    @Test func controlsReadAndPatchSyncDefaultsQueueOrderAndPartialPreservation() throws {
        let restore = preserveDefaults(
            AppStorageKeys.queueOrderMode,
            AppStorageKeys.prioritizePermissionSessions,
            AppStorageKeys.autoAdvanceOnBusy,
            AppStorageKeys.autoRestartOnIdle,
            AppStorageKeys.beaconEnabled
        )
        defer { restore() }
        UserDefaults.standard.set(QueueOrderMode.static.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(false, forKey: AppStorageKeys.prioritizePermissionSessions)
        UserDefaults.standard.set(false, forKey: AppStorageKeys.autoAdvanceOnBusy)
        UserDefaults.standard.set(false, forKey: AppStorageKeys.autoRestartOnIdle)
        UserDefaults.standard.set(true, forKey: AppStorageKeys.beaconEnabled)

        let manager = TestFixtures.isolatedSessionManager()
        let idle = makeSession("idle")
        let permission = makeSession("permission", state: .permission)
        manager.testSetSessions([idle, permission])

        let initial = try executeControls(.getControls, in: manager)
        #expect(initial == ScriptControls(
            mode: .static,
            permissionFirst: false,
            autoNext: false,
            autoRestart: false,
            beacon: true,
            showsHidden: false
        ))

        try order([permission.id, idle.id], in: manager)
        let partialNonOrdering = try executeControls(
            .patchControls(ScriptControlsPatch(autoNext: true, showsHidden: true)),
            in: manager
        )
        #expect(partialNonOrdering == ScriptControls(
            mode: .static,
            permissionFirst: false,
            autoNext: true,
            autoRestart: false,
            beacon: true,
            showsHidden: true
        ))
        #expect(manager.sessions.map(\.id) == [permission.id, idle.id])

        try order([idle.id, permission.id], in: manager)
        let updated = try executeControls(
            .patchControls(ScriptControlsPatch(
                mode: .fair,
                permissionFirst: true,
                autoRestart: true,
                beacon: false
            )),
            in: manager
        )
        #expect(updated == ScriptControls(
            mode: .fair,
            permissionFirst: true,
            autoNext: true,
            autoRestart: true,
            beacon: false,
            showsHidden: true
        ))
        #expect(manager.sessions.map(\.id) == [permission.id, idle.id])

        receive(manager, "moving")
        receive(manager, "moving", state: .working, event: "UserPromptSubmit")
        let pendingAnimation = try #require(manager.animationController.downAnimation)
        _ = try executeControls(.patchControls(ScriptControlsPatch(beacon: true)), in: manager)
        #expect(manager.animationController.downAnimation == pendingAnimation)
        _ = try executeControls(.patchControls(ScriptControlsPatch(mode: .fair)), in: manager)
        #expect(manager.animationController.downAnimation == pendingAnimation)
        _ = try executeControls(.patchControls(ScriptControlsPatch(mode: .static)), in: manager)
        #expect(manager.animationController.downAnimation == nil)
        _ = try executeControls(.patchControls(ScriptControlsPatch(mode: .fair, beacon: false)), in: manager)
        #expect(manager.showsHiddenSessions)
        #expect(UserDefaults.standard.string(forKey: AppStorageKeys.queueOrderMode) == "fair")
        #expect(UserDefaults.standard.bool(forKey: AppStorageKeys.prioritizePermissionSessions))
        #expect(UserDefaults.standard.bool(forKey: AppStorageKeys.autoAdvanceOnBusy))
        #expect(UserDefaults.standard.bool(forKey: AppStorageKeys.autoRestartOnIdle))
        #expect(!UserDefaults.standard.bool(forKey: AppStorageKeys.beaconEnabled))

        let encoded = try JSONEncoder().encode(updated)
        let payload = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(Set(payload.keys) == [
            "mode", "permissionFirst", "autoNext", "autoRestart", "beacon", "showsHidden"
        ])
    }

    @Test func snapshotMarksOnlyResolvedFocusedRowOnSharedOuterPane() throws {
        let restore = settings(.static)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        var a = makeSession("outer")
        a.tmuxPane = "%1"
        var b = makeSession("outer")
        b.tmuxPane = "%2"
        manager.testSetSessions([a, b])

        let unfocused = try executeSnapshot(.list, in: manager)
        #expect(unfocused.sessions.allSatisfy { !$0.isFocused })

        manager.updateFocusedSession(terminalSessionID: "outer")
        let focused = try executeSnapshot(.list, in: manager)
        #expect(focused.sessions.map(\.isFocused) == [true, false])
    }
}
