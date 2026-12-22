import Foundation
@testable import Juggler
import Testing

@Suite("IntegrationSync")
@MainActor
struct IntegrationSyncTests {
    // MARK: - contentsAreStale

    @Test func contentsAreStale_identicalContent_false() {
        let data = Data("same".utf8)
        #expect(IntegrationSync.contentsAreStale(installed: data, bundled: data) == false)
    }

    @Test func contentsAreStale_differentContent_true() {
        #expect(
            IntegrationSync.contentsAreStale(installed: Data("old".utf8), bundled: Data("new".utf8)) == true
        )
    }

    @Test func contentsAreStale_missingInstalled_false() {
        // Can't read the installed file → don't reinstall on a guess.
        #expect(IntegrationSync.contentsAreStale(installed: nil, bundled: Data("new".utf8)) == false)
    }

    @Test func contentsAreStale_missingBundled_false() {
        #expect(IntegrationSync.contentsAreStale(installed: Data("old".utf8), bundled: nil) == false)
    }

    // MARK: - isStale (file-existence guard)

    @Test func isStale_notInstalled_false() {
        // A path that doesn't exist means the integration was never installed — nothing to heal.
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("juggler-nonexistent-\(UUID().uuidString).sh").path
        #expect(IntegrationSync.isStale(installedPath: missing, bundledResource: "notify", ext: "sh") == false)
    }

    // MARK: - needsReinstall

    @Test func needsReinstall_drifted_true() {
        #expect(IntegrationSync.needsReinstall(state: .drifted))
    }

    // A user who never installed this agent's hooks must not have them installed uninvited on
    // the next launch.
    @Test func needsReinstall_missing_false() {
        #expect(IntegrationSync.needsReinstall(state: .missing) == false)
    }

    @Test func needsReinstall_installed_false() {
        #expect(IntegrationSync.needsReinstall(state: .installed) == false)
    }

    // A config shape hooklinesinker refuses to edit must not be rewritten behind the user's back.
    @Test func needsReinstall_unsupported_false() {
        #expect(IntegrationSync.needsReinstall(state: .unsupported) == false)
    }

    // MARK: - migrateLegacyAntigravityHooks & installAgentHooks

    private func makeAntigravityFixture(
        hooksJSON: String? = nil,
        createScript: Bool = false
    ) throws -> (dir: URL, paths: AntigravityLegacyHooks.Paths) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("juggler-sync-agy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let paths = AntigravityLegacyHooks.Paths(
            hooksDirectory: dir.appendingPathComponent("hooks/juggler").path,
            hooksJSONPath: dir.appendingPathComponent("hooks.json").path
        )
        if createScript {
            try FileManager.default.createDirectory(atPath: paths.hooksDirectory, withIntermediateDirectories: true)
            try "#!/bin/sh\n".write(toFile: paths.notifyScriptPath, atomically: true, encoding: .utf8)
        }
        if let hooksJSON {
            try hooksJSON.write(toFile: paths.hooksJSONPath, atomically: true, encoding: .utf8)
        }
        return (dir, paths)
    }

    @Test func migrateLegacyAntigravityHooks_skipsWhenNoLegacyHooksExist() async throws {
        let (dir, paths) = try makeAntigravityFixture()
        defer { try? FileManager.default.removeItem(at: dir) }

        let stub = try HooklinesinkerStub.make()
        defer { stub.remove() }

        await IntegrationSync.migrateLegacyAntigravityHooks(client: stub.client, paths: paths)

        #expect(stub.recordedArguments.isEmpty)
    }

    @Test func migrateLegacyAntigravityHooks_cleansOrphanedScriptWithoutInstalling() async throws {
        let (dir, paths) = try makeAntigravityFixture(createScript: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let stub = try HooklinesinkerStub.make()
        defer { stub.remove() }

        await IntegrationSync.migrateLegacyAntigravityHooks(client: stub.client, paths: paths)

        #expect(stub.recordedArguments.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: paths.notifyScriptPath))
    }

    @Test func migrateLegacyAntigravityHooks_installsAndCleansUpOnSuccess() async throws {
        let (dir, paths) = try makeAntigravityFixture(
            hooksJSON: #"{"juggler":{"Stop":[]},"hooklinesinker":{"Stop":[]}}"#,
            createScript: true
        )
        defer { try? FileManager.default.removeItem(at: dir) }

        let stub = try HooklinesinkerStub.make()
        defer { stub.remove() }

        await IntegrationSync.migrateLegacyAntigravityHooks(client: stub.client, paths: paths)

        #expect(stub.recordedArguments == [["hooks", "install", "--agent", "antigravity"]])
        #expect(!AntigravityLegacyHooks.hasLegacyArtifacts(paths: paths))
        let data = try Data(contentsOf: URL(fileURLWithPath: paths.hooksJSONPath))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(root["hooklinesinker"] != nil)
    }

    @Test func migrateLegacyAntigravityHooks_preservesLegacyHooksWhenInstallFails() async throws {
        let (dir, paths) = try makeAntigravityFixture(
            hooksJSON: #"{"juggler":{"Stop":[]}}"#,
            createScript: true
        )
        defer { try? FileManager.default.removeItem(at: dir) }

        let stub = try HooklinesinkerStub.make(stderr: "install failed", status: 1)
        defer { stub.remove() }

        await IntegrationSync.migrateLegacyAntigravityHooks(client: stub.client, paths: paths)

        #expect(stub.recordedArguments == [["hooks", "install", "--agent", "antigravity"]])
        #expect(FileManager.default.fileExists(atPath: paths.notifyScriptPath))
        #expect(AntigravityLegacyHooks.hasRegisteredLegacyHooks(paths: paths))
    }

    @Test func installAgentHooks_surfacesLegacyCleanupErrorForAntigravity() async throws {
        let (dir, paths) = try makeAntigravityFixture(hooksJSON: "{invalid json", createScript: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let stub = try HooklinesinkerStub.make()
        defer { stub.remove() }

        let error = await IntegrationSync.installAgentHooks(
            .antigravity,
            client: stub.client,
            legacyAntigravityPaths: paths
        )

        #expect(stub.recordedArguments == [["hooks", "install", "--agent", "antigravity"]])
        #expect(error != nil)
        #expect(FileManager.default.fileExists(atPath: paths.notifyScriptPath))
    }
}
