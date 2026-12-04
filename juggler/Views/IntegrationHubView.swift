//
//  IntegrationHubView.swift
//  Juggler
//

import SwiftUI

struct IntegrationHubView: View {
    let onContinue: () -> Void

    @AppStorage(AppStorageKeys.iterm2Enabled) private var iterm2Enabled = true
    @AppStorage(AppStorageKeys.kittyEnabled) private var kittyEnabled = false
    @AppStorage(AppStorageKeys.wezTermEnabled) private var wezTermEnabled = false
    @AppStorage(AppStorageKeys.codexEnabled) private var codexEnabled = false
    @AppStorage(AppStorageKeys.antigravityEnabled) private var antigravityEnabled = false

    @State private var showingITerm2Setup = false
    @State private var showingKittySetup = false
    @State private var showingWezTermSetup = false
    @State private var showingTmuxSetup = false
    @State private var showingClaudeCodeSetup = false
    @State private var showingOpenCodeSetup = false
    @State private var showingCodexSetup = false
    @State private var showingPiSetup = false
    @State private var showingAntigravitySetup = false
    @State private var hookAgentSetup: HookAgentSetup?

    @Bindable var progress: IntegrationSetupProgress

    @State private var showingIncompleteAlert = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 16) {
                    Image(systemName: "puzzlepiece.extension.fill")
                        .font(.system(size: 50))
                        .foregroundStyle(.tint)

                    Text("Set Up Integrations")
                        .font(.title)
                        .fontWeight(.bold)

                    Text("Select the terminals you use. You can configure multiple.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)

                    VStack(spacing: 8) {
                        Text("Terminals")
                            .font(.headline)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        IntegrationCard(
                            icon: "terminal.fill",
                            title: "iTerm2",
                            description: "macOS terminal with Python API",
                            isConfigured: progress.iterm2,
                            action: { showingITerm2Setup = true }
                        )

                        IntegrationCard(
                            icon: "cat.fill",
                            title: "Kitty",
                            description: "GPU-accelerated terminal with remote control",
                            isConfigured: progress.kitty,
                            action: { showingKittySetup = true }
                        )

                        IntegrationCard(
                            icon: "w.square.fill",
                            title: "WezTerm",
                            description: "GPU-accelerated terminal, controlled via wezterm cli",
                            isConfigured: progress.wezTerm,
                            action: { showingWezTermSetup = true }
                        )
                    }

                    VStack(spacing: 8) {
                        Text("Multiplexer (Optional)")
                            .font(.headline)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        IntegrationCard(
                            icon: "rectangle.split.3x1",
                            title: "tmux",
                            description: "Env forwarding for terminal session tracking",
                            isConfigured: progress.tmux,
                            action: { showingTmuxSetup = true }
                        )
                    }

                    VStack(spacing: 8) {
                        Text("Agents")
                            .font(.headline)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        IntegrationCard(
                            icon: "brain",
                            title: "Claude Code",
                            description: "Install hooks for session tracking",
                            isConfigured: progress.claudeCode,
                            action: { showingClaudeCodeSetup = true }
                        )

                        IntegrationCard(
                            icon: "hammer",
                            title: "OpenCode",
                            description: "Install plugin for session tracking",
                            isConfigured: progress.openCode,
                            action: { showingOpenCodeSetup = true }
                        )

                        IntegrationCard(
                            icon: "barcode",
                            title: "Codex",
                            description: "Install hooks for session tracking",
                            isConfigured: progress.codex,
                            action: { showingCodexSetup = true }
                        )

                        IntegrationCard(
                            icon: "circle.hexagongrid",
                            title: "Pi",
                            description: "Install extension for session tracking",
                            isConfigured: progress.pi,
                            action: { showingPiSetup = true }
                        )

                        ForEach(HookAgentSetup.all) { setup in
                            IntegrationCard(
                                icon: setup.icon,
                                title: setup.title,
                                description: setup.cardDescription,
                                isConfigured: progress.hookAgents.contains(setup.agent),
                                action: { hookAgentSetup = setup }
                            )
                        }

                        IntegrationCard(
                            icon: "arrow.up.circle",
                            title: "Antigravity",
                            description: "Install hooks for session tracking (experimental)",
                            isConfigured: progress.antigravity,
                            action: { showingAntigravitySetup = true }
                        )
                    }
                }
                .padding()
            }

            Divider()

            Button("Continue") {
                if progress.isComplete {
                    onContinue()
                } else {
                    showingIncompleteAlert = true
                }
            }
            .buttonStyle(.borderedProminent)
            .padding()
        }
        .alert("Incomplete Setup", isPresented: $showingIncompleteAlert) {
            Button("Go Back", role: .cancel) {}
            Button("Continue Anyway", role: .destructive) {
                onContinue()
            }
        } message: {
            Text("Juggler needs at least one terminal and one agent integration to function correctly.")
        }
        .sheet(isPresented: $showingITerm2Setup) {
            ITerm2SetupView(isConfigured: $progress.iterm2, isEnabled: $iterm2Enabled)
                .frame(width: 540, height: 480)
        }
        .sheet(isPresented: $showingKittySetup) {
            KittySetupView(isConfigured: $progress.kitty, isEnabled: $kittyEnabled)
                .frame(width: 540, height: 540)
        }
        .sheet(isPresented: $showingWezTermSetup) {
            WezTermSetupView(isConfigured: $progress.wezTerm, isEnabled: $wezTermEnabled)
                .frame(width: 540, height: 460)
        }
        .sheet(isPresented: $showingTmuxSetup) {
            TmuxSetupView(isConfigured: $progress.tmux)
                .frame(width: 540, height: 420)
        }
        .sheet(isPresented: $showingClaudeCodeSetup) {
            ClaudeCodeSetupView(isConfigured: $progress.claudeCode)
                .frame(width: 540, height: 420)
        }
        .sheet(isPresented: $showingOpenCodeSetup) {
            OpenCodeSetupView(isConfigured: $progress.openCode)
                .frame(width: 540, height: 420)
        }
        .sheet(isPresented: $showingCodexSetup) {
            CodexSetupView(isConfigured: $progress.codex, isEnabled: $codexEnabled)
                .frame(width: 640, height: 640)
        }
        .sheet(isPresented: $showingPiSetup) {
            PiSetupView(isConfigured: $progress.pi)
                .frame(width: 540, height: 420)
        }
        .sheet(item: $hookAgentSetup) { setup in
            HookAgentSetupView(setup: setup, isConfigured: hookAgentConfigured(setup.agent))
                .frame(width: 540, height: 420)
        }
        .sheet(isPresented: $showingAntigravitySetup) {
            AntigravitySetupView(isConfigured: $progress.antigravity, isEnabled: $antigravityEnabled)
                .frame(width: 540, height: 460)
        }
    }
}

