import Foundation
@testable import Juggler
import Testing

struct ScriptingAPITests {
    @Test func parsesARequestFragmentedAcrossHeadersAndBody() throws {
        let id = UUID()
        let body = #"{"ids":["\#(id)"]}"#
        var parser = ScriptingAPI.Parser()

        let head = "PUT /v1/sessions/order HTTP/1.1\r\nHost: localhost\r\n"
            + "Content-Type: Application/JSON; charset=UTF-8\r\nContent-Length: \(body.utf8.count)\r\n\r"
        #expect(try parser.receive(Data(head.utf8), isComplete: false) == nil)
        #expect(try parser.receive(Data("\n\(body.prefix(9))".utf8), isComplete: false) == nil)
        let command = try parser.receive(Data(body.dropFirst(9).utf8), isComplete: false)

        guard case let .order(ids) = command else {
            Issue.record("Expected an order command")
            return
        }
        #expect(ids == [id])
        #expect(try parser.receive(Data(), isComplete: true) == nil)
    }

    @Test func parsesAnEmptyPermutationAndExplicitAll() throws {
        var order = ScriptingAPI.Parser()
        var reactivate = ScriptingAPI.Parser()

        let orderCommand = try order.receive(Self.jsonRequest(#"{"ids":[]}"#, route: "order", method: "PUT"),
                                             isComplete: false)
        let reactivateCommand = try reactivate.receive(Self.jsonRequest(#"{"all":true}"#, route: "reactivate"),
                                                       isComplete: false)

        guard case let .order(ids) = orderCommand, case .reactivate(.all) = reactivateCommand else {
            Issue.record("Expected an empty permutation and an all selection")
            return
        }
        #expect(ids.isEmpty)
    }

    @Test(arguments: [
        "GET  /v1/sessions HTTP/1.1\r\nHost: localhost\r\n\r\n",
        "GET /v1/sessions HTTP/1.0\r\nHost: localhost\r\n\r\n",
        "GET /v1/sessions HTTP/1.1\r\n\r\n",
        "GET /v1/sessions HTTP/1.1\r\nHost: localhost/path\r\n\r\n",
        "GET /v1/sessions HTTP/1.1\r\nHost: localhost:http\r\n\r\n",
        "GET /v1/sessions HTTP/1.1\r\nHost: [1234]\r\n\r\n",
        "GET /v1/sessions#fragment HTTP/1.1\r\nHost: localhost\r\n\r\n",
        "GET /v1/sessions%xy HTTP/1.1\r\nHost: localhost\r\n\r\n",
        "GET /v1/sessions HTTP/1.1\r\nHost: localhost\r\n Host: localhost\r\n\r\n",
        "GET /v1/sessions HTTP/1.1\r\nHost: localhost\r\nX-Test: first\nsecond\r\n\r\n",
        "GET /v1/sessions HTTP/1.1\r\nHost: localhost\r\nContent-Length: 0\r\ncontent-length: 0\r\n\r\n",
        "GET /v1/sessions HTTP/1.1\r\nHost: localhost\r\nContent-Length: +0\r\n\r\n",
        "GET /v1/sessions HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n",
        "GET /v1/sessions HTTP/1.1\r\nHost: localhost\r\n\r\nextra",
        "POST /v1/sessions/backburner HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\n\r\n",
        "POST /v1/sessions/backburner HTTP/1.1\r\nHost: localhost\r\nContent-Length: 12\r\n\r\n{\"all\":true}",
        "POST /v1/sessions/backburner HTTP/1.1\r\nHost: localhost\r\nContent-Length: 12\r\n"
            + "Content-Type: text/plain\r\n\r\n{\"all\":true}",
        "POST /v1/sessions/backburner HTTP/1.1\r\nHost: localhost\r\nContent-Length: 12\r\n"
            + "Content-Type: application/json\r\n\r\n{\"all\":"
    ])
    func rejectsMalformedAndTruncatedHTTP(_ message: String) throws {
        var parser = ScriptingAPI.Parser()
        #expect(throws: ScriptingAPI.Failure.invalidRequest) {
            try parser.receive(Data(message.utf8), isComplete: true)
        }
    }

    @Test(arguments: [
        "{}", "[]", #"{"ids":null}"#, #"{"ids":true}"#, #"{"ids":["bad-uuid"]}"#, #"{"ids":[3]}"#,
        #"{"all":false}"#, #"{"all":1}"#, #"{"all":"true"}"#, #"{"all":true,"ids":[]}"#,
        #"{"all":true,"all":false}"#, #"{"ids":[],"ids":[]}"#, #"{"ids":[],"extra":0}"#,
        #"{"all":true,}"#, #"{"ids":["00000000-0000-0000-0000-000000000001",]}"#
    ])
    func rejectsAnythingOutsideTheSelectionShape(_ body: String) throws {
        var parser = ScriptingAPI.Parser()
        #expect(throws: ScriptingAPI.Failure.invalidRequest) {
            try parser.receive(Self.jsonRequest(body), isComplete: false)
        }
    }

