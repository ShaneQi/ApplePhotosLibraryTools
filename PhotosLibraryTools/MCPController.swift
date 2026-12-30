import AppKit
import LibraryMCP
import SwiftUI

/// Runs the MCP server for as long as the app does.
@MainActor @Observable
final class MCPController {
    static let port: UInt16 = 8717

    private(set) var status = HTTPServer.Status.starting
    private let model: LibraryModel
    private let token: String
    private var server: HTTPServer?

    init(model: LibraryModel) {
        self.model = model
        token = Self.savedToken()
        start()
    }

    func start() {
        server?.stop()
        status = .starting
        let handler = MCPHandler { [model] in try await model.snapshot() }
        do {
            server = try HTTPServer(port: Self.port, token: token, handler: handler) { [weak self] status in
                Task { @MainActor in self?.status = status }
            }
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    var url: String { "http://127.0.0.1:\(Self.port)/mcp" }

    var claudeCodeCommand: String {
        "claude mcp add --scope user --transport http photos-library \(url) --header \"Authorization: Bearer \(token)\""
    }

    var jsonConfiguration: String {
        """
        {
          "mcpServers": {
            "photos-library": {
              "type": "http",
              "url": "\(url)",
              "headers": { "Authorization": "Bearer \(token)" }
            }
          }
        }
        """
    }

    /// Kept between launches so clients only need setting up once.
    private static func savedToken() -> String {
        if let token = UserDefaults.standard.string(forKey: "mcpToken") { return token }
        // SystemRandomNumberGenerator is cryptographically secure.
        let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
        UserDefaults.standard.set(token, forKey: "mcpToken")
        return token
    }
}

struct MCPMenu: View {
    let server: MCPController

    var body: some View {
        switch server.status {
        case .starting: Text("Starting…")
        case .running: Text("Running at \(server.url)")
        case .failed(let message):
            Text("Not Running: \(message)")
            Button("Try Again") { server.start() }
        }
        Divider()
        Button("Copy Claude Code Command") { copy(server.claudeCodeCommand) }
        Button("Copy JSON Configuration") { copy(server.jsonConfiguration) }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