extension IntegrationHubView {
    private func hookAgentConfigured(_ agent: HooklinesinkerAgent) -> Binding<Bool> {
        Binding(
            get: { progress.hookAgents.contains(agent) },
            set: { isConfigured in
                if isConfigured {
                    progress.hookAgents.insert(agent)
                } else {
                    progress.hookAgents.remove(agent)
                }
            }
        )
    }
}

struct IntegrationCard: View {
    let icon: String
    let title: String
    let description: String
    let isConfigured: Bool
    var isDisabled: Bool = false
    var isAlwaysEnabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title2)
                    .frame(width: 30)
                    .foregroundStyle(isDisabled ? .secondary : .primary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .fontWeight(.medium)
                        .foregroundStyle(isDisabled ? .secondary : .primary)
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isConfigured {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else if isAlwaysEnabled {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green.opacity(0.5))
                } else if isDisabled {
                    Text("Coming Soon")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: "chevron.right")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .background(Color.secondary.opacity(0.08))
            .cornerRadius(8)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }
}

// MARK: - iTerm2 Setup

struct ITerm2SetupView: View {
    @Binding var isConfigured: Bool
    @Binding var isEnabled: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var runtimeInstalled = false
    @State private var isITerm2Running = false
    @State private var pollTimer: Timer?
    @State private var checkFailure: CheckFailure?

    enum CheckFailure: Equatable {
        case automationDenied
        case noResponse
        case failed(String)

        init(errorNumber: Int?, errorMessage: String?) {
            if errorNumber == Int(errAEEventNotPermitted) {
                self = .automationDenied
            } else if let errorMessage {
                self = .failed(errorMessage)
            } else {
                self = .noResponse
            }
        }

