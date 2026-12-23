//
//  LogManager.swift
//  Juggler
//

import Darwin
import Foundation
import os
import SwiftUI

enum LogLevel: String, CaseIterable, Codable {
    case debug
    case info
    case warning
    case error

    var icon: String {
        switch self {
        case .debug: "ant"
        case .info: "info.circle"
        case .warning: "exclamationmark.triangle"
        case .error: "xmark.circle"
        }
    }

    var color: Color {
        switch self {
        case .debug: .gray
        case .info: .blue
        case .warning: .orange
        case .error: .red
        }
    }
}

enum LogCategory: String, CaseIterable {
    case daemon
    case hooks
    case session
    case hotkey
    case kitty
    case navigation
}

struct LogEntry: Identifiable {
    let id = UUID()
    let timestamp: Date
    let level: LogLevel
    let category: LogCategory
    let message: String
}

// MARK: - Development Debug Flags

// Flip these to enable Xcode console logging for specific categories during development
private nonisolated let debugDaemon = false
private nonisolated let debugHooks = false
private nonisolated let debugSession = false
private nonisolated let debugHotkey = false
private nonisolated let debugKitty = false
private nonisolated let debugNavigation = false

private struct LogFileEntry: Sendable {
    let timestamp: Date
    let level: LogLevel
    let category: LogCategory
    let message: String
}

private enum LogFileCommand: Sendable {
    case write(LogFileEntry)
    case close
    case flush(CheckedContinuation<Void, Never>)
}

private final nonisolated class LogFileWriter {
    let fileURL: URL
    let directoryURL: URL
    let maxFileBytes: UInt64
    private var fileDescriptor: Int32 = -1
    private var openDevice: dev_t = 0
    private var openInode: UInt64 = 0

    private static let maxLineBytes = 8192

    init(fileURL: URL, maxFileBytes: UInt64) {
        self.fileURL = fileURL
        directoryURL = fileURL.deletingLastPathComponent()
        self.maxFileBytes = maxFileBytes
    }

    deinit {
        closeDescriptor()
    }

    var backupURL: URL {
        URL(fileURLWithPath: fileURL.path + ".1")
    }

    func append(_ entry: LogFileEntry) {
        let line = LogManager.formatFileLine(
            timestamp: entry.timestamp,
            level: entry.level,
            category: entry.category,
            message: entry.message,
            maxBytes: Self.maxLineBytes
        )
        guard let data = line.data(using: .utf8), !data.isEmpty else { return }

        reopenIfUnlinkedOrReplaced()
        if fileDescriptor < 0, !openDescriptor() {
            return
        }

        var fdStat = stat()
        guard fstat(fileDescriptor, &fdStat) == 0 else {
            closeDescriptor()
            return
        }

        let currentSize = UInt64(max(0, fdStat.st_size))
        if currentSize > 0, currentSize + UInt64(data.count) > maxFileBytes {
            guard rotate() else { return }
            guard openDescriptor() else { return }
        }

        let written = data.withUnsafeBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress else { return false }
            var remaining = rawBuffer.count
            var offset = 0
            while remaining > 0 {
                let result = Darwin.write(fileDescriptor, baseAddress.advanced(by: offset), remaining)
                if result > 0 {
                    offset += result
                    remaining -= result
                } else if result < 0, errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        if !written {
            closeDescriptor()
        }
    }

    func closeDescriptor() {
        if fileDescriptor >= 0 {
            Darwin.close(fileDescriptor)
            fileDescriptor = -1
            openDevice = 0
            openInode = 0
        }
    }

    private func reopenIfUnlinkedOrReplaced() {
        guard fileDescriptor >= 0 else { return }
        var pathStat = stat()
        if lstat(fileURL.path, &pathStat) != 0
            || pathStat.st_dev != openDevice
            || pathStat.st_ino != openInode
            || (pathStat.st_mode & S_IFMT) != S_IFREG {
            closeDescriptor()
        }
    }

    private func openDescriptor() -> Bool {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            return false
        }

        let flags = O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC
        let fd = Darwin.open(fileURL.path, flags, mode_t(0o600))
        guard fd >= 0 else { return false }

        var fdStat = stat()
        guard fstat(fd, &fdStat) == 0,
              (fdStat.st_mode & S_IFMT) == S_IFREG,
              fdStat.st_uid == geteuid(),
              fdStat.st_nlink == 1
        else {
            Darwin.close(fd)
            return false
        }

        fileDescriptor = fd
        openDevice = fdStat.st_dev
        openInode = fdStat.st_ino
        return true
    }

    private func rotate() -> Bool {
        closeDescriptor()
        guard Darwin.rename(fileURL.path, backupURL.path) == 0 else {
            return false
        }
        return true
    }
}

