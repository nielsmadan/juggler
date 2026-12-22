import Foundation
@testable import Juggler
import SwiftUI
import Testing

@Suite("LogManager", .serialized)
struct LogManagerTests {
    // MARK: - LogLevel Tests

    @Test func logLevel_icon() {
        #expect(LogLevel.debug.icon == "ant")
        #expect(LogLevel.info.icon == "info.circle")
        #expect(LogLevel.warning.icon == "exclamationmark.triangle")
        #expect(LogLevel.error.icon == "xmark.circle")
    }

    @Test func logLevel_color() {
        #expect(LogLevel.debug.color == .gray)
        #expect(LogLevel.info.color == .blue)
        #expect(LogLevel.warning.color == .orange)
        #expect(LogLevel.error.color == .red)
    }

    // MARK: - LogCategory Tests

    @Test func logCategory_allCases() {
        let cases = LogCategory.allCases
        #expect(cases.contains(.daemon))
        #expect(cases.contains(.hooks))
        #expect(cases.contains(.session))
        #expect(cases.contains(.hotkey))
        #expect(cases.contains(.kitty))
        #expect(cases.contains(.navigation))
        #expect(cases.count == 6)
    }

    // MARK: - LogManager Tests

    @MainActor
    @Test func logManager_warningsAlwaysAdded() {
        let manager = LogManager.shared
        manager.clear()
        defer { manager.clear() }
        manager.verboseLogging = false

        manager.log(.warning, category: .session, "test warning")

        #expect(manager.entries.count == 1)
        #expect(manager.entries[0].level == .warning)
        #expect(manager.entries[0].message == "test warning")
    }

    @MainActor
    @Test func logManager_errorsAlwaysAdded() {
        let manager = LogManager.shared
        manager.clear()
        defer { manager.clear() }
        manager.verboseLogging = false

        manager.log(.error, category: .daemon, "test error")

        #expect(manager.entries.count == 1)
        #expect(manager.entries[0].level == .error)
    }

    @MainActor
    @Test func logManager_debugSkippedWithoutVerbose() {
        let manager = LogManager.shared
        manager.clear()
        manager.verboseLogging = false

        manager.log(.debug, category: .session, "debug msg")
        manager.log(.info, category: .session, "info msg")

        #expect(manager.entries.isEmpty)
    }

    @MainActor
    @Test func logManager_debugAddedWithVerbose() {
        let manager = LogManager.shared
        manager.clear()
        defer { manager.clear(); manager.verboseLogging = false }
        manager.verboseLogging = true

        manager.log(.debug, category: .session, "debug msg")
        manager.log(.info, category: .hooks, "info msg")

        #expect(manager.entries.count >= 2)
        #expect(manager.entries.suffix(2).map(\.message) == ["debug msg", "info msg"])
    }

    @MainActor
    @Test func logManager_clear_emptiesEntries() {
        let manager = LogManager.shared
        manager.verboseLogging = false
        manager.log(.error, category: .daemon, "e1")
        manager.log(.warning, category: .daemon, "w1")

        manager.clear()

        #expect(manager.entries.isEmpty)
    }

    @MainActor
    @Test func logManager_exportAll_formatsEntries() {
        let manager = LogManager.shared
        manager.clear()
        defer { manager.clear() }
        manager.verboseLogging = false

        manager.log(.error, category: .daemon, "export test")
        let output = manager.exportAll()

        #expect(output.contains("[ERROR]"))
        #expect(output.contains("[daemon]"))
        #expect(output.contains("export test"))
    }

    @MainActor
    @Test func logManager_capsAt500Entries() {
        let manager = LogManager.shared
        manager.clear()
        defer { manager.clear() }
        manager.verboseLogging = false

        for i in 0 ..< 510 {
            manager.log(.error, category: .daemon, "entry \(i)")
        }

        #expect(manager.entries.count == 500)
        #expect(manager.entries.first?.message == "entry 10")
    }

    // MARK: - File Logging Tests

    @Test func defaultLogFileURL_usesEnvOverrideWhenSet() {
        let defaults = TestDefaults.fresh("LogManagerURLTests-override")
        let url = LogManager.defaultLogFileURL(
            environment: ["JUGGLER_LOG_PATH": "/tmp/custom-juggler.log"],
            defaults: defaults
        )
        #expect(url.path == "/tmp/custom-juggler.log")
    }

    @Test func defaultLogFileURL_expandsTildeAndRejectsBlankOrRelative() {
        let defaults = TestDefaults.fresh("LogManagerURLTests-edge")
        let tildeURL = LogManager.defaultLogFileURL(
            environment: ["JUGGLER_LOG_PATH": "~/custom-juggler.log"],
            defaults: defaults
        )
        #expect(tildeURL.path.hasSuffix("/custom-juggler.log"))
        #expect(!tildeURL.path.contains("~"))

        let blankURL = LogManager.defaultLogFileURL(
            environment: ["JUGGLER_LOG_PATH": "   "],
            defaults: defaults
        )
        #expect(blankURL.path.hasSuffix("/Library/Logs/Juggler/juggler.log"))

        let relativeURL = LogManager.defaultLogFileURL(
            environment: ["JUGGLER_LOG_PATH": "relative/juggler.log"],
            defaults: defaults
        )
        #expect(relativeURL.path.hasSuffix("/Library/Logs/Juggler/juggler.log"))
    }