        var message: String {
            switch self {
            case .automationDenied: "Juggler isn't allowed to control iTerm2. Allow it in Automation settings."
            case .noResponse:
                "iTerm2 didn't respond. Check that the Python runtime is installed and the Python API is enabled."
            case let .failed(detail): "Check failed: \(detail)"
            }
        }
    }

    var body: some View {
        VStack(spacing: 16) {
            Text("iTerm2 Setup")
                .font(.title2)
                .fontWeight(.bold)

            VStack(alignment: .leading, spacing: 16) {
                SetupStep(
                    number: 1,
                    isComplete: runtimeInstalled,
                    title: "Install Python Runtime",
                    detail: "iTerm2 → Scripts → Manage → Install Python Runtime"
                )

                SetupStep(
                    number: 2,
                    isComplete: runtimeInstalled,
                    title: "Enable Python API",
                    detail: "iTerm2 → Settings → General → Magic → Enable Python API"
                )

                SetupStep(
                    number: 3,
                    isComplete: runtimeInstalled,
                    title: "Grant Automation Permission",
                    detail: "Click \"Check\" below - macOS will prompt for access"
                )
            }
            .padding()
            .background(Color.secondary.opacity(0.1))
            .cornerRadius(8)

            if let checkFailure {
                Text(checkFailure.message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                if checkFailure == .automationDenied {
                    Button("Open Automation Settings") {
                        NSWorkspace.shared.open(SystemSettingsURL.automation)
                    }
                }
            }

            if isITerm2Running {
                Button("Check") {
                    checkRuntime()
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("Open iTerm2") {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.googlecode.iterm2") {
                        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                    }
                }
                .buttonStyle(.borderedProminent)
            }

            Spacer()

            if runtimeInstalled {
                Button("Done") {
                    isConfigured = true
                    isEnabled = true
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("Cancel") {
                    dismiss()
                }
            }
        }
        .padding()
        .onAppear {
            checkITerm2Running()
            pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { _ in
                Task { @MainActor in
                    checkITerm2Running()
                }
            }
        }
        .onDisappear {
            pollTimer?.invalidate()
            pollTimer = nil
        }
    }

    private func checkITerm2Running() {
        isITerm2Running = NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == "com.googlecode.iterm2"
        }
    }

    private func checkRuntime() {
        let script = """
        tell application "iTerm2" to request cookie and key for app named "Juggler"
        """

        Task {
            let outcome = await Task.detached { () -> (succeeded: Bool, errorNumber: Int?, errorMessage: String?) in
                var error: NSDictionary?
                let result = NSAppleScript(source: script)?.executeAndReturnError(&error)
                return (
                    error == nil && result?.stringValue != nil,
                    error?[NSAppleScript.errorNumber] as? Int,
                    error?[NSAppleScript.errorMessage] as? String
                )
            }.value
            runtimeInstalled = outcome.succeeded
            checkFailure = outcome.succeeded
                ? nil
                : CheckFailure(errorNumber: outcome.errorNumber, errorMessage: outcome.errorMessage)
            if let checkFailure {
                AccessibilityNotification.Announcement(checkFailure.message).post()
            }
        }
    }
}

// MARK: - WezTerm Setup

struct WezTermSetupView: View {
    @Binding var isConfigured: Bool
    @Binding var isEnabled: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var isInstalled = false
    @State private var cliFound = false

    private var ready: Bool { isInstalled && cliFound }

    var body: some View {
        VStack(spacing: 16) {
            Text("WezTerm Setup")
                .font(.title2)
                .fontWeight(.bold)

            Text(
                "WezTerm needs no extra setup — Juggler controls it through the wezterm CLI. Highlighting and focus-sync aren't available for WezTerm."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: 16) {
                SetupStep(
                    isComplete: isInstalled,
                    title: "WezTerm Installed",
                    detail: "WezTerm.app found on this Mac"
                )

                SetupStep(
                    isComplete: cliFound,
                    title: "wezterm CLI Available",
                    detail: "Found the wezterm binary Juggler uses to activate panes"
                )
            }
            .padding()
            .background(Color.secondary.opacity(0.1))
            .cornerRadius(8)

            if !ready {
                Button("Re-check") { refresh() }
                    .buttonStyle(.borderedProminent)
                Text("Install WezTerm (and ensure the wezterm CLI is on your PATH), then re-check.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Spacer()

            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Done") {
                    isConfigured = true
                    isEnabled = true
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!ready)
            }
        }
        .padding()
        .onAppear { refresh() }
    }