@Observable
@MainActor
final class LogManager {
    static let shared = LogManager()
    static let defaultMaxFileBytes: UInt64 = 5 * 1024 * 1024
    private nonisolated static let maxPendingFileWrites = 1024

    private(set) var entries: [LogEntry] = []
    let maxEntries = 500
    nonisolated let logFileURL: URL

    // UserDefaults is documented as thread-safe but is not Sendable.
    @ObservationIgnored
    private nonisolated(unsafe) let defaults: UserDefaults

    var verboseLogging: Bool {
        get { defaults.bool(forKey: AppStorageKeys.verboseLogging) }
        set { defaults.set(newValue, forKey: AppStorageKeys.verboseLogging) }
    }

    var fileLoggingEnabled: Bool {
        get { defaults.bool(forKey: AppStorageKeys.fileLoggingEnabled) }
        set {
            defaults.set(newValue, forKey: AppStorageKeys.fileLoggingEnabled)
            if !newValue {
                fileCommandContinuation.yield(.close)
            }
        }
    }

    @ObservationIgnored
    private nonisolated let fileCommandContinuation: AsyncStream<LogFileCommand>.Continuation

    @ObservationIgnored
    private nonisolated let pendingFileWrites = OSAllocatedUnfairLock(initialState: 0)

    nonisolated static func defaultLogFileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> URL {
        if let override = environment["JUGGLER_LOG_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty, !override.hasSuffix("/") {
            let expanded = (override as NSString).expandingTildeInPath
            if expanded.hasPrefix("/") {
                let candidate = URL(fileURLWithPath: expanded).standardizedFileURL
                if !candidate.hasDirectoryPath, candidate.lastPathComponent != "..",
                   candidate.lastPathComponent != "." {
                    return candidate
                }
            }
        }
        let libraryDir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        return libraryDir.appendingPathComponent("Logs/Juggler/\(TestInstanceConfig.logFilename(defaults))")
    }

    init(
        fileURL: URL? = nil,
        maxFileBytes: UInt64 = LogManager.defaultMaxFileBytes,
        defaults: UserDefaults = .standard
    ) {
        self.defaults = defaults
        let resolvedURL = fileURL ?? Self.defaultLogFileURL(defaults: defaults)
        logFileURL = resolvedURL
        let (stream, continuation) = AsyncStream.makeStream(of: LogFileCommand.self)
        fileCommandContinuation = continuation
        let pendingWrites = pendingFileWrites
        Task.detached {
            let writer = LogFileWriter(fileURL: resolvedURL, maxFileBytes: maxFileBytes)
            for await command in stream {
                switch command {
                case let .write(entry):
                    pendingWrites.withLock { $0 = max(0, $0 - 1) }
                    writer.append(entry)
                case .close:
                    writer.closeDescriptor()
                case let .flush(waiter):
                    waiter.resume()
                }
            }
            writer.closeDescriptor()
        }
    }

    deinit {
        fileCommandContinuation.finish()
    }

    nonisolated static func shouldPrint(_ level: LogLevel, category: LogCategory) -> Bool {
        if level == .error || level == .warning {
            return true
        }
        return switch category {
        case .daemon: debugDaemon
        case .hooks: debugHooks
        case .session: debugSession
        case .hotkey: debugHotkey
        case .kitty: debugKitty
        case .navigation: debugNavigation
        }
    }

    nonisolated func shouldCapture(_ level: LogLevel, category: LogCategory) -> Bool {
        Self.shouldPrint(level, category: category)
            || defaults.bool(forKey: AppStorageKeys.verboseLogging)
            || defaults.bool(forKey: AppStorageKeys.fileLoggingEnabled)
    }

