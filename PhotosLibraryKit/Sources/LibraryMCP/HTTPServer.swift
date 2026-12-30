import Foundation
import Network

/// A minimal HTTP/1.1 server for MCP's Streamable HTTP transport: one JSON response per POST.
/// It listens on the loopback address only.
public final class HTTPServer: Sendable {
    public enum Status: Sendable, Equatable {
        case starting
        case running(port: UInt16)
        case failed(String)
    }

    private static let maxHeaderBytes = 32 * 1024
    private static let maxBodyBytes = 1024 * 1024

    private let listener: NWListener
    private let queue = DispatchQueue(label: "LibraryMCP.HTTPServer")
    private let token: String
    private let handler: MCPHandler

    /// Pass port 0 to let the system choose one.
    public init(
        port: UInt16, token: String, handler: MCPHandler, onStatus: @escaping @Sendable (Status) -> Void
    ) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? .any)
        listener = try NWListener(using: parameters)
        self.token = token
        self.handler = handler
        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready: onStatus(.running(port: listener?.port?.rawValue ?? port))
            // A port that is in use is reported as "waiting".
            case .waiting(let error), .failed(let error):
                listener?.cancel()
                onStatus(.failed(error.localizedDescription))
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            connection.start(queue: queue)
            // Don't let idle clients hold connections open.
            queue.asyncAfter(deadline: .now() + 120) { connection.cancel() }
            receive(on: connection, buffer: Data())
        }
        listener.start(queue: queue)
    }

    deinit { listener.cancel() }

    public func stop() { listener.cancel() }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isDone, error in
            guard let self else { return connection.cancel() }
            let buffer = buffer + (data ?? Data())
            switch HTTPRequest.parse(buffer, maxHeader: Self.maxHeaderBytes, maxBody: Self.maxBodyBytes) {
            case .incomplete:
                if isDone || error != nil { connection.cancel() } else { receive(on: connection, buffer: buffer) }
            case .invalid(let status):
                send(HTTPResponse(status: status), on: connection)
            case .complete(let request):
                Task { self.send(await self.respond(to: request), on: connection) }
            }
        }
    }

    private func send(_ response: HTTPResponse, on connection: NWConnection) {
        connection.send(content: response.data, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
    }

    private func respond(to request: HTTPRequest) async -> HTTPResponse {
        // Web pages must not reach this server, including by pointing their own domain at 127.0.0.1.
        guard request.headers["origin"] == nil, Self.isLoopback(request.headers["host"]) else {
            return HTTPResponse(status: 403)
        }
        guard request.path == "/mcp" else { return HTTPResponse(status: 404) }
        guard Self.matches(request.headers["authorization"] ?? "", "Bearer " + token) else {
            return HTTPResponse(status: 401)
        }
        // No server-initiated messages and no sessions, so GET and DELETE don't apply.
        guard request.method == "POST" else { return HTTPResponse(status: 405) }
        guard let body = await handler.handle(request.body) else { return HTTPResponse(status: 202) }
        return HTTPResponse(status: 200, body: body)
    }

    private static func isLoopback(_ host: String?) -> Bool {
        guard let name = host?.split(separator: ":").first else { return false }
        return name == "127.0.0.1" || name.lowercased() == "localhost"
    }

    /// Takes the same time wherever the strings differ.
    private static func matches(_ a: String, _ b: String) -> Bool {
        let (a, b) = (Array(a.utf8), Array(b.utf8))
        return a.count == b.count && zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

struct HTTPRequest: Equatable {
    enum ParseResult: Equatable {
        case incomplete
        case invalid(status: Int)
        case complete(HTTPRequest)
    }

    var method: String
    var path: String
    var headers: [String: String]
    var body: Data

    static func parse(_ data: Data, maxHeader: Int, maxBody: Int) -> ParseResult {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count > maxHeader ? .invalid(status: 431) : .incomplete
        }
        guard let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else {
            return .invalid(status: 400)
        }
        let lines = head.components(separatedBy: "\r\n")
        let start = lines[0].split(separator: " ")
        guard start.count == 3 else { return .invalid(status: 400) }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return .invalid(status: 400) }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers["transfer-encoding"] == nil else { return .invalid(status: 411) }
        guard let length = Int(headers["content-length"] ?? "0"), length >= 0 else { return .invalid(status: 400) }
        guard length <= maxBody else { return .invalid(status: 413) }
        let body = data[end.upperBound...]
        guard body.count >= length else { return .incomplete }
        let path = start[1].split(separator: "?").first.map(String.init) ?? "/"
        return .complete(HTTPRequest(
            method: String(start[0]), path: path, headers: headers, body: Data(body.prefix(length))))
    }
}

private struct HTTPResponse {
    var status: Int
    var body = Data()

    private static let reasons = [
        200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
        405: "Method Not Allowed", 411: "Length Required", 413: "Content Too Large", 431: "Headers Too Large",
    ]

    var data: Data {
        var head = "HTTP/1.1 \(status) \(Self.reasons[status] ?? "Error")\r\n"
        if status == 405 { head += "Allow: POST\r\n" }
        if !body.isEmpty { head += "Content-Type: application/json\r\n" }
        head += "Content-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }
}
