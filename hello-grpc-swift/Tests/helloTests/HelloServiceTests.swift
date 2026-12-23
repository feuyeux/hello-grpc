import Foundation
import GRPCCore
import HelloCommon
import Logging
import Testing

@testable import HelloServer
 
@Suite("HelloService Tests")
struct HelloServiceTests {
    @Test("HelloService.talk should forward requests to backend")
    func testTalkMethodTransparency() async throws {
        // Create a mock backend client that will record the request and return a predefined response
        let mockBackend = MockBackendClient()

        // Create the HelloService with our mock backend
        let helloService = HelloService(backendClient: mockBackend)

        // Create test request
        let testRequest = Hello_TalkRequest.with {
            $0.data = "test-input-data"
            $0.meta = "test-input-meta"
        }

        // For testing, let's create a simplified ServerContext
        let serviceDescriptor = GRPCCore.ServiceDescriptor(fullyQualifiedService: "test.Service")
        let descriptor = MethodDescriptor(service: serviceDescriptor, method: "talk")
        let mockContext = GRPCCore.ServerContext(
            descriptor: descriptor,
            remotePeer: "test-peer",
            localPeer: "local-peer",
            cancellation: GRPCCore.ServerContext.RPCCancellationHandle()
        )

        // Call the service method
        let response = try await helloService.talk(
            request: .init(metadata: [:], message: testRequest),
            context: mockContext
        )

        // Verify the request was passed through correctly to the backend
        let requestData = await mockBackend.getLastRequestData()
        let requestMeta = await mockBackend.getLastRequestMeta()
        #expect(requestData == testRequest.data)
        #expect(requestMeta == testRequest.meta)

        // Verify the response from the backend was returned without modification
        let message = try response.message
        #expect(message.status == 200)
        #expect(message.results.count == 1)
        #expect(message.results[0].id == 12345)
        #expect(message.results[0].type == Hello_ResultType.ok)
        #expect(message.results[0].kv["id"] == "test-id")
        #expect(message.results[0].kv["data"] == "test-data")
    }

    @Test("HelloService.talk should reject invalid data in local mode")
    func testTalkRejectsInvalidData() async throws {
        let helloService = HelloService(backendConfig: nil, certBasePath: "")
        let descriptor = MethodDescriptor(
            service: GRPCCore.ServiceDescriptor(fullyQualifiedService: "hello.LandingService"),
            method: "Talk"
        )
        let context = GRPCCore.ServerContext(
            descriptor: descriptor,
            remotePeer: "test-peer",
            localPeer: "local-peer",
            cancellation: GRPCCore.ServerContext.RPCCancellationHandle()
        )

        do {
            _ = try await helloService.talk(
                request: .init(metadata: [:], message: .with { $0.data = "99" }),
                context: context
            )
            Issue.record("Expected INVALID_ARGUMENT")
        } catch let error as RPCError {
            #expect(error.code == .invalidArgument)
        }
    }

    @Test("HelloService.buildResult populates UUID, epoch milliseconds, and greeting")
    func testBuildResultContract() throws {
        let helloService = HelloService(backendConfig: nil, certBasePath: "")
        let result = try helloService.buildResult(rid: "1")

        #expect(result.type == .ok)
        #expect(result.id > 1_700_000_000_000)
        #expect(UUID(uuidString: result.kv["id"] ?? "") != nil)
        #expect(result.kv["idx"] == "1")
        #expect(result.kv["meta"] == "SWIFT")
        #expect(result.kv["data"] == "Bonjour,Merci beaucoup")
    }

    @Test("HelloService.talkOneAnswerMore streams one response per comma-separated item")
    func testTalkOneAnswerMoreLocalStreaming() async throws {
        let helloService = HelloService(backendConfig: nil, certBasePath: "")
        let descriptor = MethodDescriptor(
            service: GRPCCore.ServiceDescriptor(fullyQualifiedService: "hello.LandingService"),
            method: "TalkOneAnswerMore"
        )
        let context = GRPCCore.ServerContext(
            descriptor: descriptor,
            remotePeer: "test-peer",
            localPeer: "local-peer",
            cancellation: GRPCCore.ServerContext.RPCCancellationHandle()
        )

        let streamingResponse = try await helloService.talkOneAnswerMore(
            request: .init(metadata: [:], message: .with {
                $0.data = "0,2,5"
                $0.meta = "SWIFT"
            }),
            context: context
        )

        final class Collector: RPCWriterProtocol, @unchecked Sendable {
            typealias Element = Hello_TalkResponse
            var items: [Hello_TalkResponse] = []
            func write(_ element: Hello_TalkResponse) async throws {
                items.append(element)
            }
            func write(contentsOf elements: some Sequence<Hello_TalkResponse>) async throws {
                items.append(contentsOf: elements)
            }
        }

        let collector = Collector()
        if case .accepted(let contents) = streamingResponse.accepted {
            _ = try await contents.producer(RPCWriter(wrapping: collector))
        } else {
            Issue.record("Expected accepted streaming response")
        }

        #expect(collector.items.count == 3)
        #expect(collector.items[0].results.first?.kv["data"] == "Hello,Thank you very much")
        #expect(collector.items[1].results.first?.kv["data"] == "Hola,Muchas Gracias")
        #expect(collector.items[2].results.first?.kv["data"] == "안녕하세요,대단히 감사합니다")
    }
}

