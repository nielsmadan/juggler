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
                let command = try head.route.command(body: buffer)
                hasReturnedCommand = true
                buffer = Data()
                return command
            }
            guard !isComplete else { throw Failure.invalidRequest }
            return nil
        }
    }

    static func snapshotResponse(_ snapshot: ScriptSnapshot) throws -> HTTPResponse {
        try HTTPResponse(status: .ok, bytes: JSONEncoder().encode(snapshot))
    }

    private struct RequestHead {
        private static let maximumContentLength = 1_048_576
        private static let whitespace = CharacterSet(charactersIn: " \t")
        private static let tokenPunctuation = "!#$%&'*+-.^_`|~".utf8

        let route: Route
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
            guard let route = Route(rawValue: String(requestLine[1])) else { throw Failure.notFound }
            guard requestLine[0] == route.method else { throw Failure.methodNotAllowed(allow: route.method) }
            guard headers["expect"] == nil else { throw Failure.expectationFailed }
            if route.requiresJSONBody {
                guard contentLength > 0, let type = headers["content-type"], Self.isJSON(type) else {
                    throw Failure.invalidRequest
                }
            } else {
                guard contentLength == 0 else { throw Failure.invalidRequest }
            }
            self.route = route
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

    private enum Route: String {
        case list = "/v1/sessions"
        case order = "/v1/sessions/order"
        case backburner = "/v1/sessions/backburner"
        case reactivate = "/v1/sessions/reactivate"

        var method: String {
            switch self {
            case .list: "GET"
            case .order: "PUT"
            case .backburner, .reactivate: "POST"
            }
        }

        var requiresJSONBody: Bool { self != .list }

        func command(body: Data) throws -> ScriptCommand {
            switch self {
            case .list: return .list
            case .order:
                guard case let .ids(ids) = try Self.selection(from: body) else { throw Failure.invalidRequest }
                return .order(ids)
            case .backburner: return try .backburner(Self.selection(from: body))
            case .reactivate: return try .reactivate(Self.selection(from: body))
            }
        }

        private static func selection(from body: Data) throws -> ScriptSelection {
            guard String(data: body, encoding: .utf8) != nil, hasOneJSONMember(body),
                  let payload = try? JSONDecoder().decode(Payload.self, from: body)
            else { throw Failure.invalidRequest }

            if let ids = payload.ids { return .ids(ids) }
            if payload.all == true { return .all }
            throw Failure.invalidRequest
        }

        // Foundation accepts duplicate object keys and trailing commas.
        private static func hasOneJSONMember(_ body: Data) -> Bool {
            var inString = false
            var escaped = false
            var memberCount = 0
            var previous: UInt8?
            for byte in body {
                if escaped {
                    escaped = false
                } else if byte == 34 {
                    inString.toggle()
                    previous = byte
                } else if inString {
                    escaped = byte == 92
                } else {
                    switch byte {
                    case 0: return false
                    case 9, 10, 13, 32: continue
                    case 58:
                        memberCount += 1
                        if memberCount > 1 { return false }
                    case 93, 125:
                        if previous == 44 { return false }
                    default: break
                    }
                    previous = byte
                }
            }
            return memberCount == 1
        }
    }

    private struct Payload: Decodable {
        let ids: [UUID]?
        let all: Bool?

        nonisolated init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            ids = try container.decodeIfPresent([UUID].self, forKey: .ids)
            all = try container.decodeIfPresent(Bool.self, forKey: .all)
        }

        private enum CodingKeys: String, CodingKey {
            case ids, all
        }
    }
}