    func log(_ level: LogLevel, category: LogCategory, _ message: String) {
        if Self.shouldPrint(level, category: category) {
            print("[\(level.rawValue.uppercased())] [\(category.rawValue)] \(Self.sanitizeSingleLine(message))")
        }

        let shouldRecordInMemory = level == .error || level == .warning || verboseLogging
        let shouldWriteToFile = fileLoggingEnabled
        guard shouldRecordInMemory || shouldWriteToFile else { return }

        let now = Date()

        if shouldWriteToFile {
            let accepted = pendingFileWrites.withLock { count -> Bool in
                guard count < Self.maxPendingFileWrites else { return false }
                count += 1
                return true
            }
            if accepted {
                let entry = LogFileEntry(timestamp: now, level: level, category: category, message: message)
                if case .enqueued = fileCommandContinuation.yield(.write(entry)) {
                    // Enqueued for background writer.
                } else {
                    pendingFileWrites.withLock { $0 = max(0, $0 - 1) }
                }
            }
        }

        guard shouldRecordInMemory else { return }

        let entry = LogEntry(
            timestamp: now,
            level: level,
            category: category,
            message: message
        )

        entries.append(entry)

        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
    }

    func flushFileLog() async {
        await withCheckedContinuation { continuation in
            if case .enqueued = fileCommandContinuation.yield(.flush(continuation)) {
                return
            }
            continuation.resume()
        }
    }

    func closeFileLog() async {
        fileCommandContinuation.yield(.close)
        await flushFileLog()
    }

    func logFileRevealTarget() -> (url: URL, selectFile: Bool)? {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: logFileURL.path) {
            return (logFileURL, true)
        }
        guard fileLoggingEnabled else { return nil }
        let directory = logFileURL.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            return (directory, false)
        } catch {
            return nil
        }
    }

    nonisolated static func sanitizeSingleLine(_ message: String) -> String {
        var result = String.UnicodeScalarView()
        result.reserveCapacity(message.unicodeScalars.count)
        let scalars = message.unicodeScalars
        var index = scalars.startIndex
        while index < scalars.endIndex {
            let scalar = scalars[index]
            if scalar == "\r" {
                let next = scalars.index(after: index)
                if next < scalars.endIndex, scalars[next] == "\n" {
                    index = next
                }
                result.append("\\")
                result.append("n")
            } else if scalar == "\n" || scalar == "\u{0085}" || scalar == "\u{2028}" || scalar == "\u{2029}" {
                result.append("\\")
                result.append("n")
            } else if scalar.properties.generalCategory == .control
                || (scalar.properties.generalCategory == .format && scalar != "\u{200D}") {
                result.append("?")
            } else {
                result.append(scalar)
            }
            index = scalars.index(after: index)
        }
        return String(result)
    }

    nonisolated static func formatFileLine(
        timestamp: Date,
        level: LogLevel,
        category: LogCategory,
        message: String,
        maxBytes: Int? = nil
    ) -> String {
        let iso = timestamp.formatted(
            .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted)
        )
        let prefix = "[\(iso)] [\(level.rawValue.uppercased())] [\(category.rawValue)] "
        let singleLine = sanitizeSingleLine(message)
        let full = "\(prefix)\(singleLine)\n"
        guard let maxBytes, full.utf8.count > maxBytes else { return full }
        let suffix = "…\n"
        let budget = max(0, maxBytes - suffix.utf8.count)
        var truncated = String.UnicodeScalarView()
        var used = 0
        for scalar in full.unicodeScalars {
            let width = scalar.utf8.count
            if used + width > budget { break }
            truncated.append(scalar)
            used += width
        }
        return String(truncated) + suffix
    }

    func clear() {
        entries.removeAll()
    }

    func exportAll() -> String {
        entries.map { entry in
            let timestamp = entry.timestamp.formatted(date: .abbreviated, time: .standard)
            let sanitized = Self.sanitizeSingleLine(entry.message)
            return "[\(timestamp)] [\(entry.level.rawValue.uppercased())] [\(entry.category.rawValue)] \(sanitized)"
        }.joined(separator: "\n")
    }
}

@MainActor
func logDebug(_ category: LogCategory, _ message: String) {
    LogManager.shared.log(.debug, category: category, message)
}

@MainActor
func logInfo(_ category: LogCategory, _ message: String) {
    LogManager.shared.log(.info, category: category, message)
}

@MainActor
func logWarning(_ category: LogCategory, _ message: String) {
    LogManager.shared.log(.warning, category: category, message)
}

@MainActor
func logError(_ category: LogCategory, _ message: String) {
    LogManager.shared.log(.error, category: category, message)
}
