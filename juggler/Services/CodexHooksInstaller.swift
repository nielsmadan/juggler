import CryptoKit
import Foundation

enum CodexHooksError: LocalizedError, Equatable {
    case hooksNotRegistered(String)
    case hooksUnsupported(String)
    case configUnsupported
    case featuresUnsupported
    case configLinkTargetUnavailable
    case backupUnavailable

    var errorDescription: String? {
        switch self {
        case .hooksNotRegistered:
            "Juggler's hooks aren't registered in hooks.json. Run \"Install Hooks\" first."
        case let .hooksUnsupported(path):
            "Codex hooks.json at \(path) has a shape Juggler can't safely edit. Fix or remove it, then retry."
        case .configUnsupported:
            "Codex config.toml has malformed strings, brackets, or table headers. Fix it, then retry."
        case .featuresUnsupported:
            "Juggler can't verify these feature settings. Use a single [features] table with boolean flags, then recheck."
        case .configLinkTargetUnavailable:
            "Codex config.toml is a link to a missing file. Restore the target, then recheck."
        case .backupUnavailable:
            "The config.toml.juggler-backup path is not a readable backup file. Repair or move it, then retry."
        }
    }
}

enum CodexHooksInstaller {
    /// Default hook timeout (seconds). `timeoutSeconds(for:)` gives the per-event value the
    /// trust hash uses.
    static let hookTimeoutSeconds = 5

    // Codex fingerprints Interrupt and SessionEnd with their clamped 3s timeout.
    static let clampedHookTimeoutSeconds = 3

    static func timeoutSeconds(for event: String) -> Int {
        switch event {
        case "SessionEnd", "Interrupt": clampedHookTimeoutSeconds
        default: hookTimeoutSeconds
        }
    }

    static var codexDirectory: String {
        NSString(string: "~/.codex").expandingTildeInPath
    }

    static var hooksJSONPath: String {
        codexDirectory + "/hooks.json"
    }

    static var configTOMLPath: String {
        codexDirectory + "/config.toml"
    }

    /// hooklinesinker registers the hook events; the feature flag and trust live in config.toml,
    /// which hooklinesinker never edits.
    /// Returns nil on success, or the CLI's own failure text.
    static func installHooks(client: HooklinesinkerClient = .shared) async -> String? {
        let result = await client.installHooks(agent: .codex)
        return result.isSuccess ? nil : result.failureMessage
    }

    /// Ensures `[features] hooks = true` exists in the given config.toml, migrating away from
    /// the deprecated `codex_hooks` key if present. Idempotent. Preserves existing sections and
    /// keys. Backs up the pre-existing file on first modification (to <path>.juggler-backup).
    static func enableFeatureFlag(at path: String = configTOMLPath) throws {
        try setFeature("hooks", to: true, replacingLegacyKey: "codex_hooks", at: path)
    }

    /// Returns true if the hooks feature is enabled in the [features] section.
    /// Accepts the current `hooks` key and the deprecated `codex_hooks` alias.
    static func isFeatureFlagEnabled(at path: String = configTOMLPath) -> Bool {
        do {
            let lines = try featureLines(at: path)
            return try boolAssignment("hooks", in: lines, range: lines.indices)?.value
                ?? boolAssignment("codex_hooks", in: lines, range: lines.indices)?.value
                ?? false
        } catch {
            return false
        }
    }

    /// Sets `[features] daemon_auto_start`. Codex 0.157+ defaults it to true, which runs every
    /// TUI in one shared app server whose environment all hooks inherit.
    static func setSharedAppServerEnabled(_ enabled: Bool, at path: String = configTOMLPath) throws {
        try setFeature(sharedAppServerFeature, to: enabled, at: path)
    }

    static func isSharedAppServerDisabled(at path: String = configTOMLPath) throws -> Bool {
        let lines = try featureLines(at: path)
        return try boolAssignment(sharedAppServerFeature, in: lines, range: lines.indices)?.value == false
    }