// Mock implementation of the backend client
// Need to use final class for Sendable conformance and mark as @unchecked Sendable
final class MockBackendClient: Hello_LandingService.ClientProtocol {
    // Use actor for thread safety
    private actor Storage {
        var lastRequestData: String?
        var lastRequestMeta: String?

        func setRequest(data: String, meta: String) {
            lastRequestData = data
            lastRequestMeta = meta
        }

        func getRequestData() -> String? {
            lastRequestData
        }

        func getRequestMeta() -> String? {
            lastRequestMeta
        }
    }

    private let storage = Storage()

    func getLastRequestData() async -> String? {
        await storage.getRequestData()
    }

    func getLastRequestMeta() async -> String? {
        await storage.getRequestMeta()
    }

    // Implement the core protocol method that our test will use
    func talk<Result: Sendable>(
        _ message: Hello_TalkRequest,
        metadata _: GRPCCore.Metadata = [:],
        options _: GRPCCore.CallOptions = .defaults,
        onResponse handleResponse: @Sendable @escaping (GRPCCore.ClientResponse<Hello_TalkResponse>) async throws -> Result = { response in
            try response.message as! Result
        }
    ) async throws -> Result {
        // Record the request parameters
        await storage.setRequest(data: message.data, meta: message.meta)

        // Create a mock response
        let mockResponse = Hello_TalkResponse.with {
            $0.status = 200
            $0.results = [
                Hello_TalkResult.with {
                    $0.id = 12345
                    $0.type = .ok
                    $0.kv = ["id": "test-id", "data": "test-data"]
                },
            ]
        }

        // Create a client response from our mock data
        // Using the correct constructor format for GRPCCore.ClientResponse
        let clientResponse = GRPCCore.ClientResponse<Hello_TalkResponse>(
            message: mockResponse,
            metadata: [:]
        )

        // Call the handler with our mock response
        return try await handleResponse(clientResponse)
    }

    // Implement the required protocol method with the low-level signature
    func talk<Result: Sendable>(
        request: GRPCCore.ClientRequest<Hello_TalkRequest>,
        serializer _: some GRPCCore.MessageSerializer<Hello_TalkRequest>,
        deserializer _: some GRPCCore.MessageDeserializer<Hello_TalkResponse>,
        options: GRPCCore.CallOptions,
        onResponse handleResponse: @Sendable @escaping (GRPCCore.ClientResponse<Hello_TalkResponse>) async throws -> Result
    ) async throws -> Result {
        // Simply delegate to our simplified implementation
        try await talk(
            request.message,
            metadata: request.metadata,
            options: options,
            onResponse: handleResponse
        )
    }

    // Simplified stubs for other required protocol methods
    func talkOneAnswerMore<Result: Sendable>(
        request: GRPCCore.ClientRequest<Hello_TalkRequest>,
        serializer: some GRPCCore.MessageSerializer<Hello_TalkRequest>,
        deserializer: some GRPCCore.MessageDeserializer<Hello_TalkResponse>,
        options: GRPCCore.CallOptions,
        onResponse: @Sendable @escaping (GRPCCore.StreamingClientResponse<Hello_TalkResponse>) async throws -> Result
    ) async throws -> Result {
        fatalError("Not implemented for this test")
    }

    // Simplified stubs for the remaining protocol methods
    func talkMoreAnswerOne<Result: Sendable>(
        request: GRPCCore.StreamingClientRequest<Hello_TalkRequest>,
        serializer: some GRPCCore.MessageSerializer<Hello_TalkRequest>,
        deserializer: some GRPCCore.MessageDeserializer<Hello_TalkResponse>,
        options: GRPCCore.CallOptions,
        onResponse: @Sendable @escaping (GRPCCore.ClientResponse<Hello_TalkResponse>) async throws -> Result
    ) async throws -> Result {
        fatalError("Not implemented for this test")
    }

    func talkBidirectional<Result: Sendable>(
        request: GRPCCore.StreamingClientRequest<Hello_TalkRequest>,
        serializer: some GRPCCore.MessageSerializer<Hello_TalkRequest>,
        deserializer: some GRPCCore.MessageDeserializer<Hello_TalkResponse>,
        options: GRPCCore.CallOptions,
        onResponse: @Sendable @escaping (GRPCCore.StreamingClientResponse<Hello_TalkResponse>) async throws -> Result
    ) async throws -> Result {
        fatalError("Not implemented for this test")
    }
    
    // Keep the previous implementation for backward compatibility with other tests
    func talkBidirectional<Result: Sendable>(
        serializer: some GRPCCore.MessageSerializer<Hello_TalkRequest>,
        deserializer: some GRPCCore.MessageDeserializer<Hello_TalkResponse>,
        options: GRPCCore.CallOptions,
        onRequest: @escaping (GRPCCore.RPCWriter<Hello_TalkRequest>) async throws -> Void,
        onResponse: @Sendable @escaping (GRPCCore.StreamingClientResponse<Hello_TalkResponse>) async throws -> Result
    ) async throws -> Result {
        fatalError("Not implemented for this test")
    }
}
