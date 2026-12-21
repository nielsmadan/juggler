import Darwin
import Foundation
@testable import Juggler
import Testing

@MainActor
enum ScriptingTestFixture {
    nonisolated struct Row: Decodable, Sendable {
        let id: UUID
        let terminalSessionID: String
        let agent: String
        let state: String
        let snoozedUntil: String?
        let isHidden: Bool
        let isPrioritized: Bool
        let isFocused: Bool
        let displayName: String
        let customName: String?
        let note: String?

        nonisolated init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(UUID.self, forKey: .id)
            terminalSessionID = try container.decode(String.self, forKey: .terminalSessionID)
            agent = try container.decode(String.self, forKey: .agent)
            state = try container.decode(String.self, forKey: .state)
            snoozedUntil = try container.decodeIfPresent(String.self, forKey: .snoozedUntil)
            isHidden = try container.decode(Bool.self, forKey: .isHidden)
            isPrioritized = try container.decode(Bool.self, forKey: .isPrioritized)
            isFocused = try container.decode(Bool.self, forKey: .isFocused)
            displayName = try container.decode(String.self, forKey: .displayName)
            customName = try container.decodeIfPresent(String.self, forKey: .customName)
            note = try container.decodeIfPresent(String.self, forKey: .note)
        }

        private enum CodingKeys: String, CodingKey {
            case id, terminalSessionID, agent, state, isHidden, isPrioritized, isFocused
            case displayName, customName, note, snoozedUntil
        }
    }

    nonisolated struct Controls: Equatable, Sendable {
        let mode: String
        let permissionFirst: Bool
        let autoNext: Bool
        let autoRestart: Bool
        let beacon: Bool
        let showsHidden: Bool
    }

    nonisolated struct Snapshot: Decodable, Sendable {
        let mode: String
        let sessions: [Row]

        nonisolated init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            mode = try container.decode(String.self, forKey: .mode)
            sessions = try container.decode([Row].self, forKey: .sessions)
        }

        private enum CodingKeys: String, CodingKey {
            case mode, sessions
        }
    }

    nonisolated struct CurlResponse: Sendable {
        let status: Int
        let body: Data

        func snapshot() throws -> Snapshot {
            try JSONDecoder().decode(Snapshot.self, from: body)
        }

        func rows() throws -> [Row] {
            try snapshot().sessions
        }

        func controls() throws -> Controls {
            try JSONDecoder().decode(Controls.self, from: body)
        }

        func error() throws -> String? {
            try JSONDecoder().decode([String: String].self, from: body)["error"]
        }
    }

    nonisolated static func curl(
        _ socket: URL, route: String? = nil, path: String = "/v1/sessions", method: String = "GET", body: String? = nil
    ) async throws -> CurlResponse {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(with: Result {
                    let process = Process()
                    let stdout = Pipe()
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
                    var arguments = [
                        "--disable", "--silent", "--show-error", "--noproxy", "*", "--max-time", "8",
                        "--unix-socket", socket.path, "--write-out", "\n%{http_code}", "--request", method
                    ]
                    if let body {
                        arguments += ["--header", "Content-Type: application/json", "--data-binary", body]
                    }
                    let target = route.map { "\(path)/\($0)" } ?? path
                    process.arguments = arguments + ["http://localhost\(target)"]
                    process.standardOutput = stdout
                    try process.run()
                    let bytes = stdout.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    try #require(process.terminationStatus == 0)
                    let separator = try #require(bytes.lastIndex(of: 10))
                    let statusText = try #require(String(bytes: bytes[(separator + 1)...], encoding: .utf8))
                    let status = try #require(Int(statusText))
                    return CurlResponse(status: status, body: Data(bytes[..<separator]))
                })
            }
        }
    }

    static func withServer(
        sessions: [Session] = [], ready: Bool = true, body: (ScriptingServer, URL) async throws -> Void
    ) async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("private", isDirectory: true)
        let server = makeServer(in: directory, sessions: sessions)
        try await server.start()
        if ready { await server.markReady() }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
            #expect(attributes[.posixPermissions] as? Int == 0o700)
            try await body(server, directory.appendingPathComponent("api.sock"))
        } catch {
            await server.stop()
            throw error
        }
        await server.stop()
    }

    static func makeServer(in directory: URL, filename: String = "api.sock",
                           sessions: [Session] = []) -> ScriptingServer {
        let manager = TestFixtures.isolatedSessionManager()
        manager.testSetSessions(sessions)
        return ScriptingServer(sessionManager: manager, directory: directory, filename: filename)
    }

    static func temporaryDirectory() throws -> URL {
        var template = "/private/tmp/jug-script.XXXXXX".utf8CString
        return try template.withUnsafeMutableBufferPointer { buffer in
            let start = try #require(buffer.baseAddress)
            let path = try #require(mkdtemp(start))
            return URL(fileURLWithPath: String(cString: path), isDirectory: true)
        }
    }
}

extension ScriptingTestFixture.Controls: Decodable {
    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = try container.decode(String.self, forKey: .mode)
        permissionFirst = try container.decode(Bool.self, forKey: .permissionFirst)
        autoNext = try container.decode(Bool.self, forKey: .autoNext)
        autoRestart = try container.decode(Bool.self, forKey: .autoRestart)
        beacon = try container.decode(Bool.self, forKey: .beacon)
        showsHidden = try container.decode(Bool.self, forKey: .showsHidden)
    }

    private enum CodingKeys: String, CodingKey {
        case mode, permissionFirst, autoNext, autoRestart, beacon, showsHidden
    }
}
