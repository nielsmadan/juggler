import Foundation
@testable import Juggler
import Testing

@Suite("AntigravityLegacyHooks")
struct AntigravityLegacyHooksTests {
    private func makeFixture() throws -> (dir: URL, paths: AntigravityLegacyHooks.Paths) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("juggler-agy-legacy-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let paths = AntigravityLegacyHooks.Paths(
            hooksDirectory: dir.appendingPathComponent("hooks/juggler").path,
            hooksJSONPath: dir.appendingPathComponent("hooks.json").path
        )
        return (dir, paths)
    }

    @Test func detectionDistinguishesRegisteredHooksFromOrphanedArtifacts() throws {
        let (dir, paths) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(!AntigravityLegacyHooks.hasRegisteredLegacyHooks(paths: paths))
        #expect(!AntigravityLegacyHooks.hasLegacyArtifacts(paths: paths))

        try #"{"hooklinesinker":{"Stop":[]}}"#.write(toFile: paths.hooksJSONPath, atomically: true, encoding: .utf8)
        #expect(!AntigravityLegacyHooks.hasRegisteredLegacyHooks(paths: paths))
        #expect(!AntigravityLegacyHooks.hasLegacyArtifacts(paths: paths))

        try #"{"hooklinesinker":{"Stop":[]},"juggler":{"Stop":[]}}"#.write(
            toFile: paths.hooksJSONPath, atomically: true, encoding: .utf8
        )
        #expect(AntigravityLegacyHooks.hasRegisteredLegacyHooks(paths: paths))
        #expect(AntigravityLegacyHooks.hasLegacyArtifacts(paths: paths))

        try FileManager.default.removeItem(atPath: paths.hooksJSONPath)
        try FileManager.default.createDirectory(atPath: paths.hooksDirectory, withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(toFile: paths.notifyScriptPath, atomically: true, encoding: .utf8)
        #expect(!AntigravityLegacyHooks.hasRegisteredLegacyHooks(paths: paths))
        #expect(AntigravityLegacyHooks.hasLegacyArtifacts(paths: paths))
    }

    @Test func removeLegacyHooksPreservesHooklinesinkerAndForeignValues() throws {
        let (dir, paths) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }

        try FileManager.default.createDirectory(atPath: paths.hooksDirectory, withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(toFile: paths.notifyScriptPath, atomically: true, encoding: .utf8)
        try #"{"hooklinesinker":{"Stop":[{"command":"hls"}]},"juggler":{"Stop":[]},"other":{"a":1}}"#.write(
            toFile: paths.hooksJSONPath, atomically: true, encoding: .utf8
        )
        try "{}".write(toFile: paths.backupPath, atomically: true, encoding: .utf8)

        let error = AntigravityLegacyHooks.removeLegacyHooks(paths: paths)
        #expect(error == nil)
        #expect(!FileManager.default.fileExists(atPath: paths.hooksDirectory))
        #expect(!FileManager.default.fileExists(atPath: paths.backupPath))

        let data = try Data(contentsOf: URL(fileURLWithPath: paths.hooksJSONPath))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(root["juggler"] == nil)
        let hls = try #require(root["hooklinesinker"] as? [String: [[String: String]]])
        #expect(hls["Stop"] == [["command": "hls"]])
        let other = try #require(root["other"] as? [String: Int])
        #expect(other == ["a": 1])
    }

    @Test func removeLegacyHooksDeletesHooksJSONWhenOnlyJugglerKeyExists() throws {
        let (dir, paths) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }

        try #"{"juggler":{"Stop":[]}}"#.write(toFile: paths.hooksJSONPath, atomically: true, encoding: .utf8)

        let error = AntigravityLegacyHooks.removeLegacyHooks(paths: paths)
        #expect(error == nil)
        #expect(!FileManager.default.fileExists(atPath: paths.hooksJSONPath))
    }

    @Test func removeLegacyHooksPreservesSymlinkAndRestrictivePermissions() throws {
        let (dir, paths) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }

        let target = dir.appendingPathComponent("dotfiles-hooks.json")
        try #"{"juggler":{"Stop":[]}}"#.write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(atPath: paths.hooksJSONPath, withDestinationPath: target.path)

        let error = AntigravityLegacyHooks.removeLegacyHooks(paths: paths)
        #expect(error == nil)

        let attrs = try FileManager.default.attributesOfItem(atPath: paths.hooksJSONPath)
        #expect(attrs[.type] as? FileAttributeType == .typeSymbolicLink)
        let targetAttrs = try FileManager.default.attributesOfItem(atPath: target.path)
        #expect((targetAttrs[.posixPermissions] as? Int) == 0o600)
        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: target)) as? [String: Any])
        #expect(root.isEmpty)
    }

    @Test func removeLegacyHooksHandlesBlankAndForeignOnlyHooksJSON() throws {
        let (dir, paths) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }

        try FileManager.default.createDirectory(atPath: paths.hooksDirectory, withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(toFile: paths.notifyScriptPath, atomically: true, encoding: .utf8)
        try "   \n".write(toFile: paths.hooksJSONPath, atomically: true, encoding: .utf8)
        try "{}".write(toFile: paths.backupPath, atomically: true, encoding: .utf8)

        #expect(AntigravityLegacyHooks.removeLegacyHooks(paths: paths) == nil)
        #expect(try String(contentsOfFile: paths.hooksJSONPath, encoding: .utf8) == "   \n")
        #expect(!FileManager.default.fileExists(atPath: paths.hooksDirectory))
        #expect(!FileManager.default.fileExists(atPath: paths.backupPath))

        let foreignOnly = #"{"other":{"keep":true}}"#
        try foreignOnly.write(toFile: paths.hooksJSONPath, atomically: true, encoding: .utf8)
        try "{}".write(toFile: paths.backupPath, atomically: true, encoding: .utf8)

        #expect(AntigravityLegacyHooks.removeLegacyHooks(paths: paths) == nil)
        #expect(try String(contentsOfFile: paths.hooksJSONPath, encoding: .utf8) == foreignOnly)
        #expect(!FileManager.default.fileExists(atPath: paths.backupPath))
    }

    @Test(arguments: ["{not valid json", "[]"])
    func removeLegacyHooksLeavesInvalidOrNonObjectJSONUntouched(contents: String) throws {
        let (dir, paths) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }

        try FileManager.default.createDirectory(atPath: paths.hooksDirectory, withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(toFile: paths.notifyScriptPath, atomically: true, encoding: .utf8)
        try contents.write(toFile: paths.hooksJSONPath, atomically: true, encoding: .utf8)
        try "{}".write(toFile: paths.backupPath, atomically: true, encoding: .utf8)

        let error = AntigravityLegacyHooks.removeLegacyHooks(paths: paths)
        #expect(error != nil)
        #expect(try String(contentsOfFile: paths.hooksJSONPath, encoding: .utf8) == contents)
        #expect(FileManager.default.fileExists(atPath: paths.notifyScriptPath))
        #expect(FileManager.default.fileExists(atPath: paths.backupPath))
    }
}
