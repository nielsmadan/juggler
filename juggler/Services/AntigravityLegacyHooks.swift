import Foundation

enum AntigravityLegacyHooks {
    struct Paths: Sendable {
        let hooksDirectory: String
        let hooksJSONPath: String

        var notifyScriptPath: String { hooksDirectory + "/notify.sh" }
        var backupPath: String { hooksJSONPath + ".juggler-backup" }

        static var `default`: Self {
            let geminiDirectory = NSString(string: "~/.gemini").expandingTildeInPath
            return Self(
                hooksDirectory: geminiDirectory + "/hooks/juggler",
                hooksJSONPath: geminiDirectory + "/config/hooks.json"
            )
        }
    }

    private static let jugglerHookName = "juggler"

    static func hasRegisteredLegacyHooks(paths: Paths = .default) -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: paths.hooksJSONPath)),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return false
        }
        return root[jugglerHookName] != nil
    }

    static func hasLegacyArtifacts(paths: Paths = .default) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: paths.notifyScriptPath)
            || fm.fileExists(atPath: paths.hooksDirectory)
            || fm.fileExists(atPath: paths.backupPath)
            || hasRegisteredLegacyHooks(paths: paths)
    }

    static func removeLegacyHooks(paths: Paths = .default) -> String? {
        let fm = FileManager.default
        do {
            if let error = try removeJugglerEntry(fromHooksJSONAt: paths.hooksJSONPath) {
                return error
            }
            if fm.fileExists(atPath: paths.hooksDirectory) {
                try fm.removeItem(atPath: paths.hooksDirectory)
            }
            if fm.fileExists(atPath: paths.backupPath) {
                try fm.removeItem(atPath: paths.backupPath)
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private static func removeJugglerEntry(fromHooksJSONAt hooksJSONPath: String) throws -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: hooksJSONPath) else { return nil }

        let isSymlink = (try? fm.attributesOfItem(atPath: hooksJSONPath)[.type] as? FileAttributeType)
            == .typeSymbolicLink
        let targetURL = URL(fileURLWithPath: hooksJSONPath).resolvingSymlinksInPath()
        let data = try Data(contentsOf: targetURL)
        let isBlank = String(bytes: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? false
        guard !isBlank else { return nil }

        guard var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return "Antigravity hooks.json at \(hooksJSONPath) isn't valid JSON. Fix or remove it, then retry."
        }
        guard root.removeValue(forKey: jugglerHookName) != nil else { return nil }

        if root.isEmpty, !isSymlink {
            try fm.removeItem(atPath: hooksJSONPath)
            return nil
        }

        let existingPermissions = try fm.attributesOfItem(atPath: targetURL.path)[.posixPermissions]
        var jsonData = try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys]
        )
        jsonData.append(0x0A)
        try writeAtomically(jsonData, to: targetURL, permissions: existingPermissions)
        return nil
    }

    private static func writeAtomically(_ data: Data, to targetURL: URL, permissions: Any?) throws {
        let fm = FileManager.default
        let stagedURL = targetURL.deletingLastPathComponent()
            .appendingPathComponent(".hooks-\(UUID().uuidString).tmp")
        var attributes: [FileAttributeKey: Any] = [:]
        if let permissions {
            attributes[.posixPermissions] = permissions
        }
        guard fm.createFile(atPath: stagedURL.path, contents: data, attributes: attributes) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            _ = try fm.replaceItemAt(targetURL, withItemAt: stagedURL)
        } catch {
            try? fm.removeItem(at: stagedURL)
            throw error
        }
    }
}