    private func refresh() {
        isInstalled = NSWorkspace.shared
            .urlForApplication(withBundleIdentifier: "com.github.wez.wezterm") != nil
        // Use the bridge's own resolution (fixed paths + PATH) so a PATH-only install isn't
        // reported missing and the Done button isn't wrongly disabled.
        cliFound = WezTermBridge.locateCLI() != nil
    }
}

// MARK: - tmux Setup

struct TmuxSetupView: View {
    @Binding var isConfigured: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var envConfigured = false
    @State private var isConfiguring = false
    @State private var configError: String?

    private var tmuxConfPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".tmux.conf").path
    }

    private let updateEnvironmentLine =
        "set-option -ga update-environment ' ITERM_SESSION_ID KITTY_WINDOW_ID KITTY_LISTEN_ON KITTY_PID WEZTERM_PANE'"

    var body: some View {
        VStack(spacing: 16) {
            Text("tmux Setup")
                .font(.title2)
                .fontWeight(.bold)

            Text(
                "Juggler needs terminal env vars forwarded into tmux sessions so it can identify which terminal each session runs in."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: 16) {
                SetupStep(
                    number: 1,
                    isComplete: envConfigured,
                    title: "Add update-environment to ~/.tmux.conf",
                    detail: "Forwards ITERM_SESSION_ID, KITTY_WINDOW_ID, KITTY_LISTEN_ON, KITTY_PID, and WEZTERM_PANE into tmux sessions"
                )
            }
            .padding()
            .background(Color.secondary.opacity(0.1))
            .cornerRadius(8)

            if let error = configError {
                Text(error)
                    .foregroundStyle(.red)
                    .font(.caption)
            }

            if !envConfigured {
                Button("Add to ~/.tmux.conf") {
                    configureTmux()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isConfiguring)

                Text("Restart tmux after changes for them to take effect.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if envConfigured {
                Button("Done") {
                    isConfigured = true
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("Cancel") {
                    dismiss()
                }
            }
        }
        .padding()
        .onAppear {
            checkTmuxConfigured()
        }
    }

    private func checkTmuxConfigured() {
        guard FileManager.default.fileExists(atPath: tmuxConfPath),
              let contents = try? String(contentsOfFile: tmuxConfPath, encoding: .utf8)
        else {
            envConfigured = false
            return
        }
        envConfigured = TmuxConfigValidator.isConfigured(contents: contents)
    }

    private func configureTmux() {
        isConfiguring = true
        configError = ConfigFileWriter.appendLine(
            updateEnvironmentLine,
            toFileAt: tmuxConfPath,
            duplicateCheck: .exactMatch
        )
        checkTmuxConfigured()
        isConfiguring = false
    }
}

// MARK: - Claude Code Setup

struct ClaudeCodeSetupView: View {
    @Binding var isConfigured: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var isInstalling = false
    @State private var isInstalled = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 16) {
            Text("Claude Code Setup")
                .font(.title2)
                .fontWeight(.bold)

            Text(
                "Juggler needs to register hooks in ~/.claude/settings.json to detect when Claude Code sessions become idle or need input."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: 16) {
                SetupStep(
                    number: 1,
                    isComplete: isInstalled,
                    title: "Install Hooks",
                    detail: "Registers Juggler's hook events in ~/.claude/settings.json"
                )
            }
            .padding()
            .background(Color.secondary.opacity(0.1))
            .cornerRadius(8)

            if isInstalled {
                Label("Hooks Installed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else if let error = errorMessage {
                Text(error)
                    .foregroundStyle(.red)
                    .font(.caption)
            }

            if !isInstalled {
                Button("Install Hooks") {
                    installHooks()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isInstalling)
            }

            Spacer()

            if isInstalled {
                Button("Done") {
                    isConfigured = true
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("Cancel") {
                    dismiss()
                }
            }
        }
        .padding()
        .task {
            isInstalled = await HooklinesinkerClient.shared.isInstalled(agent: .claude)
        }
    }

    private func installHooks() {
        isInstalling = true
        errorMessage = nil

        Task {
            if let error = await ScriptInstaller.installHooks() {
                errorMessage = error
            }
            isInstalled = await HooklinesinkerClient.shared.isInstalled(agent: .claude)
            isInstalling = false
        }
    }
}

// MARK: - OpenCode Setup

struct OpenCodeSetupView: View {
    @Binding var isConfigured: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var isInstalling = false
    @State private var isInstalled = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 16) {
            Text("OpenCode Setup")
                .font(.title2)
                .fontWeight(.bold)

            Text(
                "Juggler needs to install a plugin for OpenCode to detect when sessions become idle or need input."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: 16) {
                SetupStep(
                    number: 1,
                    isComplete: isInstalled,
                    title: "Install Plugin",
                    detail: "Adds hooklinesinker-opencode.ts to the OpenCode plugins directory"
                )
            }
            .padding()
            .background(Color.secondary.opacity(0.1))
            .cornerRadius(8)

            if isInstalled {
                Label("Plugin Installed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else if let error = errorMessage {
                Text(error)
                    .foregroundStyle(.red)
                    .font(.caption)
            }

            if !isInstalled {
                Button("Install Plugin") {
                    installPlugin()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isInstalling)
            }

            Spacer()

            if isInstalled {
                Button("Done") {
                    isConfigured = true
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("Cancel") {
                    dismiss()
                }
            }
        }
        .padding()
        .task {
            isInstalled = await HooklinesinkerClient.shared.isInstalled(agent: .opencode)
        }
    }

    private func installPlugin() {
        isInstalling = true
        errorMessage = nil

        Task {
            do {
                try await OpenCodePluginInstaller.install()
            } catch {
                errorMessage = error.localizedDescription
            }
            isInstalled = await HooklinesinkerClient.shared.isInstalled(agent: .opencode)
            isInstalling = false
        }
    }
}

// MARK: - Pi Setup

struct PiSetupView: View {
    @Binding var isConfigured: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var isInstalling = false
    @State private var isInstalled = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 16) {
            Text("Pi Setup")
                .font(.title2)
                .fontWeight(.bold)

            Text(
                "Juggler installs an extension for Pi to detect when sessions become idle, start working, or compact."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: 16) {
                SetupStep(
                    number: 1,
                    isComplete: isInstalled,
                    title: "Install Extension",
                    detail: "Adds hooklinesinker-pi.ts to Pi's extensions directory (~/.pi/agent/extensions/)"
                )
            }
            .padding()
            .background(Color.secondary.opacity(0.1))
            .cornerRadius(8)

            if isInstalled {
                Label("Extension Installed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Restart Pi or run /reload for it to take effect.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let error = errorMessage {
                Text(error)
                    .foregroundStyle(.red)
                    .font(.caption)
            }

            if !isInstalled {
                Button("Install Extension") {
                    installExtension()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isInstalling)
            }

            Spacer()

            if isInstalled {
                Button("Done") {
                    isConfigured = true
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("Cancel") {
                    dismiss()
                }
            }
        }
        .padding()
        .task {
            isInstalled = await HooklinesinkerClient.shared.isInstalled(agent: .pi)
        }
    }

    private func installExtension() {
        isInstalling = true
        errorMessage = nil

        Task {
            do {
                try await PiExtensionInstaller.install()
            } catch {
                errorMessage = error.localizedDescription
            }
            isInstalled = await HooklinesinkerClient.shared.isInstalled(agent: .pi)
            isInstalling = false
        }
    }
}

// MARK: - Codex Setup

struct CodexSetupView: View {
    @Binding var isConfigured: Bool
    @Binding var isEnabled: Bool
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppStorageKeys.codexIgnorePermissionEvents) private var codexIgnorePermissionEvents = false
    @State private var controller = CodexSetupController()
    @State private var showsManualInstructions = false
    @State private var copiedConfig = false
    @State private var isFinishing = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Set up Codex")
                        .font(.title.bold())
                        .accessibilityAddTraits(.isHeader)

                    setupSteps
                        .disabled(isFinishing)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .scrollBounceBehavior(.basedOnSize)

            Divider()

            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if controller.isBusy || isFinishing {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Updating Codex setup")
                }
                recheckSetupButton
                    .disabled(controller.isBusy || isFinishing)
                Button("Done") { isFinishing = true }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!controller.allComplete || controller.isBusy || isFinishing)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .onAppear {
            controller.initializePermissionEventPreference()
            controller.refresh()
        }
        .onDisappear(perform: controller.cancelStatusCheck)
        .task(id: isFinishing) {
            guard isFinishing else { return }
            defer { isFinishing = false }
            await controller.finishSetup {
                isConfigured = true
                isEnabled = true
                dismiss()
            }
        }
    }

    private var setupSteps: some View {
        VStack(alignment: .leading, spacing: 9) {
            numberedStep(1, complete: controller.sharedAppServerDisabled) {
                trackingStep
            }

            Divider()
            hookRow(2, title: "Install hooks", detail: "Let Codex notify Juggler about session activity.",
                    complete: controller.hooksInstalled,
                    button: controller.hooksInstalled ? "Reinstall Hooks" : "Install Hooks",
                    action: controller.installHooks)
            Divider()
            hookRow(3, title: "Enable hook events", detail: "Turn on hooks in your Codex settings.",
                    complete: controller.featureFlagEnabled,
                    button: controller.featureFlagEnabled ? "Re-apply Flag" : "Enable Hooks",
                    action: controller.enableFlag)
            Divider()
            hookRow(4,
                    title: "Trust the hooks",
                    detail: "Trust Hooks skips Codex’s review. To review first, use `/hooks` in Codex, then click Recheck.",
                    complete: controller.enabledInCodex,
                    button: controller.enabledInCodex ? "Re-apply Trust" : "Trust Hooks",
                    action: controller.enableInCodex)

            if let error = controller.hooksErrorMessage { setupError(error) }
            Divider()
            optionalSettings
                .padding(.leading, 32)
        }
        .padding(16)
        .background(.background.secondary, in: .rect(cornerRadius: 10))
    }

    private func numberedStep(_ number: Int, complete: Bool, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: complete ? "checkmark.circle.fill" : "\(number).circle")
                .font(.title3)
                .foregroundStyle(complete ? Color.green : Color.secondary)
                .frame(width: 22)
                .accessibilityLabel("Step \(number), \(complete ? "complete" : "not complete")")
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var trackingStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Track each terminal pane separately")
                .font(.headline)
            if controller.sharedAppServerDisabled {
                Text("The shared server is off in your global Codex settings.")
            } else {
                Text(
                    "By default, Codex 0.157 and later share a background process that reports one terminal for every pane. Turn off this shared server so Juggler can tell new sessions apart."
                )
                .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Turning it off disables messaging between Codex sessions.")
                            .fontWeight(.semibold)
                        Text("Need `codex queue`? Choose Cancel to keep the shared server.")
                    }
                }
                .foregroundStyle(.primary)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.13), in: .rect(cornerRadius: 6))

                HStack(spacing: 10) {
                    Button("Disable Shared Server", action: controller.disableSharedAppServer)
                        .buttonStyle(.borderedProminent)
                    Button("Manual Instructions…") {
                        copiedConfig = false
                        showsManualInstructions = true
                    }
                    .popover(isPresented: $showsManualInstructions) { manualInstructions }
                }
                .controlSize(.large)
            }

            if let error = controller.sharedAppServerErrorMessage { setupError(error) }
        }
    }

    private var manualInstructions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Turn off the shared server manually")
                .font(.headline)
            Text("Open `~/.codex/config.toml`. Under `[features]`, add or replace this line:")
            HStack {
                Text(CodexHooksInstaller.disableSharedAppServerLine)
                    .monospaced()
                    .textSelection(.enabled)
                Spacer()
                Button(copiedConfig ? "Copied" : "Copy Config") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    copiedConfig = pasteboard.setString(
                        CodexHooksInstaller.disableSharedAppServerLine,
                        forType: .string
                    )
                }
            }
            .padding(8)
            .background(.background.secondary, in: .rect(cornerRadius: 6))
            Text(
                "Use the existing `[features]` table, even if it’s empty. If you use `features = { … }` or `features.name = …`, move those entries into one table. Add a new header only if `features` isn’t defined. Save, then recheck."
            )
            HStack {
                Button("Close") { showsManualInstructions = false }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Recheck Setting") {
                    showsManualInstructions = false
                    controller.refreshSharedAppServer()
                }
            }
        }
        .frame(width: 350)
        .padding(16)
    }

    private var recheckSetupButton: some View {
        Button("Recheck") {
            copiedConfig = false
            controller.refresh()
        }
        .accessibilityLabel("Recheck Codex setup")
    }

    private var optionalSettings: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Optional Settings")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Toggle("Ignore Codex permission events", isOn: $codexIgnorePermissionEvents)
            Text("Hides both Auto Review alerts and manual approval prompts in Juggler.")
                .font(.callout)
        }
    }

    private func setupError(_ error: String) -> some View {
        Text(error)
            .foregroundStyle(.red)
            .font(.caption)
            .textSelection(.enabled)
    }

    private func hookRow(
        _ number: Int, title: LocalizedStringKey, detail: LocalizedStringKey,
        complete: Bool, button: LocalizedStringKey, action: @escaping () -> Void
    ) -> some View {
        numberedStep(number, complete: complete) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(button, action: action)
                    .disabled(!controller.sharedAppServerDisabled || controller.isBusy)
            }
        }
    }
}

