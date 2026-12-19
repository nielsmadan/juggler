import CoreGraphics
@testable import Juggler
import Testing

@Suite("Setup progress")
@MainActor
struct SetupProgressTests {
    private func progress(_ configure: (IntegrationSetupProgress) -> Void) -> IntegrationSetupProgress {
        let progress = IntegrationSetupProgress()
        configure(progress)
        return progress
    }

    @Test func integrationSetupNeedsATerminalAndAnAgent() {
        #expect([
            progress { $0.iterm2 = true; $0.claudeCode = true }.isComplete,
            progress { $0.kitty = true; $0.hookAgents = [.claude] }.isComplete,
            progress { $0.iterm2 = true }.isComplete,
            progress { $0.codex = true }.isComplete
        ] == [true, true, false, false])
    }

    @Test func kittyConnectionTestNeedsAllThreeSteps() {
        let ready = KittyConfigParser.Status(
            remoteControlEnabled: true,
            listenOnConfigured: true,
            watcherInstalled: true
        )
        let noWatcher = KittyConfigParser.Status(
            remoteControlEnabled: true,
            listenOnConfigured: true,
            watcherInstalled: false
        )
        #expect(KittySetupController.canTestConnection(ready))
        #expect(KittySetupController.canTestConnection(noWatcher) == false)
    }

    @Test func settingsSizeDoesNotGrowWithTheDisplay() {
        let size = SettingsLayout.initialContentSize(screenVisibleSize: CGSize(width: 1280, height: 800))
        #expect(SettingsLayout.initialContentSize(screenVisibleSize: CGSize(width: 2560, height: 1440)) == size)
    }

    @Test func settingsFitSmallerDisplays() {
        let size = SettingsLayout.initialContentSize(screenVisibleSize: CGSize(width: 680, height: 560))
        #expect(size == CGSize(width: 680, height: 520))
    }

    @Test func settingsKeepTheirMinimumContentSize() {
        let size = SettingsLayout.initialContentSize(screenVisibleSize: CGSize(width: 440, height: 380))
        #expect(size == SettingsLayout.minimumContentSize)
    }

    @Test func settingsWithoutAScreenUseTheirDefaultSize() {
        let size = SettingsLayout.initialContentSize(screenVisibleSize: CGSize(width: 1280, height: 800))
        #expect(SettingsLayout.initialContentSize(screenVisibleSize: nil) == size)
    }
}
