import SwiftUI

struct LogsSettingsView: View {
    @State private var logManager = LogManager.shared
    @State private var filterLevel: LogLevel?
    @State private var filterCategory: LogCategory?
    @State private var autoScroll = true
    @AppStorage(AppStorageKeys.verboseLogging) private var verboseLogging = false
    @AppStorage(AppStorageKeys.fileLoggingEnabled) private var fileLoggingEnabled = false

    private var filteredEntries: [LogEntry] {
        logManager.entries.filter { entry in
            if let level = filterLevel, entry.level != level {
                return false
            }
            if let category = filterCategory, entry.category != category {
                return false
            }
            return true
        }
    }

    private var canRevealLogFile: Bool {
        fileLoggingEnabled || FileManager.default.fileExists(atPath: logManager.logFileURL.path)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 16) {
                    Toggle("Verbose Logging", isOn: $verboseLogging)
                        .help("Include debug and info entries (including raw hook payloads) in the in-memory log list.")
                    Toggle("Log to File", isOn: $fileLoggingEnabled)
                        .help(
                            "Write all log levels and raw hook payloads to \(logManager.logFileURL.path) "
                                + "(5 MB cap, 1 backup). Independent of Verbose Logging."
                        )

                    Spacer()

                    Toggle("Auto-scroll", isOn: $autoScroll)
                }

                if fileLoggingEnabled {
                    Text("Writing all levels and raw hook payloads to \(logManager.logFileURL.path)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }

                HStack {
                    Picker("Level", selection: $filterLevel) {
                        Text("All Levels").tag(nil as LogLevel?)
                        ForEach(LogLevel.allCases, id: \.self) { level in
                            Text(level.rawValue.capitalized).tag(level as LogLevel?)
                        }
                    }
                    .frame(width: 150)

                    Picker("Category", selection: $filterCategory) {
                        Text("All Categories").tag(nil as LogCategory?)
                        ForEach(LogCategory.allCases, id: \.self) { category in
                            Text(category.rawValue.capitalized).tag(category as LogCategory?)
                        }
                    }
                    .frame(width: 240)

                    Spacer()
                }
            }
            .padding()

            Divider()

            ScrollViewReader { proxy in
                List(filteredEntries) { entry in
                    LogEntryRow(entry: entry)
                        .id(entry.id)
                }

                .onChange(of: filteredEntries.count) { _, _ in
                    if autoScroll, let last = filteredEntries.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }

            Divider()

            HStack {
                Text("\(filteredEntries.count) entries")
                    .foregroundStyle(.secondary)

                Spacer()

                Button("Reveal Log File") {
                    revealLogFile()
                }
                .disabled(!canRevealLogFile)
                .help(
                    canRevealLogFile
                        ? "Show the log file in Finder"
                        : "Enable Log to File to create \(logManager.logFileURL.path)"
                )

                Button("Copy All") {
                    let text = logManager.exportAll()
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                .help("Copy entries from the in-memory log list")

                Button("Clear") {
                    logManager.clear()
                }
                .help("Clear the in-memory log list (does not delete log files on disk)")
            }
            .padding()
        }
        .onChange(of: fileLoggingEnabled) { _, enabled in
            if !enabled {
                Task { await logManager.closeFileLog() }
            }
        }
    }

    private func revealLogFile() {
        guard let target = logManager.logFileRevealTarget() else { return }
        if target.selectFile {
            NSWorkspace.shared.activateFileViewerSelecting([target.url])
        } else {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: target.url.path)
        }
    }
}

struct LogEntryRow: View {
    let entry: LogEntry

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: entry.level.icon)
                .foregroundStyle(entry.level.color)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(entry.category.rawValue)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .background(Color.gray.opacity(0.2))
                        .cornerRadius(3)

                    Text(entry.timestamp.formatted(date: .omitted, time: .standard))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }

                Text(entry.message)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
    }
}
