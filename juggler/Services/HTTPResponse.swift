import Foundation

nonisolated struct HTTPResponse: Sendable {
    enum Status: Int {
        case ok = 200
        case badRequest = 400
        case notFound = 404
        case methodNotAllowed = 405
        case conflict = 409
        case contentTooLarge = 413
        case expectationFailed = 417
        case internalServerError = 500
        case serviceUnavailable = 503

        var reasonPhrase: String {
            switch self {
            case .ok: "OK"
            case .badRequest: "Bad Request"
            case .notFound: "Not Found"
            case .methodNotAllowed: "Method Not Allowed"
            case .conflict: "Conflict"
            case .contentTooLarge: "Content Too Large"
            case .expectationFailed: "Expectation Failed"
            case .internalServerError: "Internal Server Error"
            case .serviceUnavailable: "Service Unavailable"
            }
        }
    }

    var status: Int { httpStatus.rawValue }

    private let httpStatus: Status
    private let body: Data
    private let allow: String?

    init(status: Status, body: String, allow: String? = nil) {
        self.init(status: status, bytes: Data(body.utf8), allow: allow)
    }

    init(status: Status, bytes: Data, allow: String? = nil) {
        httpStatus = status
        body = bytes
        self.allow = allow
    }

    func serialize() -> Data {
        let allowHeader = allow.map { "Allow: \($0)\r\n" } ?? ""
        let header = "HTTP/1.1 \(status) \(httpStatus.reasonPhrase)\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(body.count)\r\n\(allowHeader)Connection: close\r\n\r\n"
        var response = Data()
        response.reserveCapacity(header.utf8.count + body.count)
        response.append(contentsOf: header.utf8)
        response.append(body)
        return response
    }
}
