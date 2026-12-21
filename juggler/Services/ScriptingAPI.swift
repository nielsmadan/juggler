import Foundation
import Network

nonisolated enum ScriptingAPI {
    enum Failure: Error, Equatable {
        case invalidRequest
        case notFound
        case methodNotAllowed(allow: String)
        case staleSessions
        case requestTooLarge
        case expectationFailed
        case notReady
        case internalError

        var response: HTTPResponse {
            let (status, error, allow): (HTTPResponse.Status, String, String?) = switch self {
            case .invalidRequest: (.badRequest, "invalid_request", nil)
            case .notFound: (.notFound, "not_found", nil)
            case let .methodNotAllowed(allow): (.methodNotAllowed, "method_not_allowed", allow)
            case .staleSessions: (.conflict, "stale_sessions", nil)
            case .requestTooLarge: (.contentTooLarge, "request_too_large", nil)
            case .expectationFailed: (.expectationFailed, "expectation_failed", nil)
            case .notReady: (.serviceUnavailable, "not_ready", nil)
            case .internalError: (.internalServerError, "internal_error", nil)
            }
            return HTTPResponse(status: status, body: #"{"error":"\#(error)"}"#, allow: allow)
        }
    }

    struct Parser {
        private static let separator = Data([13, 10, 13, 10])
        private static let maximumHeaderLength = 16384
        private var buffer = Data()
        private var head: RequestHead?
        private var hasReturnedCommand = false

        mutating func receive(_ data: Data, isComplete: Bool) throws -> ScriptCommand? {
            guard !hasReturnedCommand else { return nil }
            buffer.append(data)
            if head == nil {
                guard let separator = buffer.range(of: Self.separator) else {
                    guard buffer.count < Self.maximumHeaderLength else { throw Failure.requestTooLarge }
                    guard !isComplete else { throw Failure.invalidRequest }
                    return nil
                }
                guard separator.upperBound <= Self.maximumHeaderLength else { throw Failure.requestTooLarge }
                head = try RequestHead(buffer[..<separator.lowerBound])
                buffer.removeSubrange(..<separator.upperBound)
            }

            guard let head, buffer.count <= head.contentLength else { throw Failure.invalidRequest }
            if buffer.count == head.contentLength {
                let command = try head.endpoint.command(body: buffer)
                hasReturnedCommand = true
                buffer = Data()
                return command
            }
            guard !isComplete else { throw Failure.invalidRequest }
            return nil
        }
    }

    static func response(for result: ScriptResponse) throws -> HTTPResponse {
        switch result {
        case let .snapshot(snapshot):
            try HTTPResponse(status: .ok, bytes: JSONEncoder().encode(snapshot))
        case let .controls(controls):
            try HTTPResponse(status: .ok, bytes: JSONEncoder().encode(controls))
        }
    }

    private struct RequestHead {
        private static let maximumContentLength = 1_048_576
        private static let whitespace = CharacterSet(charactersIn: " \t")
        private static let tokenPunctuation = "!#$%&'*+-.^_`|~".utf8

        let endpoint: Endpoint
        let contentLength: Int

        init(_ data: Data) throws {
            guard let header = String(data: data, encoding: .utf8) else { throw Failure.invalidRequest }
            let lines = header.components(separatedBy: "\r\n")
            let requestLine = lines[0].split(separator: " ", omittingEmptySubsequences: false)
            guard requestLine.count == 3, Self.isToken(requestLine[0]), requestLine[2] == "HTTP/1.1",
                  requestLine[1].wholeMatch(of: #/\/(?:[A-Za-z0-9._~!$&'()*+,;=:@\/?-]|%[0-9A-Fa-f]{2})*/#) != nil
            else { throw Failure.invalidRequest }

            let headers = try Self.parseHeaders(lines.dropFirst())
            guard let host = headers["host"], Self.isHost(host), headers["transfer-encoding"] == nil
            else { throw Failure.invalidRequest }

            contentLength = try Self.parseLength(headers["content-length"])
            guard let pathRoute = PathRoute(path: String(requestLine[1])) else { throw Failure.notFound }
            guard let endpoint = pathRoute.endpoint(for: String(requestLine[0])) else {
                throw Failure.methodNotAllowed(allow: pathRoute.allow)
            }
            guard headers["expect"] == nil else { throw Failure.expectationFailed }
            if endpoint.requiresJSONBody {
                guard contentLength > 0, let type = headers["content-type"], Self.isJSON(type) else {
                    throw Failure.invalidRequest
                }
            } else {
                guard contentLength == 0 else { throw Failure.invalidRequest }
            }
            self.endpoint = endpoint
        }

        private static func isHost(_ host: String) -> Bool {
            if let literal = host.wholeMatch(of: #/\[([0-9A-Fa-f:.]+)\](?::[0-9]*)?/#) {
                return IPv6Address(String(literal.1)) != nil
            }
            return host.wholeMatch(of: #/\[[Vv][0-9A-Fa-f]+\.[A-Za-z0-9._~!$&'()*+;=:-]+\](?::[0-9]*)?/#) != nil
                || host.wholeMatch(of: #/(?:[A-Za-z0-9._~!$&'()*+;=-]|%[0-9A-Fa-f]{2})+(?::[0-9]*)?/#) != nil
        }

        private static func parseHeaders(_ lines: ArraySlice<String>) throws -> [String: String] {
            var headers: [String: String] = [:]
            for line in lines {
                let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2, isToken(parts[0]),
                      parts[1].utf8.allSatisfy({ $0 == 9 || ($0 >= 32 && $0 != 127) })
                else { throw Failure.invalidRequest }
                let key = parts[0].lowercased()
                guard headers[key] == nil else { throw Failure.invalidRequest }
                headers[key] = parts[1].trimmingCharacters(in: whitespace)
            }
            return headers
        }

        private static func isToken(_ token: Substring) -> Bool {
            !token.isEmpty && token.utf8.allSatisfy {
                (48 ... 57).contains($0) || (65 ... 90).contains($0) || (97 ... 122).contains($0)
                    || tokenPunctuation.contains($0)
            }
        }

        private static func parseLength(_ value: String?) throws -> Int {
            guard let value else { return 0 }
            guard !value.isEmpty, value.utf8.allSatisfy({ (48 ... 57).contains($0) }) else {
                throw Failure.invalidRequest
            }
            guard let length = Int(value), length <= maximumContentLength else {
                throw Failure.requestTooLarge
            }
            return length
        }

        private static func isJSON(_ value: String) -> Bool {
            let parts = value.lowercased().components(separatedBy: ";")
                .map { $0.trimmingCharacters(in: whitespace) }
            return parts == ["application/json"] || parts == ["application/json", "charset=utf-8"]
                || parts == ["application/json", "charset=\"utf-8\""]
        }
    }

    private enum PathRoute {
        case sessions
        case order
        case dismiss
        case session(UUID)
        case sendToBack(UUID)
        case controls

        init?(path: String) {
            switch path {
            case "/v1/sessions":
                self = .sessions
            case "/v1/sessions/order":
                self = .order
            case "/v1/sessions/dismiss":
                self = .dismiss
            case "/v1/controls":
                self = .controls
            default:
                let parts = path.split(separator: "/", omittingEmptySubsequences: false)
                if parts.count == 4, parts[0].isEmpty, parts[1] == "v1", parts[2] == "sessions",
                   let id = UUID(uuidString: String(parts[3])) {
                    self = .session(id)
                } else if parts.count == 5, parts[0].isEmpty, parts[1] == "v1", parts[2] == "sessions",
                          parts[4] == "send-to-back", let id = UUID(uuidString: String(parts[3])) {
                    self = .sendToBack(id)
                } else {
                    return nil
                }
            }
        }

        private var handlers: [(method: String, endpoint: Endpoint)] {
            switch self {
            case .sessions: [("GET", .list), ("PATCH", .patchSessions)]
            case .order: [("PUT", .order)]
            case .dismiss: [("POST", .dismissSessions)]
            case let .session(id): [("PATCH", .patchSession(id)), ("DELETE", .dismissSession(id))]
            case let .sendToBack(id): [("POST", .sendToBack(id))]
            case .controls: [("GET", .getControls), ("PATCH", .patchControls)]
            }
        }

        var allow: String {
            handlers.map(\.method).joined(separator: ", ")
        }

        func endpoint(for method: String) -> Endpoint? {
            handlers.first { $0.method == method }?.endpoint
        }
    }

    private enum Endpoint {
        case list
        case patchSessions
        case order
        case dismissSessions
        case patchSession(UUID)
        case dismissSession(UUID)
        case sendToBack(UUID)
        case getControls
        case patchControls

        var requiresJSONBody: Bool {
            switch self {
            case .list, .dismissSession, .sendToBack, .getControls: false
            case .patchSessions, .order, .dismissSessions, .patchSession, .patchControls: true
            }
        }

        func command(body: Data) throws -> ScriptCommand {
            switch self {
            case .list:
                return .list
            case .order:
                let payload = try Self.decodeStrict(SelectionPayload.self, from: body)
                guard case let .ids(ids) = payload.selection else { throw Failure.invalidRequest }
                return .order(ids)
            case .dismissSessions:
                let payload = try Self.decodeStrict(SelectionPayload.self, from: body)
                return .dismissSessions(payload.selection)
            case .patchSessions:
                let payload = try Self.decodeStrict(BatchSessionPatchPayload.self, from: body)
                return .patchSessions(payload.selection, payload.patch)
            case let .patchSession(id):
                let payload = try Self.decodeStrict(SingleSessionPatchPayload.self, from: body)
                return .patchSessions(.ids([id]), payload.patch)
            case let .dismissSession(id):
                return .dismissSessions(.ids([id]))
            case let .sendToBack(id):
                return .sendToBack(id)
            case .getControls:
                return .getControls
            case .patchControls:
                let payload = try Self.decodeStrict(ControlsPatchPayload.self, from: body)
                return .patchControls(payload.patch)
            }
        }

        private static func decodeStrict<T: StrictPayload>(_ type: T.Type, from body: Data) throws -> T {
            guard String(data: body, encoding: .utf8) != nil,
                  isStrictJSONObject(body, allowedKeys: T.allowedKeys),
                  let decoded = try? JSONDecoder().decode(type, from: body)
            else { throw Failure.invalidRequest }
            return decoded
        }

        // Foundation's JSONDecoder accepts duplicate object keys and trailing commas.
        private static func isStrictJSONObject(_ body: Data, allowedKeys: Set<String>) -> Bool {
            var scanner = StrictJSONObjectScanner(allowedKeys: allowedKeys)
            return scanner.scan(body)
        }
    }

    private protocol StrictPayload: Decodable {
        static var allowedKeys: Set<String> { get }
    }

    private struct StrictJSONObjectScanner {
        private let allowedKeys: Set<String>
        private let keyDecoder = JSONDecoder()
        private var depth = 0
        private var inString = false
        private var escaped = false
        private var previous: UInt8?
        private var currentStringStart: Data.Index?
        private var lastTopLevelKey: Data?
        private var expectingKey = false
        private var topLevelKeys: Set<String> = []
        private var started = false
        private var finished = false

        init(allowedKeys: Set<String>) {
            self.allowedKeys = allowedKeys
        }

        mutating func scan(_ body: Data) -> Bool {
            for index in body.indices {
                let byte = body[index]
                if byte == 0 { return false }
                if inString {
                    consumeStringByte(byte, at: index, in: body)
                } else if !consumeStructuralByte(byte, at: index) {
                    return false
                }
            }
            return started && finished && !inString && depth == 0
        }

        private mutating func consumeStringByte(_ byte: UInt8, at index: Data.Index, in body: Data) {
            if escaped {
                escaped = false
            } else if byte == 92 {
                escaped = true
            } else if byte == 34 {
                inString = false
                if depth == 1, expectingKey, let start = currentStringStart {
                    lastTopLevelKey = body[start ... index]
                }
                currentStringStart = nil
                previous = byte
            }
        }

        private mutating func consumeStructuralByte(_ byte: UInt8, at index: Data.Index) -> Bool {
            if byte == 9 || byte == 10 || byte == 13 || byte == 32 { return true }
            if byte == 123 { return openBrace() }
            guard started, !finished else { return false }
            let ok = switch byte {
            case 34: startString(at: index)
            case 125: closeContainer(isObject: true)
            case 91: openBracket()
            case 93: closeContainer(isObject: false)
            case 58: recordTopLevelKeyIfNeeded()
            case 44: advanceComma()
            default: true
            }
            guard ok else { return false }
            previous = byte
            return true
        }

        private mutating func openBrace() -> Bool {
            guard !started, !finished else { return false }
            started = true
            expectingKey = true
            depth = 1
            previous = 123
            return true
        }

        private mutating func openBracket() -> Bool {
            depth += 1
            return true
        }

        private mutating func startString(at index: Data.Index) -> Bool {
            inString = true
            if depth == 1, expectingKey { currentStringStart = index }
            return true
        }

        private mutating func closeContainer(isObject: Bool) -> Bool {
            guard previous != 44, depth > 0 else { return false }
            depth -= 1
            if isObject, depth == 0 { finished = true }
            return true
        }

        private mutating func advanceComma() -> Bool {
            if depth == 1 { expectingKey = true }
            return true
        }

        private mutating func recordTopLevelKeyIfNeeded() -> Bool {
            guard depth == 1 else { return true }
            guard expectingKey, let keyData = lastTopLevelKey,
                  let key = try? keyDecoder.decode(String.self, from: keyData),
                  allowedKeys.contains(key),
                  topLevelKeys.insert(key).inserted
            else { return false }
            expectingKey = false
            lastTopLevelKey = nil
            return true
        }
    }

    private enum SelectionKey: String, CodingKey, CaseIterable {
        case ids, all
    }

    private enum SessionPatchKey: String, CodingKey, CaseIterable {
        case backburnered, isHidden, isPrioritized, customName, note, snoozedUntil
    }

    private enum ControlsPatchKey: String, CodingKey, CaseIterable {
        case mode, permissionFirst, autoNext, autoRestart, beacon, showsHidden
    }

    private static func decodeRequiredIfPresent<T: Decodable, Key: CodingKey>(
        _ type: T.Type, forKey key: Key, in container: KeyedDecodingContainer<Key>
    ) throws -> T? {
        guard container.contains(key) else { return nil }
        return try container.decode(type, forKey: key)
    }

    private static func decodeOptionalPatch<Key: CodingKey>(
        forKey key: Key, in container: KeyedDecodingContainer<Key>
    ) throws -> ScriptOptionalPatch<String> {
        guard container.contains(key) else { return .unchanged }
        if try container.decodeNil(forKey: key) { return .clear }
        return try .set(container.decode(String.self, forKey: key))
    }

    private static func decodeSnoozePatch(
        in container: KeyedDecodingContainer<SessionPatchKey>
    ) throws -> ScriptOptionalPatch<Date> {
        switch try decodeOptionalPatch(forKey: .snoozedUntil, in: container) {
        case .unchanged: return .unchanged
        case .clear: return .clear
        case let .set(text):
            guard let date = ScriptTimestamp.parse(text) else { throw Failure.invalidRequest }
            return .set(date)
        }
    }

    private static func decodeSelection(from decoder: Decoder) throws -> ScriptSelection {
        let container = try decoder.container(keyedBy: SelectionKey.self)
        let ids = try decodeRequiredIfPresent([UUID].self, forKey: .ids, in: container)
        let all = try decodeRequiredIfPresent(Bool.self, forKey: .all, in: container)
        if let ids, all == nil { return .ids(ids) }
        if all == true, ids == nil { return .all }
        throw Failure.invalidRequest
    }

    private static func decodeSessionPatch(from decoder: Decoder) throws -> ScriptSessionPatch {
        let container = try decoder.container(keyedBy: SessionPatchKey.self)
        let patch = try ScriptSessionPatch(
            backburnered: decodeRequiredIfPresent(Bool.self, forKey: .backburnered, in: container),
            isHidden: decodeRequiredIfPresent(Bool.self, forKey: .isHidden, in: container),
            isPrioritized: decodeRequiredIfPresent(Bool.self, forKey: .isPrioritized, in: container),
            customName: decodeOptionalPatch(forKey: .customName, in: container),
            note: decodeOptionalPatch(forKey: .note, in: container),
            snoozedUntil: decodeSnoozePatch(in: container)
        )
        guard !patch.isEmpty, patch.backburnered == nil || !patch.snoozedUntil.isChanged else {
            throw Failure.invalidRequest
        }
        return patch
    }

    private struct SelectionPayload: StrictPayload {
        static let allowedKeys = Set(SelectionKey.allCases.map(\.stringValue))
        let selection: ScriptSelection

        nonisolated init(from decoder: Decoder) throws {
            selection = try ScriptingAPI.decodeSelection(from: decoder)
        }
    }

    private struct SingleSessionPatchPayload: StrictPayload {
        static let allowedKeys = Set(SessionPatchKey.allCases.map(\.stringValue))
        let patch: ScriptSessionPatch

        nonisolated init(from decoder: Decoder) throws {
            patch = try ScriptingAPI.decodeSessionPatch(from: decoder)
        }
    }

    private struct BatchSessionPatchPayload: StrictPayload {
        static let allowedKeys = Set(SelectionKey.allCases.map(\.stringValue))
            .union(SessionPatchKey.allCases.map(\.stringValue))
        let selection: ScriptSelection
        let patch: ScriptSessionPatch

        nonisolated init(from decoder: Decoder) throws {
            selection = try ScriptingAPI.decodeSelection(from: decoder)
            patch = try ScriptingAPI.decodeSessionPatch(from: decoder)
        }
    }

    private struct ControlsPatchPayload: StrictPayload {
        static let allowedKeys = Set(ControlsPatchKey.allCases.map(\.stringValue))
        let patch: ScriptControlsPatch

        nonisolated init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: ControlsPatchKey.self)
            let result = try ScriptControlsPatch(
                mode: ScriptingAPI.decodeRequiredIfPresent(ScriptQueueMode.self, forKey: .mode, in: container),
                permissionFirst: ScriptingAPI.decodeRequiredIfPresent(
                    Bool.self, forKey: .permissionFirst, in: container
                ),
                autoNext: ScriptingAPI.decodeRequiredIfPresent(Bool.self, forKey: .autoNext, in: container),
                autoRestart: ScriptingAPI.decodeRequiredIfPresent(Bool.self, forKey: .autoRestart, in: container),
                beacon: ScriptingAPI.decodeRequiredIfPresent(Bool.self, forKey: .beacon, in: container),
                showsHidden: ScriptingAPI.decodeRequiredIfPresent(Bool.self, forKey: .showsHidden, in: container)
            )
            guard !result.isEmpty else { throw Failure.invalidRequest }
            patch = result
        }
    }
}
