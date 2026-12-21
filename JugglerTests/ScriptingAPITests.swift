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
        var patch = ScriptingAPI.Parser()

        let orderCommand = try order.receive(
            Self.jsonRequest(#"{"ids":[]}"#, path: "/v1/sessions/order", method: "PUT"),
            isComplete: false
        )
        let patchCommand = try patch.receive(
            Self.jsonRequest(#"{"all":true,"backburnered":false}"#),
            isComplete: false
        )

        #expect(orderCommand == .order([]))
        #expect(patchCommand == .patchSessions(.all, ScriptSessionPatch(backburnered: false)))
    }

    @Test func parsesSingleSessionPatchDismissSendToBackAndControls() throws {
        let id = UUID()
        var singlePatch = ScriptingAPI.Parser()
        var deleteSession = ScriptingAPI.Parser()
        var batchDismiss = ScriptingAPI.Parser()
        var sendToBack = ScriptingAPI.Parser()
        var getControls = ScriptingAPI.Parser()
        var patchControls = ScriptingAPI.Parser()

        let patchBody = #"{"backburnered":true,"isHidden":false,"isPrioritized":true,"customName":null,"note":"focus"}"#
        let patched = try singlePatch.receive(
            Self.jsonRequest(patchBody, path: "/v1/sessions/\(id.uuidString)", method: "PATCH"),
            isComplete: false
        )
        #expect(patched == .patchSessions(
            .ids([id]),
            ScriptSessionPatch(
                backburnered: true,
                isHidden: false,
                isPrioritized: true,
                customName: .clear,
                note: .set("focus")
            )
        ))

        let deleted = try deleteSession.receive(
            Data("DELETE /v1/sessions/\(id.uuidString) HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8),
            isComplete: false
        )
        #expect(deleted == .dismissSessions(.ids([id])))

        var batchPatchParser = ScriptingAPI.Parser()
        let batchPatch = try batchPatchParser.receive(
            Self.jsonRequest(
                #"{"ids":["\#(id.uuidString)"],"customName":"tail\\","note":"a:b,c{d}"}"#,
                path: "/v1/sessions",
                method: "PATCH"
            ),
            isComplete: false
        )
        #expect(batchPatch == .patchSessions(
            .ids([id]),
            ScriptSessionPatch(customName: .set(#"tail\"#), note: .set("a:b,c{d}"))
        ))

        var dismissIDsParser = ScriptingAPI.Parser()
        let dismissIDs = try dismissIDsParser.receive(
            Self.jsonRequest(#"{"ids":["\#(id.uuidString)"]}"#, path: "/v1/sessions/dismiss", method: "POST"),
            isComplete: false
        )
        #expect(dismissIDs == .dismissSessions(.ids([id])))

        let dismissed = try batchDismiss.receive(
            Self.jsonRequest(#"{"all":true}"#, path: "/v1/sessions/dismiss", method: "POST"),
            isComplete: false
        )
        #expect(dismissed == .dismissSessions(.all))

        let sentBack = try sendToBack.receive(
            Data("POST /v1/sessions/\(id.uuidString)/send-to-back HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8),
            isComplete: false
        )
        #expect(sentBack == .sendToBack(id))

        let controlsRead = try getControls.receive(
            Data("GET /v1/controls HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8),
            isComplete: false
        )
        #expect(controlsRead == .getControls)

        let controlsBody = #"{"mode":"grouped","permissionFirst":true,"autoNext":true,"autoRestart":false,"beacon":false,"showsHidden":true}"#
        let controlsWrite = try patchControls.receive(
            Self.jsonRequest(controlsBody, path: "/v1/controls", method: "PATCH"),
            isComplete: false
        )
        #expect(controlsWrite == .patchControls(ScriptControlsPatch(
            mode: .grouped,
            permissionFirst: true,
            autoNext: true,
            autoRestart: false,
            beacon: false,
            showsHidden: true
        )))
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
        "PATCH /v1/sessions HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\n\r\n",
        "PATCH /v1/sessions HTTP/1.1\r\nHost: localhost\r\nContent-Length: 32\r\n\r\n{\"all\":true,\"backburnered\":true}",
        "PATCH /v1/sessions HTTP/1.1\r\nHost: localhost\r\nContent-Length: 32\r\n"
            + "Content-Type: text/plain\r\n\r\n{\"all\":true,\"backburnered\":true}",
        "PATCH /v1/sessions HTTP/1.1\r\nHost: localhost\r\nContent-Length: 32\r\n"
            + "Content-Type: application/json\r\n\r\n{\"all\":",
        "DELETE /v1/sessions/00000000-0000-0000-0000-000000000001 HTTP/1.1\r\nHost: localhost\r\n"
            + "Content-Length: 2\r\nContent-Type: application/json\r\n\r\n{}",
        "POST /v1/sessions/00000000-0000-0000-0000-000000000001/send-to-back HTTP/1.1\r\nHost: localhost\r\n"
            + "Content-Length: 2\r\nContent-Type: application/json\r\n\r\n{}",
        "GET /v1/controls HTTP/1.1\r\nHost: localhost\r\nContent-Length: 2\r\nContent-Type: application/json\r\n\r\n{}"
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
        #"{"all":true,"isHidden":true}"#, #"{"all":true,}"#,
        #"{"ids":["00000000-0000-0000-0000-000000000001",]}"#
    ])
    func rejectsInvalidSelectionShapes(_ body: String) throws {
        var parser = ScriptingAPI.Parser()
        #expect(throws: ScriptingAPI.Failure.invalidRequest) {
            try parser.receive(Self.jsonRequest(body, path: "/v1/sessions/dismiss", method: "POST"), isComplete: false)
        }
    }

    @Test(arguments: [
        "{}", "[]", #"{"all":true}"#, #"{"ids":[]}"#, #"{"ids":null,"isHidden":true}"#,
        #"{"ids":true,"isHidden":true}"#, #"{"ids":["bad-uuid"],"isHidden":true}"#,
        #"{"ids":[3],"isHidden":true}"#, #"{"all":false,"isHidden":true}"#, #"{"all":1,"isHidden":true}"#,
        #"{"all":"true","isHidden":true}"#, #"{"all":true,"ids":[],"isHidden":true}"#,
        #"{"all":true,"all":false,"isHidden":true}"#, #"{"ids":[],"ids":[],"isHidden":true}"#,
        #"{"all":true,"isHidden":true,"isHidden":false}"#, #"{"all":true,"isHidden":true,"\u0069sHidden":false}"#,
        #"{"ids":[],"isHidden":true,"extra":0}"#, #"{"all":true,"isHidden":null}"#,
        #"{"all":true,"isPrioritized":null}"#, #"{"all":true,"backburnered":null}"#,
        #"{"all":true,"customName":123}"#, #"{"all":true,"note":123}"#,
        #"{"all":true,"isHidden":true,}"#, #"{"all":true,"isHidden":true}{}"#,
        #"{"all":true,"isHidden":true} x"#, #"{"all":true,"customName":{}}"#,
        #"{"ids":["00000000-0000-0000-0000-000000000001",],"isHidden":true}"#
    ])
    func rejectsInvalidBatchPatchShapes(_ body: String) throws {
        var parser = ScriptingAPI.Parser()
        #expect(throws: ScriptingAPI.Failure.invalidRequest) {
            try parser.receive(Self.jsonRequest(body), isComplete: false)
        }
    }

    @Test(arguments: [
        "{}", #"{"ids":[]}"#, #"{"all":true,"isHidden":true}"#, #"{"isHidden":null}"#,
        #"{"backburnered":null}"#, #"{"isPrioritized":null}"#, #"{"note":true}"#,
        #"{"customName":42}"#, #"{"extra":true}"#, #"{"isHidden":true,"isHidden":false}"#,
        #"{"isHidden":true,"\u0069sHidden":false}"#, #"{"isHidden":true,}"#
    ])
    func rejectsInvalidSingleSessionPatchShapes(_ body: String) throws {
        let id = UUID()
        var parser = ScriptingAPI.Parser()
        #expect(throws: ScriptingAPI.Failure.invalidRequest) {
            try parser.receive(
                Self.jsonRequest(body, path: "/v1/sessions/\(id.uuidString)", method: "PATCH"),
                isComplete: false
            )
        }
    }

    @Test(arguments: [
        "{}", #"{"mode":"invalid"}"#, #"{"mode":"filo"}"#, #"{"mode":"fifo"}"#, #"{"mode":null}"#,
        #"{"permissionFirst":null}"#, #"{"autoNext":null}"#, #"{"autoRestart":null}"#,
        #"{"beacon":null}"#, #"{"showsHidden":null}"#, #"{"showsHidden":"true"}"#,
        #"{"extra":true}"#, #"{"beacon":true,"beacon":false}"#, #"{"beacon":true,}"#
    ])
    func rejectsInvalidControlsPatchShapes(_ body: String) throws {
        var parser = ScriptingAPI.Parser()
        #expect(throws: ScriptingAPI.Failure.invalidRequest) {
            try parser.receive(Self.jsonRequest(body, path: "/v1/controls", method: "PATCH"), isComplete: false)
        }
    }

    @Test(arguments: [("fair", ScriptQueueMode.fair), ("prio", .prio), ("static", .static), ("grouped", .grouped)])
    func parsesAllValidControlModes(wire: String, expected: ScriptQueueMode) throws {
        var parser = ScriptingAPI.Parser()
        let command = try parser.receive(
            Self.jsonRequest(#"{"mode":"\#(wire)"}"#, path: "/v1/controls", method: "PATCH"),
            isComplete: false
        )
        #expect(command == .patchControls(ScriptControlsPatch(mode: expected)))
    }

    @Test func rejectsEmbeddedNULBytesInJSONBodies() throws {
        let withNulInString = Data(#"{"all":true,"note":"a"#.utf8) + Data([0]) + Data(#"b"}"#.utf8)
        let withTrailingNul = Data(#"{"all":true,"isHidden":true}"#.utf8) + Data([0])
        for payload in [withNulInString, withTrailingNul] {
            var parser = ScriptingAPI.Parser()
            #expect(throws: ScriptingAPI.Failure.invalidRequest) {
                try parser.receive(Self.jsonRequest(payload), isComplete: false)
            }
        }
    }

    @Test func rejectsAllForOrderAndRejectsNonUTF8() throws {
        var order = ScriptingAPI.Parser()
        var nonUTF8 = ScriptingAPI.Parser()
        var utf16 = ScriptingAPI.Parser()
        let invalid = Data([123, 34, 255, 34, 125])
        let encoded = try #require(#"{"all":true,"isHidden":true}"#.data(using: .utf16LittleEndian))

        #expect(throws: ScriptingAPI.Failure.invalidRequest) {
            try order.receive(
                Self.jsonRequest(#"{"all":true}"#, path: "/v1/sessions/order", method: "PUT"),
                isComplete: false
            )
        }
        #expect(throws: ScriptingAPI.Failure.invalidRequest) {
            try nonUTF8.receive(Self.jsonRequest(invalid), isComplete: false)
        }
        #expect(throws: ScriptingAPI.Failure.invalidRequest) {
            try utf16.receive(Self.jsonRequest(encoded), isComplete: false)
        }
    }

    @Test func distinguishesUnknownRoutesWrongMethodsAndOversizeRequests() throws {
        let id = UUID()
        var unknown = ScriptingAPI.Parser()
        var badUUID = ScriptingAPI.Parser()
        var legacyRoute = ScriptingAPI.Parser()
        var wrongSessionsMethod = ScriptingAPI.Parser()
        var wrongItemMethod = ScriptingAPI.Parser()
        var wrongControlsMethod = ScriptingAPI.Parser()
        var largeBody = ScriptingAPI.Parser()
        var largeHeader = ScriptingAPI.Parser()

        #expect(throws: ScriptingAPI.Failure.notFound) {
            try unknown.receive(Data("POST /hook HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8), isComplete: false)
        }
        #expect(throws: ScriptingAPI.Failure.notFound) {
            try badUUID.receive(
                Data("DELETE /v1/sessions/not-a-uuid HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8),
                isComplete: false
            )
        }
        #expect(throws: ScriptingAPI.Failure.notFound) {
            try legacyRoute.receive(
                Data("POST /v1/sessions/backburner HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8),
                isComplete: false
            )
        }
        for path in [
            "/v1/sessions/reactivate",
            "/v1/sessions/not-a-uuid/send-to-back",
            "/v1/sessions/\(id.uuidString)/unknown"
        ] {
            var parser = ScriptingAPI.Parser()
            #expect(throws: ScriptingAPI.Failure.notFound) {
                try parser.receive(Data("POST \(path) HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8), isComplete: false)
            }
        }
        #expect(throws: ScriptingAPI.Failure.methodNotAllowed(allow: "GET, PATCH")) {
            try wrongSessionsMethod.receive(
                Data("PUT /v1/sessions HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8),
                isComplete: false
            )
        }
        #expect(throws: ScriptingAPI.Failure.methodNotAllowed(allow: "PATCH, DELETE")) {
            try wrongItemMethod.receive(
                Data("GET /v1/sessions/\(id.uuidString) HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8),
                isComplete: false
            )
        }
        #expect(throws: ScriptingAPI.Failure.methodNotAllowed(allow: "GET, PATCH")) {
            try wrongControlsMethod.receive(
                Data("POST /v1/controls HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8),
                isComplete: false
            )
        }
        for path in ["/v1/sessions/dismiss", "/v1/sessions/\(id.uuidString)/send-to-back"] {
            var parser = ScriptingAPI.Parser()
            #expect(throws: ScriptingAPI.Failure.methodNotAllowed(allow: "POST")) {
                try parser.receive(Data("GET \(path) HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8), isComplete: false)
            }
        }
        #expect(throws: ScriptingAPI.Failure.requestTooLarge) {
            let header = "PATCH /v1/sessions HTTP/1.1\r\nHost: localhost\r\n"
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
        #expect(command == .list)
    }

    @Test func acceptsRequestsAtTheHeaderAndBodyLimits() throws {
        let prefix = "GET /v1/sessions HTTP/1.1\r\nHost: localhost\r\nX-Padding: "
        let suffix = "\r\n\r\n"
        let exactHeader = prefix + String(repeating: "a", count: 16384 - prefix.utf8.count - suffix.utf8.count)
        var headerParser = ScriptingAPI.Parser()
        var oversizedHeaderParser = ScriptingAPI.Parser()
        var bodyParser = ScriptingAPI.Parser()
        let json = #"{"all":true,"backburnered":true}"#
        let exactBody = json + String(repeating: " ", count: 1_048_576 - json.utf8.count)

        let list = try headerParser.receive(Data((exactHeader + suffix).utf8), isComplete: true)
        let patched = try bodyParser.receive(Self.jsonRequest(exactBody), isComplete: true)
        #expect(list == .list)
        #expect(patched == .patchSessions(.all, ScriptSessionPatch(backburnered: true)))
        #expect(throws: ScriptingAPI.Failure.requestTooLarge) {
            try oversizedHeaderParser.receive(Data((exactHeader + "a" + suffix).utf8), isComplete: true)
        }
    }

    @Test(arguments: [
        "2028-02-29T13:02:03.456+01:00",
        "2028-02-29T12:02:03.456Z",
        "2028-02-29T07:02:03.456-05:00"
    ])
    func parsesOffsetDeadlineAndRoundTripsMilliseconds(_ timestamp: String) throws {
        var parser = ScriptingAPI.Parser()
        let command = try parser.receive(
            Self.jsonRequest(#"{"all":true,"snoozedUntil":"\#(timestamp)"}"#), isComplete: true
        )
        guard case let .patchSessions(.all, patch) = command, case let .set(date) = patch.snoozedUntil else {
            Issue.record("Expected deadline patch")
            return
        }
        #expect(ScriptTimestamp.format(date) == "2028-02-29T12:02:03.456Z")
        #expect(ScriptTimestamp.parse(ScriptTimestamp.format(date)) == date)
    }

    @Test(arguments: [
        ("2028-01-01T00:00:00Z", 0.0),
        ("2028-01-01T00:00:00.1Z", 0.1),
        ("2028-01-01T00:00:00.12Z", 0.12),
        ("2028-01-01T00:00:00.123Z", 0.123)
    ])
    func parsesSupportedFractions(_ timestamp: String, seconds: TimeInterval) throws {
        let date = try #require(ScriptTimestamp.parse(timestamp))
        let midnight = Date(timeIntervalSince1970: 1_830_297_600)
        #expect(abs(date.timeIntervalSince(midnight) - seconds) < 0.000001)
    }

    @Test func acceptsUpperBoundaryAfterApplyingOffset() throws {
        let date = try #require(ScriptTimestamp.parse("9999-12-31T22:59:59.999-01:00"))
        #expect(ScriptTimestamp.format(date) == "9999-12-31T23:59:59.999Z")
    }

    @Test(arguments: [
        "0001-01-01T00:00:00.000Z",
        "1500-01-01T00:00:00.123Z",
        "9999-12-31T23:59:59.999Z"
    ])
    func preservesWirePrecisionAcrossTheSupportedYearRange(timestamp: String) throws {
        let date = try #require(ScriptTimestamp.parse(timestamp))
        #expect(ScriptTimestamp.format(date) == timestamp)
        #expect(ScriptTimestamp.parse(ScriptTimestamp.format(date)) == date)
    }

    @Test(arguments: [
        "2027-02-29T12:00:00Z", "2028-04-31T12:00:00Z", "2028-01-01T24:00:00Z",
        "2028-01-01T12:60:00Z", "2028-01-01T12:00:60Z", "2028-01-01T12:00:00",
        "2028-01-01T12:00:00+24:00", "2028-01-01T12:00:00+01:60",
        "2028-01-01T12:00:00.Z", "2028-01-01T12:00:00Z ", "NaN",
        "2028-01-01T00:00:00.1234Z", "2028-01-01T00:00:00.123456789012Z",
        "9999-12-31T23:59:59.999-01:00", "0001-01-01T00:00:00.000+01:00"
    ])
    func rejectsInvalidDeadlineComponents(_ timestamp: String) throws {
        var parser = ScriptingAPI.Parser()
        #expect(throws: ScriptingAPI.Failure.invalidRequest) {
            try parser.receive(Self.jsonRequest(#"{"all":true,"snoozedUntil":"\#(timestamp)"}"#), isComplete: true)
        }
    }

    @Test(arguments: [
        #"{"snoozedUntil":42}"#, #"{"snoozedUntil":true}"#,
        #"{"snoozedUntil":null,"backburnered":false}"#,
        #"{"snoozedUntil":null,"snoozedUntil":null}"#
    ])
    func rejectsInvalidSnoozePatchShape(_ body: String) throws {
        var parser = ScriptingAPI.Parser()
        #expect(throws: ScriptingAPI.Failure.invalidRequest) {
            try parser.receive(Self.jsonRequest(body, path: "/v1/sessions/\(UUID())"), isComplete: true)
        }
    }

    private static func jsonRequest(
        _ body: String, path: String = "/v1/sessions", method: String = "PATCH"
    ) -> Data {
        jsonRequest(Data(body.utf8), path: path, method: method)
    }

    private static func jsonRequest(
        _ body: Data, path: String = "/v1/sessions", method: String = "PATCH"
    ) -> Data {
        let header = "\(method) \(path) HTTP/1.1\r\nHost: localhost\r\n"
            + "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n\r\n"
        return Data(header.utf8) + body
    }
}