    @Test func defaultLogFileURL_usesPortIsolatedNameWhenHookPortOverrideSet() {
        let defaults = TestDefaults.fresh("LogManagerURLTests-port")
        defaults.set(7484, forKey: "hookPort")
        let url = LogManager.defaultLogFileURL(environment: [:], defaults: defaults)
        #expect(url.path.hasSuffix("/Library/Logs/Juggler/juggler_7484.log"))
    }

    @Test func formatFileLine_includesUTCSuffixAndSanitizesControls() {
        let line = LogManager.formatFileLine(
            timestamp: Date(timeIntervalSince1970: 0),
            level: .debug,
            category: .hooks,
            message: "line1\nline2\r\nline3\rline4\u{1B}[31m"
        )
        #expect(line.hasPrefix("[1970-01-01T00:00:00.000Z] [DEBUG] [hooks] "))
        #expect(line.hasSuffix("\n"))
        #expect(!line.dropLast().contains("\n"))
        #expect(!line.contains("\r"))
        #expect(!line.contains("\u{1B}"))
        #expect(line.contains("line1\\nline2\\nline3\\nline4?[31m"))
    }

    @MainActor
    @Test func fileLogging_writesAllLevelsWhenEnabledAndSkipsWhenDisabled() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("juggler-log-\(UUID().uuidString)")
        let fileURL = dir.appendingPathComponent("juggler.log")
        defer { try? FileManager.default.removeItem(at: dir) }

        let defaults = TestDefaults.fresh()
        let manager = LogManager(fileURL: fileURL, defaults: defaults)
        manager.verboseLogging = false
        manager.fileLoggingEnabled = false

        manager.log(.debug, category: .hooks, "debug off")
        manager.log(.info, category: .hooks, "info off")
        manager.log(.warning, category: .hooks, "warning off")
        manager.log(.error, category: .hooks, "error off")
        await manager.flushFileLog()
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        #expect(manager.entries.count == 2)

        manager.clear()
        manager.fileLoggingEnabled = true
        manager.log(.debug, category: .hooks, "debug on")
        manager.log(.info, category: .session, "info on")
        manager.log(.warning, category: .daemon, "warning on")
        manager.log(.error, category: .kitty, "error on")
        await manager.flushFileLog()

        let contents = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(contents.contains("[DEBUG] [hooks] debug on"))
        #expect(contents.contains("[INFO] [session] info on"))
        #expect(contents.contains("[WARNING] [daemon] warning on"))
        #expect(contents.contains("[ERROR] [kitty] error on"))
        #expect(manager.entries.map(\.level) == [.warning, .error])
    }

    @MainActor
    @Test func fileLogging_rotatesToBackupAcrossMultipleRotations() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("juggler-log-\(UUID().uuidString)")
        let fileURL = dir.appendingPathComponent("juggler.log")
        let backupURL = URL(fileURLWithPath: fileURL.path + ".1")
        defer { try? FileManager.default.removeItem(at: dir) }

        let defaults = TestDefaults.fresh()
        let manager = LogManager(fileURL: fileURL, maxFileBytes: 220, defaults: defaults)
        manager.fileLoggingEnabled = true

        let first = String(repeating: "a", count: 80)
        let second = String(repeating: "b", count: 80)
        let third = String(repeating: "c", count: 80)

        manager.log(.info, category: .hooks, first)
        manager.log(.info, category: .hooks, second)
        await manager.flushFileLog()

        let backup1 = try String(contentsOf: backupURL, encoding: .utf8)
        let current1 = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(backup1.contains(first))
        #expect(!backup1.contains(second))
        #expect(current1.contains(second))
        #expect(!current1.contains(first))

        manager.log(.info, category: .hooks, third)
        await manager.flushFileLog()

        let backup2 = try String(contentsOf: backupURL, encoding: .utf8)
        let current2 = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(backup2.contains(second))
        #expect(!backup2.contains(first))
        #expect(current2.contains(third))
        #expect(!current2.contains(second))
    }

    @MainActor
    @Test func fileLogging_recreatesFileAfterExternalDeletion() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("juggler-log-\(UUID().uuidString)")
        let fileURL = dir.appendingPathComponent("juggler.log")
        defer { try? FileManager.default.removeItem(at: dir) }

        let defaults = TestDefaults.fresh()
        let manager = LogManager(fileURL: fileURL, defaults: defaults)
        manager.fileLoggingEnabled = true

        manager.log(.info, category: .hooks, "before delete")
        await manager.flushFileLog()
        #expect(FileManager.default.fileExists(atPath: fileURL.path))

        try FileManager.default.removeItem(at: fileURL)
        manager.log(.info, category: .hooks, "after delete")
        await manager.flushFileLog()

        let contents = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(contents.contains("after delete"))
        #expect(!contents.contains("before delete"))
    }
}
