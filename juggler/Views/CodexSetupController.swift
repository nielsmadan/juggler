import Foundation
import SwiftUI

/// Backing state for the Codex setup flow — used by `CodexSetupView` (the onboarding sheet)
/// and the Codex section of `IntegrationSettingsView`. Each view holds its own instance:
/// the two surfaces have independent lifecycles and must not share state.
@MainActor
@Observable
final class CodexSetupController {
    private(set) var hooksInstalled = false
    private(set) var featureFlagEnabled = false
    private(set) var enabledInCodex = false
    private(set) var isBusy = false
    @ObservationIgnored private var statusCheck: Task<Void, Never>?
    private(set) var sharedAppServerDisabled = false
    private(set) var hooksErrorMessage: String?
    private(set) var sharedAppServerErrorMessage: String?

    /// The canonical hooks.json path and per-event group indexes the CLI reports. Trust keys
    /// and hashes are derived from these rather than re-parsing hooks.json here, so the two
    /// implementations cannot disagree about what is registered.
    private var hooksJSONPath = CodexHooksInstaller.hooksJSONPath
    private var hookEntries: [HooklinesinkerHookEntry] = []

    private let client: HooklinesinkerClient
    private let configTOMLPath: String

    init(
        client: HooklinesinkerClient = .shared,
        configTOMLPath: String = CodexHooksInstaller.configTOMLPath
    ) {
        self.client = client
        self.configTOMLPath = configTOMLPath
    }

    var allComplete: Bool {
        sharedAppServerDisabled && hooksInstalled && featureFlagEnabled && enabledInCodex
    }

    static let sharedAppServerCaption = "By default, Codex 0.157 and later share one background process across terminal panes. "
        + "Disable the shared server so Juggler can tell the panes apart. This turns off codex queue and "
        + "messaging between Codex sessions. Running sessions are unchanged."

    var sharedAppServerButtonTitle: String {
        sharedAppServerDisabled ? "Re-enable Shared App Server" : "Disable Shared App Server"
    }

    func refresh() {
        refreshSharedAppServer()
        let previous = statusCheck
        guard !isBusy || previous?.isCancelled == true else { return }
        previous?.cancel()
        statusCheck = Task {
            await previous?.value
            await recheckSetup()
        }
    }

    func cancelStatusCheck() {
        statusCheck?.cancel()
    }

    func refreshSharedAppServer() {
        sharedAppServerErrorMessage = nil
        do {
            sharedAppServerDisabled = try CodexHooksInstaller.isSharedAppServerDisabled(at: configTOMLPath)
        } catch {
            sharedAppServerDisabled = false
            sharedAppServerErrorMessage = error.localizedDescription
        }
    }

    func finishSetup(onVerified: () -> Void) async {
        guard !isBusy else { return }
        await recheckSetup()
        if !Task.isCancelled, allComplete { onVerified() }
    }

    func recheckSetup() async {
        guard !isBusy, !Task.isCancelled else { return }
        isBusy = true
        defer { isBusy = false }
        await updateSetupStatus()
    }

    private func updateSetupStatus() async {
        do {
            let status = try await client.hookStatus(agent: .codex)
            if !status.path.isEmpty { hooksJSONPath = status.path }
            hookEntries = status.entries
            hooksInstalled = status.state == .installed
            hooksErrorMessage = status.state == .unsupported
                ? CodexHooksError.hooksUnsupported(hooksJSONPath).errorDescription
                : nil
        } catch {
            hookEntries = []
            hooksInstalled = false
            hooksErrorMessage = error.localizedDescription
        }
        refreshConfigStatus()
    }

    private func refreshConfigStatus() {
        refreshSharedAppServer()
        featureFlagEnabled = CodexHooksInstaller.isFeatureFlagEnabled(at: configTOMLPath)
        enabledInCodex = CodexHooksInstaller.isEnabledInCodex(
            at: configTOMLPath,
            hooksJSONPath: hooksJSONPath,
            hooksInstalled: hooksInstalled,
            entries: hookEntries
        )
    }

    func initializePermissionEventPreference(defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: AppStorageKeys.codexIgnorePermissionEvents) == nil,
              CodexHooksInstaller.isAutoReviewEnabled(at: configTOMLPath) else {
            return
        }
        defaults.set(true, forKey: AppStorageKeys.codexIgnorePermissionEvents)
    }

    func installHooks() {
        run {
            await CodexHooksInstaller.installHooks(client: self.client)
        }
    }

    func enableFlag() {
        run {
            do {
                try CodexHooksInstaller.enableFeatureFlag(at: self.configTOMLPath)
                return nil
            } catch {
                return error.localizedDescription
            }
        }
    }

    func enableInCodex() {
        run {
            // Re-read the registration first: an install that ran since the last refresh can
            // have moved the group index the trust key is built from.
            await self.updateSetupStatus()
            if let error = self.hooksErrorMessage { return error }
            guard !Task.isCancelled else { return nil }
            do {
                try CodexHooksInstaller.enableInCodex(
                    at: self.configTOMLPath, hooksJSONPath: self.hooksJSONPath, entries: self.hookEntries
                )
                return nil
            } catch {
                return error.localizedDescription
            }
        }
    }

    private func run(action: @escaping @MainActor () async -> String?) {
        guard !isBusy else { return }
        isBusy = true
        hooksErrorMessage = nil
        Task {
            defer { isBusy = false }
            let failure = await action()
            guard !Task.isCancelled else { return }
            await updateSetupStatus()
            if let failure { hooksErrorMessage = failure }
        }
    }

    func disableSharedAppServer() {
        setSharedAppServerEnabled(false)
    }

    func toggleSharedAppServer() {
        setSharedAppServerEnabled(sharedAppServerDisabled)
    }

    private func setSharedAppServerEnabled(_ enabled: Bool) {
        do {
            try CodexHooksInstaller.setSharedAppServerEnabled(enabled, at: configTOMLPath)
            refreshConfigStatus()
        } catch {
            refreshConfigStatus()
            sharedAppServerErrorMessage = error.localizedDescription
        }
    }
}
