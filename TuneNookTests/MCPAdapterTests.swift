import Foundation
import MCP
import os
import Testing
@testable import TuneNook

@MainActor
struct MCPAdapterTests {
    let temporary: TemporaryStore
    let tools: TuneNookTools

    init() throws {
        temporary = try TemporaryStore(now: .now)
        tools = TuneNookTools(store: temporary.store, stations: [])
    }

    /// Starts `server` on one end of an in-memory pair and returns a connected, initialized client.
    func connectClient(to server: MCP.Server) async throws -> Client {
        let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
        try await server.start(transport: serverTransport)
        let client = Client(name: "test-client", version: "1.0.0")
        _ = try await client.connect(transport: clientTransport)
        return client
    }

    func text(_ content: [MCP.Tool.Content]) throws -> String {
        guard case .text(let text, _, _) = try #require(content.first) else {
            Issue.record("expected text content")
            return ""
        }
        return text
    }

    @Test func catalogMatchesToolLayer() {
        #expect(MCPToolCatalog.tools.map(\.name) == TuneNookTools.toolNames)
        for tool in MCPToolCatalog.tools {
            #expect(tool.inputSchema.objectValue?["type"]?.stringValue == "object", "\(tool.name)")
            #expect(tool.inputSchema.objectValue?["properties"]?.objectValue != nil, "\(tool.name)")
            #expect(tool.inputSchema.objectValue?["required"]?.arrayValue != nil, "\(tool.name)")
            #expect(tool.description?.isEmpty == false, "\(tool.name)")
            #expect(tool.annotations.openWorldHint == false, "\(tool.name)")
        }
        let readOnly = Set(MCPToolCatalog.tools.filter { $0.annotations.readOnlyHint == true }.map(\.name))
        #expect(readOnly == ["list_topics", "list_tasks", "get_settings", "list_sessions", "get_progress"])
        let destructive = Set(MCPToolCatalog.tools.filter { $0.annotations.destructiveHint == true }.map(\.name))
        #expect(destructive == ["delete_topic", "delete_task"])
    }

    @Test func listToolsOverMCP() async throws {
        let server = await MCPServerFactory.makeServer(tools: tools, version: "1.0.0")
        let client = try await connectClient(to: server)
        let (listed, _) = try await client.listTools()
        #expect(listed.count == 12)
        #expect(listed.map(\.name) == TuneNookTools.toolNames)
        await client.disconnect()
        await server.stop()
    }

    @Test func callToolRoundTrip() async throws {
        let server = await MCPServerFactory.makeServer(tools: tools, version: "1.0.0")
        let client = try await connectClient(to: server)
        let created = try await client.callTool(name: "create_topic", arguments: ["name": "Thesis"])
        #expect(created.isError != true)
        let (content, isError) = try await client.callTool(name: "list_topics", arguments: [:])
        #expect(isError != true)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(text(content).utf8)) as? [String: Any])
        let topics = try #require(json["topics"] as? [[String: Any]])
        #expect(topics.count == 1)
        #expect(topics.first?["name"] as? String == "Thesis")
        await client.disconnect()
        await server.stop()
    }

    @Test func toolErrorBecomesIsError() async throws {
        let server = await MCPServerFactory.makeServer(tools: tools, version: "1.0.0")
        let client = try await connectClient(to: server)
        let (content, isError) = try await client.callTool(name: "create_task", arguments: ["title": "A"])
        #expect(isError == true)
        #expect(try text(content).contains("topic"))
        await client.disconnect()
        await server.stop()
    }

    /// The SDK `Server` refuses a second `initialize` ("Server is already initialized"), so a restarted
    /// client needs a fresh server; `MCPServerHost` provides one per handshake.
    @Test func secondInitializeSucceeds() async throws {
        let host = MCPServerHost(tools: tools, version: "1.0.0")
        for _ in 0..<2 {
            let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
            try await host.attach(transport: serverTransport)
            let client = Client(name: "test-client", version: "1.0.0")
            _ = try await client.connect(transport: clientTransport)
            let (listed, _) = try await client.listTools()
            #expect(listed.count == 12)
            await client.disconnect()
        }
        await host.stop()
    }

    @Test func sameServerRefusesSecondInitialize() async throws {
        let server = await MCPServerFactory.makeServer(tools: tools, version: "1.0.0")
        let first = try await connectClient(to: server)
        await first.disconnect()
        await server.stop()
        await #expect(throws: (any Error).self) { _ = try await connectClient(to: server) }
        await server.stop()
    }

    /// Keeps the main thread for itself until every tool has answered.
    @Test func toolsDoNotNeedTheMainThread() throws {
        let topic = try JSONDecoder().decode(
            ID.self, from: tools.call("create_topic", arguments: Data(#"{"name":"T"}"#.utf8))).id
        let today = temporary.store.locale.calendar.dateComponents([.year, .month, .day], from: .now)
        let deadline = String(format: "%04d-%02d-%02d", today.year!, today.month!, today.day!)
        let task = try JSONDecoder().decode(ID.self, from: tools.call("create_task", arguments: Data(
            #"{"title":"A","topic_id":"\#(topic)","deadline":"\#(deadline)"}"#.utf8))).id
        let calls = [
            ("list_topics", "{}"), ("create_topic", #"{"name":"X"}"#), ("update_topic", #"{"id":"\#(topic)","name":"Y"}"#),
            ("create_task", #"{"title":"B","topic_id":"\#(topic)","deadline":"\#(deadline)"}"#),
            ("update_task", #"{"id":"\#(task)","done":true}"#), ("delete_task", #"{"id":"\#(task)"}"#),
            ("list_tasks", "{}"), ("get_settings", "{}"), ("update_settings", #"{"focus_minutes":30}"#),
            ("list_sessions", "{}"), ("get_progress", "{}"), ("delete_topic", #"{"id":"\#(topic)"}"#),
        ]
        #expect(Set(calls.map(\.0)) == Set(TuneNookTools.toolNames))
        let (done, onMain) = (DispatchSemaphore(value: 0), OSAllocatedUnfairLock(initialState: false))
        let onThread = TuneNookTools(store: temporary.store, stations: [], now: {
            if pthread_main_np() != 0 { onMain.withLock { $0 = true } }
            return Date()
        })
        _ = Task.detached {
            for (name, arguments) in calls { _ = try await onThread.run(name, arguments: Data(arguments.utf8)) }
            done.signal()
        }
        #expect(done.wait(timeout: .now() + 20) == .success)
        #expect(!onMain.withLock { $0 })
        #expect(try temporary.store.topics().map(\.name) == ["X"])
    }

    private struct ID: Decodable { let id: String }

    /// Tools that wait for another process to finish writing don't keep the timer waiting, which ticks on the
    /// main actor.
    @Test func toolsWaitingForTheStoreLetTheTimerTick() async throws {
        let store = temporary.store
        _ = try store.timerStart(now: .now)
        let other = try OtherConnection(to: temporary.url)
        try other.lock()
        let answered = OSAllocatedUnfairLock(initialState: 0)
        let waiting = ["A", "B", "C"].map { [tools] name in
            Task.detached {
                defer { answered.withLock { $0 += 1 } }
                return try await tools.run("create_topic", arguments: Data(#"{"name":"\#(name)"}"#.utf8))
            }
        }
        let start = ContinuousClock.now
        var longest = Duration.zero
        while ContinuousClock.now - start < .seconds(2.5) {
            let tick = ContinuousClock.now
            _ = try store.timerTick(now: .now)
            longest = max(longest, ContinuousClock.now - tick)
            try await Task.sleep(for: .milliseconds(20))
        }
        // One try of a tool, a quarter of a second, with room for a slow machine.
        #expect(longest < .milliseconds(600))
        #expect(answered.withLock { $0 } == 0)
        try other.unlock()
        for tool in waiting { _ = try await tool.value }
        #expect(Set(try store.topics().map(\.name)) == ["A", "B", "C"])
    }
}
