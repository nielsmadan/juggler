import Foundation
import Testing

private final class TestBundleToken {}

@Suite("Bundle resources")
struct BundleResourcesTests {
    private let app: Bundle

    init() throws {
        let productsDirectory = Bundle(for: TestBundleToken.self).bundleURL.deletingLastPathComponent()
        app = try #require(
            Bundle(url: productsDirectory.appendingPathComponent("Juggler.app")),
            "Juggler.app is missing from \(productsDirectory.path); build the Juggler target first."
        )
    }

    @Test
    func libraryFolderHoldsOnlySwiftSources() throws {
        let libraryFolder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("juggler")
        let enumerator = try #require(FileManager.default.enumerator(
            at: libraryFolder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: .skipsHiddenFiles
        ))
        let files = enumerator.compactMap { $0 as? URL }
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        let strays = files.filter { $0.pathExtension != "swift" }
            .map { $0.path.replacingOccurrences(of: libraryFolder.path + "/", with: "") }
        let hint = "Only Swift sources belong in juggler/; it builds into a static library that ships no " +
            "resources. Move \(strays) under JugglerLauncher/."

        #expect(!files.isEmpty)
        #expect(Set(files.map(\.pathExtension)) == ["swift"], Comment(rawValue: hint))
    }

    @Test
    func hooklinesinkerIsEmbeddedAsAnExecutable() throws {
        let executable = try #require(app.url(forAuxiliaryExecutable: "hooklinesinker"))
        #expect(FileManager.default.isExecutableFile(atPath: executable.path))
    }

    @Test(arguments: [
        // Looked up directly via Bundle.main in the app:
        ("install_kitty_watcher", "sh"), // ScriptInstaller.installKittyWatcher
        ("uninstall", "sh"), // SettingsView reset / ScriptInstaller
        ("antigravity-notify", "sh"), // AntigravityHooksInstaller.installHooks
        ("iterm2_daemon", "py"), // iTerm2Bridge
        ("juggler_watcher", "py"), // IntegrationSync staleness check; install_kitty_watcher.sh copies it
        // Sibling resources used only by the bundled scripts above:
        ("integration_cleanup", "py"), // run by uninstall.sh
        ("codex_config_cleanup", "py") // imported by integration_cleanup.py
    ])
    func resourceIsBundled(resource: String, ext: String) {
        let url = app.url(forResource: resource, withExtension: ext)
        let hint = "\(resource).\(ext) is missing from the app bundle. " +
            "Xcode 16's filesystem-synchronized group may be routing this extension to a non-resource " +
            "build phase (e.g. .ts → Compile Sources). Rename to an extension Xcode bundles as a resource."
        #expect(url != nil, Comment(rawValue: hint))
    }

    /// Hook delivery Juggler ships itself; hooklinesinker pins its own timeouts.
    @Test(arguments: [
        ("antigravity-notify", "sh", "--max-time 2 \\"),
        ("juggler_watcher", "py", "\"--max-time\", \"2\",")
    ])
    func hookDeliveryHasTotalTimeout(resource: String, ext: String, timeoutLine: String) throws {
        let url = try #require(app.url(forResource: resource, withExtension: ext))
        let contents = try String(contentsOf: url, encoding: .utf8)
        let lines = contents.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }

        #expect(lines.contains(timeoutLine))
    }
}