    static let disableSharedAppServerLine = "\(sharedAppServerFeature) = false"

    private static let sharedAppServerFeature = "daemon_auto_start"

    private static func setFeature(
        _ key: String, to value: Bool, replacingLegacyKey legacyKey: String? = nil, at path: String
    ) throws {
        try editConfig(at: path) { original in
            try editedTOML(original: original, key: key, value: value, legacyKey: legacyKey)
        }
    }

    private static func readConfig(at path: String) throws -> String? {
        do {
            return try String(contentsOfFile: path, encoding: .utf8)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil {
                throw CodexHooksError.configLinkTargetUnavailable
            }
            return nil
        }
    }

    private static func editConfig(at path: String, transform: (String) throws -> String) throws {
        let fm = FileManager.default
        let config = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let original = try readConfig(at: config.path)
        let updated = try transform(original ?? "")
        guard updated != (original ?? "") else { return }

        if let original {
            let backupPath = path + ".juggler-backup"
            if fm.fileExists(atPath: backupPath) || (try? fm.destinationOfSymbolicLink(atPath: backupPath)) != nil {
                let target = URL(fileURLWithPath: backupPath).resolvingSymlinksInPath()
                guard (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                      fm.isReadableFile(atPath: target.path) else { throw CodexHooksError.backupUnavailable }
            } else {
                try original.write(toFile: backupPath, atomically: true, encoding: .utf8)
            }
        } else {
            let parent = config.deletingLastPathComponent()
            if !fm.fileExists(atPath: parent.path) {
                try fm.createDirectory(
                    at: parent,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            }
        }
        try updated.write(to: config, atomically: true, encoding: .utf8)
    }

    private static func featureLines(at path: String) throws -> [String] {
        guard let contents = try readConfig(at: path) else { return [] }
        let lines = try scannedTOMLLines(contents).map(\.statement)
        guard let range = try featureRange(in: lines) else { return [] }
        return Array(lines[range])
    }

    static func isAutoReviewEnabled(at path: String = configTOMLPath) -> Bool {
        guard let contents = try? String(contentsOfFile: path, encoding: .utf8),
              let lines = try? scannedTOMLLines(contents) else {
            return false
        }
        var currentSection = ""
        for (_, line) in lines {
            if line.hasPrefix("[") {
                currentSection = String(line.dropFirst().dropLast())
                continue
            }
            if currentSection.isEmpty,
               let reviewer = parseStringAssignment(line: line, key: "approvals_reviewer") {
                return reviewer == "auto_review"
            }
        }
        return false
    }

    // MARK: - Codex hook trust

    /// Computes the `trusted_hash` Codex stores in `[hooks.state]` for a command hook.
    /// Mirrors Codex's canonical fingerprint: SHA-256 over sorted-key, compact JSON of
    /// `{"event_name":...,"hooks":[{"async":false,"command":...,"timeout":N,"type":"command"}]}`,
    /// where N is the event's `timeoutSeconds(for:)`.
    static func computeTrustedHash(event: String, command: String) -> String {
        let handler: [String: Any] = [
            "async": false,
            "command": command,
            "timeout": timeoutSeconds(for: event),
            "type": "command"
        ]
        let identity: [String: Any] = [
            "event_name": snakeCaseEvent(event),
            "hooks": [handler]
        ]
        let data = (try? JSONSerialization.data(
            withJSONObject: identity,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )) ?? Data()
        let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return "sha256:\(hex)"
    }

    /// Writes `[hooks.state]` trust entries for every hook `hooks status --agent codex --json`
    /// reported into config.toml, so Codex runs them without the manual `/hooks` review step.
    /// Idempotent. Preserves all other config content. Backs up the pre-existing file on first
    /// modification (to <path>.juggler-backup). Throws when the CLI reported no registered
    /// hooks — trust entries can only be written for registered hooks.
    static func enableInCodex(
        at path: String = configTOMLPath,
        hooksJSONPath: String,
        entries: [HooklinesinkerHookEntry]
    ) throws {
        guard !entries.isEmpty else {
            throw CodexHooksError.hooksNotRegistered(hooksJSONPath)
        }

        try editConfig(at: path) { original in
            try upsertTrustEntries(original: original, entries: entries, hooksJSONPath: hooksJSONPath)
        }
    }

    /// Returns true only when hooklinesinker reports the Codex hooks `installed`, it reported
    /// at least one entry, and config.toml has a matching `trusted_hash` for every reported entry.
    static func isEnabledInCodex(
        at path: String = configTOMLPath,
        hooksJSONPath: String,
        hooksInstalled: Bool,
        entries: [HooklinesinkerHookEntry]
    ) -> Bool {
        guard let contents = try? String(contentsOfFile: path, encoding: .utf8),
              hooksInstalled, !entries.isEmpty
        else {
            return false
        }

        let foundHashes = parseHookStateHashes(from: contents)
        return trustedHashesByKey(entries: entries, hooksJSONPath: hooksJSONPath)
            .allSatisfy { key, expected in foundHashes[key] == expected }
    }

    /// The `[hooks.state]` key → `trusted_hash` pair Juggler writes for each reported hook.
    /// The single place the key shape and the hashed command come together for trust writing and checks.
    private static func trustedHashesByKey(
        entries: [HooklinesinkerHookEntry],
        hooksJSONPath: String
    ) -> [String: String] {
        var pairs: [String: String] = [:]
        for entry in entries {
            let key = trustEntryKey(
                event: entry.event, groupIndex: entry.groupIndex, hooksJSONPath: hooksJSONPath
            )
            pairs[key] = computeTrustedHash(event: entry.event, command: entry.command)
        }
        return pairs
    }

    /// True when config.toml already carries a matching trust entry for at least one currently
    /// registered Juggler hook. Refreshing trust the user already granted is maintenance;
    /// writing the first one for them is not — that grant is Codex's `/hooks` review to make.
    /// Matches a full key+hash pair rather than prefix-matching, so a user's own hook registered
    /// in the same hooks.json is never mistaken for consent.
    static func hasExistingTrustEntries(
        at path: String = configTOMLPath,
        hooksJSONPath: String,
        entries: [HooklinesinkerHookEntry]
    ) -> Bool {
        guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else {
            return false
        }
        let found = parseHookStateHashes(from: contents)
        return trustedHashesByKey(entries: entries, hooksJSONPath: hooksJSONPath)
            .contains { key, expected in found[key] == expected }
    }

    /// True only when *every* current entry resolves to a present trust key+hash. A foreign
    /// hook appearing on an event we already hook shifts our group index (part of the key), so
    /// the entry stays installed but silently untrusted; this returns false there while
    /// `hasExistingTrustEntries` still returns true for the entries that did not move.
    static func allEntriesTrusted(
        at path: String = configTOMLPath,
        hooksJSONPath: String,
        entries: [HooklinesinkerHookEntry]
    ) -> Bool {
        guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else {
            return false
        }
        let found = parseHookStateHashes(from: contents)
        let expected = trustedHashesByKey(entries: entries, hooksJSONPath: hooksJSONPath)
        guard !expected.isEmpty else { return false }
        return expected.allSatisfy { key, hash in found[key] == hash }
    }

    /// Parses all `[hooks.state."<key>"]` → `trusted_hash` pairs from config.toml contents.
    private static func parseHookStateHashes(from contents: String) -> [String: String] {
        guard let lines = try? scannedTOMLLines(contents) else { return [:] }
        var found: [String: String] = [:]
        var currentKey: String?
        for (_, trimmed) in lines {
            if trimmed.hasPrefix("[") {
                if trimmed.hasPrefix("[hooks.state.\""), trimmed.hasSuffix("\"]") {
                    currentKey = String(trimmed.dropFirst("[hooks.state.\"".count).dropLast("\"]".count))
                } else {
                    currentKey = nil
                }
                continue
            }
            if let key = currentKey,
               let hash = parseStringAssignment(line: trimmed, key: "trusted_hash") {
                found[key] = hash
            }
        }
        return found
    }

    private static func snakeCaseEvent(_ event: String) -> String {
        switch event {
        case "SessionStart": "session_start"
        case "UserPromptSubmit": "user_prompt_submit"
        case "PreToolUse": "pre_tool_use"
        case "PostToolUse": "post_tool_use"
        case "PreCompact": "pre_compact"
        case "PostCompact": "post_compact"
        case "PermissionRequest": "permission_request"
        case "Stop": "stop"
        case "SessionEnd": "session_end"
        case "SubagentStart": "subagent_start"
        case "SubagentStop": "subagent_stop"
        default: event.lowercased()
        }
    }

    /// Codex's `[hooks.state]` key: `<hooksJSONPath>:<snake_event>:<groupIndex>:<handlerIndex>`.
    /// The handler index is always 0 — hooklinesinker registers a single-handler matcher group per event.
    private static func trustEntryKey(event: String, groupIndex: Int, hooksJSONPath: String) -> String {
        "\(hooksJSONPath):\(snakeCaseEvent(event)):\(groupIndex):0"
    }

    /// Re-appends a fresh `[hooks.state."..."]` block for each resolved Juggler hook, removing
    /// only the exact blocks it is about to rewrite. Leaves all other content untouched —
    /// including the user's own trust blocks (which, for an event the user also hooks, share
    /// the `<hooksJSONPath>:<event>:` prefix but differ in group index).
    ///
    /// We deliberately do NOT prefix-match for "stale-key cleanup": a `<path>:<event>:0:0`
    /// block, once Juggler moves to index 1, is the *user's* slot, not a stale Juggler key —
    /// deleting it un-trusts the user's hook. The only genuine orphan (Juggler moving 1→0,
    /// leaving a dead `:1:0`) is harmless: Codex never computes a key for a group index that
    /// no longer exists in hooks.json.
    private static func upsertTrustEntries(
        original: String,
        entries: [HooklinesinkerHookEntry],
        hooksJSONPath: String
    ) throws -> String {
        let currentKeys = Set(entries.map {
            trustEntryKey(event: $0.event, groupIndex: $0.groupIndex, hooksJSONPath: hooksJSONPath)
        })
        func isJugglerHeader(_ trimmed: String) -> Bool {
            guard trimmed.hasPrefix("[hooks.state.\""), trimmed.hasSuffix("\"]") else { return false }
            let key = String(trimmed.dropFirst("[hooks.state.\"".count).dropLast("\"]".count))
            return currentKeys.contains(key)
        }

        let lines = try scannedTOMLLines(original)
        var preservedLines: [String] = []
        var skipping = false
        for (rawLine, statement) in lines {
            if statement.hasPrefix("[") {
                skipping = isJugglerHeader(statement)
            }
            if !skipping {
                preservedLines.append(rawLine)
            }
        }
        while let last = preservedLines.last,
              last.trimmingCharacters(in: .whitespaces).isEmpty {
            preservedLines.removeLast()
        }

        var blocks = ""
        for entry in entries {
            let key = trustEntryKey(
                event: entry.event, groupIndex: entry.groupIndex, hooksJSONPath: hooksJSONPath
            )
            let hash = computeTrustedHash(event: entry.event, command: entry.command)
            blocks += "[hooks.state.\"\(key)\"]\ntrusted_hash = \"\(hash)\"\n\n"
        }
        if blocks.hasSuffix("\n") { blocks.removeLast() } // collapse to a single trailing newline

        let preserved = preservedLines.joined(separator: "\n")
        if preserved.isEmpty {
            return blocks
        }
        return preserved + "\n\n" + blocks
    }

    private static func scannedTOMLLines(_ contents: String) throws -> [(raw: String, statement: String)] {
        var scanner = TOMLStatementScanner()
        let lines = try contents.components(separatedBy: "\n").map { line in
            try (raw: line, statement: scanner.statement(in: line))
        }
        guard scanner.quote == nil, scanner.brackets.isEmpty else {
            throw CodexHooksError.configUnsupported
        }
        return lines
    }

    private struct TOMLStatementScanner {
        var quote: Character?
        var multiline = false
        var brackets: [Character] = []

        mutating func statement(in line: String) throws -> String {
            let startsStatement = quote == nil && brackets.isEmpty
            let characters = Array(line)
            var position = 0
            scan: while position < characters.count {
                let character = characters[position]
                if let quote {
                    try consumeQuoted(characters, quote: quote, position: &position)
                    continue
                }
                switch character {
                case "#":
                    break scan
                case "\"", "'":
                    quote = character
                    multiline = position + 2 < characters.count
                        && characters[position + 1] == character && characters[position + 2] == character
                    position += multiline ? 3 : 1
                case "[", "{":
                    brackets.append(character)
                    position += 1
                case "]", "}":
                    guard brackets.popLast() == (character == "]" ? "[" : "{") else {
                        throw CodexHooksError.configUnsupported
                    }
                    position += 1
                default:
                    position += 1
                }
            }
            guard quote == nil || multiline else { throw CodexHooksError.configUnsupported }
            let statement = startsStatement
                ? String(characters.prefix(position)).trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            if statement.hasPrefix("["), quote != nil || !brackets.isEmpty || !statement.hasSuffix("]") {
                throw CodexHooksError.configUnsupported
            }
            return statement
        }

        private mutating func consumeQuoted(_ characters: [Character], quote: Character, position: inout Int) throws {
            if quote == "\"", characters[position] == "\\" {
                position += 2
                return
            }
            guard characters[position] == quote else {
                position += 1
                return
            }
            var count = 1
            if multiline {
                while position + count < characters.count, characters[position + count] == quote {
                    count += 1
                }
                if count < 3 {
                    position += count
                    return
                }
                guard count <= 5 else { throw CodexHooksError.configUnsupported }
            }
            self.quote = nil
            position += count
        }
    }

    /// Returns the quoted string value from Juggler's known-shape TOML assignments.
    private static func parseStringAssignment(line: String, key: String) -> String? {
        let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        guard parts[0].trimmingCharacters(in: .whitespaces) == key else { return nil }
        let rhs = parts[1].trimmingCharacters(in: .whitespaces)
        guard let quote = rhs.first, quote == "\"" || quote == "'" else { return nil }

        var escaped = false
        for index in rhs.indices.dropFirst() {
            let character = rhs[index]
            if quote == "\"", character == "\\", !escaped {
                escaped = true
                continue
            }
            if character == quote, !escaped {
                return String(rhs[rhs.index(after: rhs.startIndex) ..< index])
            }
            escaped = false
        }
        return nil
    }

    // MARK: - TOML helpers

    private static func editedTOML(original: String, key: String, value: Bool, legacyKey: String?) throws -> String {
        let assignment = "\(key) = \(value)"
        if original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "[features]\n\(assignment)\n"
        }

        let scannedLines = try scannedTOMLLines(original)
        var lines = scannedLines.map(\.raw)
        let statements = scannedLines.map(\.statement)
        let features = try featureRange(in: statements)
        let range = features ?? statements.endIndex ..< statements.endIndex
        let keyLineIndex = try boolAssignment(key, in: statements, range: range)?.index
        let legacyLineIndex = try legacyKey.flatMap { try boolAssignment($0, in: statements, range: range)?.index }

        if let keyLineIndex {
            lines[keyLineIndex] = assignment
            if let legacyLineIndex {
                lines.remove(at: legacyLineIndex)
            }
            return joinPreservingTrailingNewline(lines: lines, original: original)
        }

        if let legacyLineIndex {
            lines[legacyLineIndex] = assignment
            return joinPreservingTrailingNewline(lines: lines, original: original)
        }

        if var featuresEnd = features?.upperBound {
            while featuresEnd > 0, lines[featuresEnd - 1].trimmingCharacters(in: .whitespaces).isEmpty {
                featuresEnd -= 1
            }
            lines.insert(assignment, at: featuresEnd)
            return joinPreservingTrailingNewline(lines: lines, original: original)
        }

        var trailing = original
        if !trailing.hasSuffix("\n") { trailing += "\n" }
        trailing += "\n[features]\n\(assignment)\n"
        return trailing
    }

    private static func joinPreservingTrailingNewline(lines: [String], original: String) -> String {
        var out = lines.joined(separator: "\n")
        if original.hasSuffix("\n"), !out.hasSuffix("\n") {
            out += "\n"
        }
        return out
    }

    private static func featureRange(in statements: [String]) throws -> Range<Int>? {
        let headers = statements.indices.filter { statements[$0].hasPrefix("[") }
        let root = statements[..<(headers.first ?? statements.endIndex)]
        guard try !root.contains(where: { try leadingKey(in: $0[...]).name == "features" }) else {
            throw CodexHooksError.featuresUnsupported
        }
        let features = try headers.filter { index in
            let header = statements[index]
            let isArray = header.hasPrefix("[[")
            let brackets = isArray ? 2 : 1
            let key = try leadingKey(in: header.dropFirst(brackets).dropLast(brackets))
            guard key.name == "features" else { return false }
            guard !isArray, key.rest.isEmpty else { throw CodexHooksError.featuresUnsupported }
            return true
        }
        guard features.count <= 1 else { throw CodexHooksError.featuresUnsupported }
        guard let start = features.first else { return nil }
        let end = headers.first(where: { $0 > start }) ?? statements.endIndex
        return (start + 1) ..< end
    }

    private static func boolAssignment(
        _ key: String, in statements: [String], range: Range<Int>
    ) throws -> (index: Int, value: Bool)? {
        let matches = try range.compactMap { index -> (Int, Bool)? in
            let (name, rest) = try leadingKey(in: statements[index][...])
            guard name == key else { return nil }
            guard rest.first == "=", let value = Bool(rest.dropFirst().trimmingCharacters(in: .whitespaces)) else {
                throw CodexHooksError.featuresUnsupported
            }
            return (index, value)
        }
        guard matches.count <= 1 else { throw CodexHooksError.featuresUnsupported }
        return matches.first
    }

    private static func leadingKey(in text: Substring) throws -> (name: String, rest: Substring) {
        let trimmed = text.drop(while: \.isWhitespace)
        if let quote = trimmed.first, quote == "\"" || quote == "'" {
            return try quotedKey(in: trimmed, quote: quote)
        }
        let name = trimmed.prefix(while: { !$0.isWhitespace && $0 != "." && $0 != "=" })
        return (String(name), trimmed.dropFirst(name.count).drop(while: \.isWhitespace))
    }

    private static func quotedKey(in text: Substring, quote: Character) throws -> (String, Substring) {
        let start = text.index(after: text.startIndex)
        var index = start
        while index < text.endIndex {
            let char = text[index]
            if char == quote {
                let end = text.index(after: index)
                let rest = text[end...].drop(while: \.isWhitespace)
                if quote == "'" {
                    return (String(text[start ..< index]), rest)
                }
                guard let name = try? JSONDecoder().decode(String.self, from: Data(text[..<end].utf8)) else {
                    throw CodexHooksError.featuresUnsupported
                }
                return (name, rest)
            }
            text.formIndex(after: &index)
            if quote == "\"", char == "\\", index < text.endIndex {
                text.formIndex(after: &index)
            }
        }
        throw CodexHooksError.featuresUnsupported
    }
}