// MARK: - Antigravity Setup

struct AntigravitySetupView: View {
    @Binding var isConfigured: Bool
    @Binding var isEnabled: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var controller = AntigravitySetupController()

    var body: some View {
        VStack(spacing: 16) {
            Text("Antigravity Setup")
                .font(.title2)
                .fontWeight(.bold)

            Text(
                "Juggler installs hooks for the Antigravity CLI (agy). No feature flag or trust step — Antigravity picks them up on its next run."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: 16) {
                SetupStep(
                    number: 1,
                    isComplete: controller.hooksInstalled,
                    title: "Install Hooks",
                    detail: "Adds notify.sh to ~/.gemini/hooks/juggler/ and registers it in ~/.gemini/config/hooks.json"
                )
            }
            .padding()
            .background(Color.secondary.opacity(0.1))
            .cornerRadius(8)

            Text(
                "Antigravity has no permission or compaction events, so those states won't show for agy sessions. Requires Antigravity CLI 1.0.8+."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)

            if let error = controller.errorMessage {
                Text(error)
                    .foregroundStyle(.red)
                    .font(.caption)
            }

            Button(controller.hooksInstalled ? "Reinstall Hooks" : "Install Hooks") {
                controller.installHooks()
            }
            .buttonStyle(.borderedProminent)
            .disabled(controller.isInstallingHooks)

            Spacer()

            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Done") {
                    isConfigured = true
                    isEnabled = true
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!controller.allComplete)
            }
        }
        .padding()
        .onAppear {
            controller.refresh()
        }
    }
}