    @Test func rejectsAllForOrderAndRejectsNonUTF8() throws {
        var order = ScriptingAPI.Parser()
        var nonUTF8 = ScriptingAPI.Parser()
        var utf16 = ScriptingAPI.Parser()
        let invalid = Data([123, 34, 255, 34, 125])
        let encoded = try #require(#"{"all":true}"#.data(using: .utf16LittleEndian))

        #expect(throws: ScriptingAPI.Failure.invalidRequest) {
            try order.receive(Self.jsonRequest(#"{"all":true}"#, route: "order", method: "PUT"), isComplete: false)
        }
        #expect(throws: ScriptingAPI.Failure.invalidRequest) {
            try nonUTF8.receive(Self.jsonRequest(invalid), isComplete: false)
        }
        #expect(throws: ScriptingAPI.Failure.invalidRequest) {
            try utf16.receive(Self.jsonRequest(encoded), isComplete: false)
        }
    }

    @Test func distinguishesUnknownRoutesWrongMethodsAndOversizeRequests() throws {
        var unknown = ScriptingAPI.Parser()
        var wrongMethod = ScriptingAPI.Parser()
        var largeBody = ScriptingAPI.Parser()
        var largeHeader = ScriptingAPI.Parser()

        #expect(throws: ScriptingAPI.Failure.notFound) {
            try unknown.receive(Data("POST /hook HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8), isComplete: false)
        }
        #expect(throws: ScriptingAPI.Failure.methodNotAllowed(allow: "GET")) {
            try wrongMethod.receive(
                Data("PUT /v1/sessions HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8),
                isComplete: false
            )
        }
        #expect(throws: ScriptingAPI.Failure.requestTooLarge) {
            let header = "POST /v1/sessions/backburner HTTP/1.1\r\nHost: localhost\r\n"
                + "Content-Length: 1048577\r\nContent-Type: application/json\r\n\r\n"
            _ = try largeBody.receive(Data(header.utf8), isComplete: false)
        }
        #expect(throws: ScriptingAPI.Failure.requestTooLarge) {
            try largeHeader.receive(Data(repeating: 65, count: 16385), isComplete: false)
        }
    }

    @Test(arguments: ["localhost", "localhost:8080", "127.0.0.1", "[::1]:8080", "[v1.local]"])
    func acceptsValidHostAuthorities(_ host: String) throws {
        var parser = ScriptingAPI.Parser()
        let command = try parser.receive(
            Data("GET /v1/sessions HTTP/1.1\r\nHost: \(host)\r\n\r\n".utf8),
            isComplete: false
        )
        guard case .list = command else {
            Issue.record("Expected a list command")
            return
        }
    }

    @Test func acceptsRequestsAtTheHeaderAndBodyLimits() throws {
        let prefix = "GET /v1/sessions HTTP/1.1\r\nHost: localhost\r\nX-Padding: "
        let suffix = "\r\n\r\n"
        let exactHeader = prefix + String(repeating: "a", count: 16384 - prefix.utf8.count - suffix.utf8.count)
        var headerParser = ScriptingAPI.Parser()
        var oversizedHeaderParser = ScriptingAPI.Parser()
        var bodyParser = ScriptingAPI.Parser()
        let json = #"{"all":true}"#
        let exactBody = json + String(repeating: " ", count: 1_048_576 - json.utf8.count)

        let list = try headerParser.receive(Data((exactHeader + suffix).utf8), isComplete: true)
        let backburner = try bodyParser.receive(Self.jsonRequest(exactBody), isComplete: true)
        guard case .list = list, case .backburner(.all) = backburner else {
            Issue.record("Expected complete commands at both size limits")
            return
        }
        #expect(throws: ScriptingAPI.Failure.requestTooLarge) {
            try oversizedHeaderParser.receive(Data((exactHeader + "a" + suffix).utf8), isComplete: true)
        }
    }

    private static func jsonRequest(_ body: String, route: String = "backburner", method: String = "POST") -> Data {
        jsonRequest(Data(body.utf8), route: route, method: method)
    }

    private static func jsonRequest(_ body: Data, route: String = "backburner", method: String = "POST") -> Data {
        let header = "\(method) /v1/sessions/\(route) HTTP/1.1\r\nHost: localhost\r\n"
            + "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n\r\n"
        return Data(header.utf8) + body
    }
}
