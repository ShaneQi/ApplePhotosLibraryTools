import DemoLibrary
import Foundation
import PhotosLibraryKit
import Testing
@testable import LibraryMCP

/// A demo library and a handler that reads it.
private final class Fixture: Sendable {
    let url: URL
    let handler: MCPHandler

    init(_ assets: [DemoLibrary.DemoAsset], selection: Set<String> = [], images: Bool = false) throws {
        url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).photoslibrary")
        try DemoLibrary.create(at: url, assets: assets, withImages: images)
        let library = PhotosLibrary(url: url)
        let loaded = try library.loadAssets()
        handler = MCPHandler { LibrarySnapshot(library: library, assets: loaded, selection: selection) }
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func send(_ method: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        let reply = try #require(await handler.handle(body))
        return try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
    }

    func result(_ tool: String, _ arguments: [String: Any] = [:]) async throws -> [String: Any] {
        try #require(try await send("tools/call", ["name": tool, "arguments": arguments])["result"] as? [String: Any])
    }

    /// The JSON a tool returned as text.
    func call(_ tool: String, _ arguments: [String: Any] = [:]) async throws -> [String: Any] {
        let result = try await result(tool, arguments)
        #expect(result["isError"] == nil)
        let content = try #require(result["content"] as? [[String: Any]])
        let text = try #require(content.first?["text"] as? String)
        return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    func filenames(_ arguments: [String: Any]) async throws -> [String] {
        let items = try #require(try await call("search_items", arguments)["items"] as? [[String: Any]])
        return items.compactMap { $0["filename"] as? String }
    }
}

private func demo(_ name: String, _ change: (inout DemoLibrary.DemoAsset) -> Void = { _ in }) -> DemoLibrary.DemoAsset {
    var asset = DemoLibrary.DemoAsset()
    asset.filename = name
    change(&asset)
    return asset
}

@Test func negotiatesVersionAndListsTools() async throws {
    let fixture = try Fixture([])
    let old = try await fixture.send("initialize", ["protocolVersion": "2025-06-18"])["result"] as? [String: Any]
    #expect(old?["protocolVersion"] as? String == "2025-06-18")
    let unknown = try await fixture.send("initialize", ["protocolVersion": "1999-01-01"])["result"] as? [String: Any]
    #expect(unknown?["protocolVersion"] as? String == MCPHandler.protocolVersions[0])
    let tools = try await fixture.send("tools/list")["result"] as? [String: Any]
    let names = (tools?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
    #expect(Set(names ?? []) == LibraryTools.names)
}

@Test func followsJSONRPC() async throws {
    let fixture = try Fixture([])
    #expect(await fixture.handler.handle(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)) == nil)
    #expect((try await fixture.send("nope")["error"] as? [String: Any])?["code"] as? Int == -32601)
    #expect((try await fixture.send("tools/call", ["name": "nope"])["error"] as? [String: Any])?["code"] as? Int == -32602)
    let garbage = try #require(await fixture.handler.handle(Data("{".utf8)))
    #expect(String(decoding: garbage, as: UTF8.self).contains("-32700"))
}

@Test func searchesAndPages() async throws {
    let fixture = try Fixture([
        demo("a.HEIC") { $0.taken = 0; $0.size = 3; $0.albums = ["Garden"]; $0.favorite = true },
        demo("b.HEIC") { $0.taken = 86_400 * 10; $0.size = 2; $0.people = ["Ada"]; $0.inSharedLibrary = true },
        demo("c.MOV") { $0.taken = 86_400 * 20; $0.size = 1; $0.kind = 1 },
        demo("d.HEIC") { $0.trashed = true },
    ])
    #expect(try await fixture.filenames([:]) == ["c.MOV", "b.HEIC", "a.HEIC"])
    #expect(try await fixture.filenames(["sort": "size"]) == ["a.HEIC", "b.HEIC", "c.MOV"])
    #expect(try await fixture.filenames(["album": "garden"]) == ["a.HEIC"])
    #expect(try await fixture.filenames(["person": "Ada"]) == ["b.HEIC"])
    #expect(try await fixture.filenames(["query": "video"]) == ["c.MOV"])
    #expect(try await fixture.filenames(["favorite": true]) == ["a.HEIC"])
    #expect(try await fixture.filenames(["filter": "shared_library"]) == ["b.HEIC"])
    #expect(try await fixture.filenames(["filter": "recently_deleted"]) == ["d.HEIC"])
    #expect(try await fixture.filenames(["taken_from": "2001-01-05", "taken_to": "2001-01-15"]) == ["b.HEIC"])
    let page = try await fixture.call("search_items", ["limit": 2])
    #expect(page["total"] as? Int == 3)
    #expect(page["next_offset"] as? Int == 2)
    #expect(try await fixture.filenames(["limit": 2, "offset": 2]) == ["a.HEIC"])
}

@Test func plainEndDateIncludesTheWholeDay() async throws {
    let noon = try #require(Calendar.current.date(from: DateComponents(year: 2024, month: 5, day: 6, hour: 12)))
    let fixture = try Fixture([demo("a.HEIC") { $0.taken = noon.timeIntervalSinceReferenceDate }])
    #expect(try await fixture.filenames(["taken_from": "2024-05-06", "taken_to": "2024-05-06"]) == ["a.HEIC"])
    #expect(try await fixture.filenames(["taken_to": "2024-05-05"]) == [])
}

@Test func explainsBadArguments() async throws {
    let fixture = try Fixture([demo("a.HEIC")])
    for arguments in [["limit": 0], ["limit": 1000], ["filter": "hidden"], ["taken_from": "May"], ["favorite": 1], ["query": 5]] as [[String: Any]] {
        #expect(try await fixture.result("search_items", arguments)["isError"] as? Bool == true)
    }
    #expect(try await fixture.result("get_item")["isError"] as? Bool == true)
}

@Test func neverExposesHiddenItems() async throws {
    let hidden = demo("secret.HEIC") { $0.hidden = true; $0.albums = ["Secret"] }
    let fixture = try Fixture([hidden, demo("a.HEIC")], selection: [hidden.uuid], images: true)
    #expect(try await fixture.filenames(["filter": "everything"]) == ["a.HEIC"])
    #expect(try await fixture.call("get_selection")["total"] as? Int == 0)
    #expect(try await fixture.call("get_library_summary")["items"] as? Int == 1)
    #expect((try await fixture.call("list_names", ["type": "albums"])["names"] as? [Any])?.isEmpty == true)
    #expect(try await fixture.result("get_item", ["id": hidden.uuid])["isError"] as? Bool == true)
    #expect(try await fixture.result("get_item_image", ["id": hidden.uuid])["isError"] as? Bool == true)
}

@Test func returnsDetailsSelectionAndImage() async throws {
    let asset = demo("a.HEIC") { $0.make = "Apple"; $0.model = "iPhone 15"; $0.latitude = 1; $0.longitude = 2; $0.caption = "Hi" }
    let fixture = try Fixture([asset, demo("b.HEIC")], selection: [asset.uuid], images: true)
    let details = try await fixture.call("get_item", ["id": asset.uuid])
    #expect(details["caption"] as? String == "Hi")
    #expect((details["camera"] as? [String: Any])?["name"] as? String == "Apple iPhone 15")
    #expect((details["location"] as? [String: Any])?["longitude"] as? Double == 2)
    #expect(try await fixture.call("get_selection")["total"] as? Int == 1)
    let content = try await fixture.result("get_item_image", ["id": asset.uuid])["content"] as? [[String: Any]]
    let data = try #require(Data(base64Encoded: content?.first?["data"] as? String ?? ""))
    #expect(data.starts(with: [0xFF, 0xD8]))
}

@Test func servesOnlyAuthorizedLocalRequests() async throws {
    let fixture = try Fixture([demo("a.HEIC")])
    let (statuses, continuation) = AsyncStream.makeStream(of: HTTPServer.Status.self)
    let server = try HTTPServer(port: 0, token: "secret", handler: fixture.handler) { continuation.yield($0) }
    defer { server.stop() }
    guard case .running(let port) = await statuses.first(where: { _ in true }) else {
        Issue.record("The server did not start")
        return
    }

    func status(method: String = "POST", path: String = "/mcp", _ headers: [String: String]) async throws -> (Int, Data) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        request.httpMethod = method
        if method == "POST" { request.httpBody = Data(#"{"jsonrpc":"2.0","id":7,"method":"ping"}"#.utf8) }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }
    let auth = ["Authorization": "Bearer secret"]
    let ok = try await status(auth)
    #expect(ok.0 == 200)
    #expect(String(decoding: ok.1, as: UTF8.self).contains(#""id":7"#))
    #expect(try await status([:]).0 == 401)
    #expect(try await status(["Authorization": "Bearer wrong!"]).0 == 401)
    #expect(try await status(auth.merging(["Origin": "https://example.com"]) { $1 }).0 == 403)
    #expect(try await status(method: "GET", auth).0 == 405)
    #expect(try await status(path: "/", auth).0 == 404)
}

@Test func reportsAPortInUse() async throws {
    let handler = MCPHandler { throw ToolError("unused") }
    let (first, firstContinuation) = AsyncStream.makeStream(of: HTTPServer.Status.self)
    let one = try HTTPServer(port: 0, token: "t", handler: handler) { firstContinuation.yield($0) }
    defer { one.stop() }
    guard case .running(let port) = await first.first(where: { _ in true }) else {
        Issue.record("The server did not start")
        return
    }
    let (second, secondContinuation) = AsyncStream.makeStream(of: HTTPServer.Status.self)
    do {
        let two = try HTTPServer(port: port, token: "t", handler: handler) { secondContinuation.yield($0) }
        defer { two.stop() }
        guard case .failed = await second.first(where: { _ in true }) else {
            Issue.record("Two servers share a port")
            return
        }
    } catch {
        // Failing right away is fine too.
    }
}

@Test func parsesRequestsInPieces() {
    let whole = Data("POST /mcp?x=1 HTTP/1.1\r\nHost: localhost:1\r\nContent-Length: 4\r\n\r\nabcd".utf8)
    func parse(_ data: Data) -> HTTPRequest.ParseResult { HTTPRequest.parse(data, maxHeader: 100, maxBody: 10) }
    for length in 0..<whole.count { #expect(parse(whole.prefix(length)) == .incomplete) }
    #expect(parse(whole) == .complete(HTTPRequest(
        method: "POST", path: "/mcp", headers: ["host": "localhost:1", "content-length": "4"], body: Data("abcd".utf8))))
    #expect(parse(Data("POST / HTTP/1.1\r\nContent-Length: 11\r\n\r\n".utf8)) == .invalid(status: 413))
    #expect(parse(Data("POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n".utf8)) == .invalid(status: 400))
    #expect(parse(Data(repeating: 65, count: 101)) == .invalid(status: 431))
}