struct SetupStep: View {
    let number: Int?
    let isComplete: Bool
    let title: String
    let detail: String

    /// Numbered step style (shows "1.", "2." when incomplete)
    init(number: Int, isComplete: Bool, title: String, detail: String) {
        self.number = number
        self.isComplete = isComplete
        self.title = title
        self.detail = detail
    }

    /// Check style (shows xmark when incomplete, no number)
    init(isComplete: Bool, title: String, detail: String) {
        number = nil
        self.isComplete = isComplete
        self.title = title
        self.detail = detail
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if isComplete {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else if let number {
                Text("\(number).")
                    .fontWeight(.bold)
            } else {
                Image(systemName: "xmark.circle")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .fontWeight(.medium)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

@MainActor
@Observable
final class IntegrationSetupProgress {
    var iterm2 = false
    var kitty = false
    var wezTerm = false
    var tmux = false
    var claudeCode = false
    var openCode = false
    var codex = false
    var pi = false
    var antigravity = false
    var hookAgents: Set<HooklinesinkerAgent> = []

    var hasAnyTerminal: Bool {
        iterm2 || kitty || wezTerm
    }

    var hasAnyAgent: Bool {
        claudeCode || openCode || codex || pi || !hookAgents.isEmpty || antigravity
    }

    var isComplete: Bool {
        hasAnyTerminal && hasAnyAgent
    }
}
