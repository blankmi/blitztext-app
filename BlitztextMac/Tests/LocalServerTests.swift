import XCTest

/// Requests the local server path would send, answered from fixtures. Counts chat requests,
/// the ones that carry text.
private final class FakeServer: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: (Int, String)]
    private var shows: [String: (Int, String)]
    private(set) var requests: [URLRequest] = []

    /// - Parameters:
    ///   - answers: Path → (status, body). A missing path behaves like a timeout.
    ///   - shows: Model → answer of `/api/show`, ahead of `answers`.
    init(_ answers: [String: (Int, String)], shows: [String: (Int, String)] = [:]) {
        self.answers = answers
        self.shows = shows
    }

    var chatRequests: [URLRequest] {
        lock.withLock { requests.filter { $0.url?.path.hasSuffix("/chat/completions") == true } }
    }

    var transport: AIClient.Transport {
        { [self] request in
            let answer: (Int, String)? = lock.withLock {
                requests.append(request)
                let path = request.url?.path ?? ""
                if path == "/api/show",
                   let body = request.httpBody.flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
                   let model = body["model"] as? String, let show = shows[model] {
                    return show
                }
                return answers[path]
            }
            guard let answer else { throw URLError(.timedOut) }
            return (Data(answer.1.utf8), answer.0)
        }
    }
}

final class LocalServerTests: XCTestCase {
    // Real answers of LM Studio 0.4.31 and Ollama.
    private let lmStudioTags = (200, #"{"error":"Unexpected endpoint or method. (GET /api/tags)"}"#)
    private let lmStudioShow = (200, #"{"error":"Unexpected endpoint or method. (POST /api/show)"}"#)
    private let lmStudioNative = (200, #"{"models":[{"type":"llm","key":"google/gemma-3-270m","display_name":"Gemma 3 270m"},{"type":"embedding","key":"text-embedding-nomic-embed-text-v1.5"}]}"#)
    private let openAIModels = (200, #"{"data":[{"id":"google/gemma-3-270m"},{"id":"text-embedding-nomic-embed-text-v1.5"}],"object":"list"}"#)
    private let chatOK = (200, #"{"choices":[{"message":{"role":"assistant","content":"OK"},"finish_reason":"stop"}]}"#)
    private let ollamaTags = (200, #"{"models":[{"name":"gpt-oss:120b-cloud"},{"name":"gemma4:e4b-mlx"}]}"#)
    private let ollamaRemoteShow = (200, #"{"capabilities":["completion"],"remote_host":"https://ollama.com:443","remote_model":"gpt-oss:120b"}"#)
    private let ollamaLocalShow = (200, #"{"capabilities":["completion"],"details":{"family":"gemma"}}"#)

    private func complete(_ config: LocalServerConfig, _ server: FakeServer) async throws -> String {
        try await LocalServerClient.complete(instruction: "i", text: "privat", config: config, transport: server.transport)
    }

    // MARK: - Routing

    func testAStoppedServerNeverHandsTextToTheGateway() async {
        let server = LocalServerConfig(kind: .lmStudio, model: "google/gemma-3-270m", runsAIModes: true)
        let gateway = AIProviderConfig(provider: .custom, model: "gpt", baseURL: "http://gateway.firma.local/v1")
        // Decided from the settings: server chosen, Apple missing, gateway ready.
        XCTAssertEqual(TextRewriter.route(engine: .automatic, localServer: server, appleAvailable: false, provider: gateway), .localServer(server))
        // And the server path fails without sending anything when nothing answers.
        let offline = FakeServer([:])
        do {
            _ = try await complete(server, offline)
            XCTFail("An offline server must fail")
        } catch {
            XCTAssertEqual(error as? LocalServerClient.Failure, .unreachable(.lmStudio, 1234))
        }
        XCTAssertTrue(offline.chatRequests.isEmpty)
    }

    func testRoutesKeepAppleAsDefaultAndTheProviderExplicit() {
        let server = LocalServerConfig(kind: .ollama, model: "gemma4:e4b-mlx", runsAIModes: true)
        let provider = AIProviderConfig(provider: .anthropic)
        XCTAssertEqual(TextRewriter.route(engine: .automatic, localServer: nil, appleAvailable: true, provider: provider), .onDevice)
        XCTAssertEqual(TextRewriter.route(engine: .automatic, localServer: nil, appleAvailable: false, provider: provider), .provider(provider))
        XCTAssertEqual(TextRewriter.route(engine: .automatic, localServer: nil, appleAvailable: false, provider: nil), TextRewriter.Route.none)
        XCTAssertEqual(TextRewriter.route(engine: .provider, localServer: server, appleAvailable: true, provider: provider), .provider(provider))
        XCTAssertEqual(TextRewriter.route(engine: .provider, localServer: server, appleAvailable: true, provider: nil), TextRewriter.Route.none)
    }

    // MARK: - No text to an unclear or cloud server

    func testLMStudioAnswersWithoutAKey() async throws {
        let server = FakeServer(["/api/tags": lmStudioTags, "/v1/chat/completions": chatOK])
        let answer = try await complete(LocalServerConfig(kind: .lmStudio, model: "google/gemma-3-270m"), server)
        XCTAssertEqual(answer, "OK")
        XCTAssertEqual(server.chatRequests.count, 1)
        XCTAssertNil(server.chatRequests.first?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(server.chatRequests.first?.url?.host, "127.0.0.1")
    }

    func testATimeoutOnTheOllamaQuestionSendsNothing() async {
        let server = FakeServer(["/v1/models": openAIModels, "/v1/chat/completions": chatOK])
        await XCTAssertThrowsAsync(try await complete(LocalServerConfig(kind: .lmStudio, model: "m"), server))
        XCTAssertTrue(server.chatRequests.isEmpty)
    }

    func testAGenericErrorIsNoProofOfLMStudio() async {
        for status in [200, 404, 500] {
            let server = FakeServer(["/api/tags": (status, #"{"error":"something went wrong"}"#), "/v1/models": openAIModels, "/v1/chat/completions": chatOK])
            await XCTAssertThrowsAsync(try await complete(LocalServerConfig(kind: .lmStudio, model: "m"), server))
            XCTAssertTrue(server.chatRequests.isEmpty, "status \(status)")
        }
    }

    func testOllamaLabelledLMStudioOnAnotherPortStillGetsTheCloudCheck() async {
        let server = FakeServer(["/api/tags": ollamaTags, "/api/show": ollamaRemoteShow, "/v1/chat/completions": chatOK])
        let config = LocalServerConfig(kind: .lmStudio, port: 8080, model: "gpt-oss:120b-cloud")
        do {
            _ = try await complete(config, server)
            XCTFail("A cloud model must not get text")
        } catch {
            XCTAssertEqual(error as? LocalServerClient.Failure, .remote("gpt-oss:120b-cloud"))
        }
        XCTAssertTrue(server.chatRequests.isEmpty)
    }

    func testAnOllamaLabelNeedsAnOllamaAnswer() async {
        // LM Studio behind the Ollama label: its 200 error is no model description.
        let server = FakeServer(["/api/tags": lmStudioTags, "/api/show": lmStudioShow, "/v1/chat/completions": chatOK])
        await XCTAssertThrowsAsync(try await complete(LocalServerConfig(kind: .ollama, model: "m"), server))
        XCTAssertTrue(server.chatRequests.isEmpty)
    }

    func testALocalOllamaModelAnswers() async throws {
        let server = FakeServer(["/api/show": ollamaLocalShow, "/v1/chat/completions": chatOK])
        let answer = try await complete(LocalServerConfig(kind: .ollama, model: "gemma4:e4b-mlx"), server)
        XCTAssertEqual(answer, "OK")
        XCTAssertEqual(server.chatRequests.count, 1)
    }

    // MARK: - Model lists

    func testLMStudioListsOnlyTextModels() async throws {
        let server = FakeServer(["/api/tags": lmStudioTags, "/api/v1/models": lmStudioNative, "/v1/models": openAIModels])
        let models = try await LocalServerClient.models(of: LocalServerConfig(kind: .lmStudio), transport: server.transport)
        XCTAssertEqual(models, ["google/gemma-3-270m"])
    }

    func testAnOlderLMStudioFallsBackToTheCompatibleList() async throws {
        let server = FakeServer(["/api/tags": lmStudioTags, "/api/v1/models": (200, #"{"error":"Unexpected endpoint or method. (GET /api/v1/models)"}"#), "/v1/models": openAIModels])
        let models = try await LocalServerClient.models(of: LocalServerConfig(kind: .lmStudio), transport: server.transport)
        XCTAssertEqual(models, ["google/gemma-3-270m", "text-embedding-nomic-embed-text-v1.5"])
    }

    func testAnEmbeddingOnlyLMStudioOffersNothing() {
        let data = Data(#"{"models":[{"type":"embedding","key":"text-embedding-nomic-embed-text-v1.5"}]}"#.utf8)
        XCTAssertEqual(LocalServerAPI.lmStudioTextModels(from: data), [])
    }

    func testOllamaListLeavesOutCloudModels() async throws {
        // Every model is asked; only the local one comes back. One fixture answers both, so
        // the cloud answer goes to every model here.
        let server = FakeServer(["/api/tags": ollamaTags, "/api/show": ollamaRemoteShow])
        let models = try await LocalServerClient.models(of: LocalServerConfig(kind: .ollama), transport: server.transport)
        XCTAssertEqual(models, [])
    }

    // MARK: - Meetings: each server model checked, the old address included

    func testAnOldAddressCannotSlipPastARejectedModel() async {
        // Ollama on 8080. Local server default A, meeting choice B, old "Eigene Adresse" with B.
        let a = LocalServerConfig(kind: .ollama, port: 8080, model: "a")
        var b = a
        b.model = "b"
        let legacy = AIProviderConfig(provider: .custom, model: "b", baseURL: "http://127.0.0.1:8080/v1")
        let list = MeetingCandidate.list(chosenBuiltIn: nil, chosenServer: b, preferredBuiltIn: nil, server: a, legacy: legacy, legacyHasKey: false)
        XCTAssertEqual(list, [.localServer(b), .localServer(a)])

        // B is a cloud model now, A is gone: nothing gets the transcript.
        let server = FakeServer(["/api/tags": (200, #"{"models":[{"name":"b"}]}"#), "/v1/chat/completions": chatOK],
                                shows: ["b": ollamaRemoteShow, "a": (404, #"{"error":"model 'a' not found"}"#)])
        for candidate in list {
            await XCTAssertThrowsAsync(try await candidate.complete(instruction: "i", text: "privat", transport: server.transport))
        }
        XCTAssertTrue(server.chatRequests.isEmpty)
    }

    func testAnOldAddressWithAnotherModelGetsTheCloudCheckOnAnyPort() async {
        let a = LocalServerConfig(kind: .ollama, port: 8080, model: "a")
        let legacy = AIProviderConfig(provider: .custom, model: "c", baseURL: "http://localhost:8080/v1")
        let list = MeetingCandidate.list(chosenBuiltIn: nil, chosenServer: nil, preferredBuiltIn: nil, server: a, legacy: legacy, legacyHasKey: false)
        XCTAssertEqual(list, [.localServer(a), .legacyServer(legacy, knownOllama: true)])
        let server = FakeServer(["/api/tags": ollamaTags, "/v1/chat/completions": chatOK], shows: ["c": ollamaRemoteShow])
        await XCTAssertThrowsAsync(try await LocalServerClient.completeLegacy(instruction: "i", text: "privat", config: legacy, knownOllama: false, key: nil, transport: server.transport))
        XCTAssertTrue(server.chatRequests.isEmpty)
    }

    func testAnOldAddressWithAKeyKeepsItsKey() {
        let a = LocalServerConfig(kind: .lmStudio, port: 1234, model: "m")
        let legacy = AIProviderConfig(provider: .custom, model: "m", baseURL: "http://127.0.0.1:1234/v1")
        let list = MeetingCandidate.list(chosenBuiltIn: nil, chosenServer: nil, preferredBuiltIn: nil, server: a, legacy: legacy, legacyHasKey: true)
        XCTAssertEqual(list, [.localServer(a), .legacyServer(legacy, knownOllama: false)])
    }

    func testAnOldAddressAtAnotherServerKeepsWorking() async throws {
        // mlx_lm or llama.cpp: no Ollama, as before.
        let legacy = AIProviderConfig(provider: .custom, model: "m", baseURL: "http://[::1]:8080/v1")
        let server = FakeServer(["/api/tags": (404, "Not Found"), "/v1/chat/completions": chatOK])
        let answer = try await LocalServerClient.completeLegacy(instruction: "i", text: "t", config: legacy, knownOllama: false, key: nil, transport: server.transport)
        XCTAssertEqual(answer, "OK")
        // Checked where the text goes, not at 127.0.0.1.
        XCTAssertTrue(server.requests.allSatisfy { $0.url?.host == "::1" && $0.url?.port == 8080 })
    }

    func testAnOldAddressThatDoesNotAnswerGetsNothing() async {
        let legacy = AIProviderConfig(provider: .custom, model: "m", baseURL: "http://localhost:8080/v1")
        for answers in [[:], ["/api/tags": (503, "")]] as [[String: (Int, String)]] {
            var withChat = answers
            withChat["/v1/chat/completions"] = chatOK
            let server = FakeServer(withChat)
            await XCTAssertThrowsAsync(try await LocalServerClient.completeLegacy(instruction: "i", text: "t", config: legacy, knownOllama: false, key: nil, transport: server.transport))
            XCTAssertTrue(server.chatRequests.isEmpty)
        }
    }

    func testAKeyedOldOllamaAddressNeedsTheCloudCheckWhateverTagsSays() async {
        // Ollama on 8080 behind an auth proxy. Local B failed its cloud check; the keyed old
        // address with B stays in the list and must fail the same way.
        let b = LocalServerConfig(kind: .ollama, port: 8080, model: "b")
        let legacy = AIProviderConfig(provider: .custom, model: "b", baseURL: "http://127.0.0.1:8080/v1")
        let list = MeetingCandidate.list(chosenBuiltIn: nil, chosenServer: b, preferredBuiltIn: nil, server: b, legacy: legacy, legacyHasKey: true)
        XCTAssertEqual(list, [.localServer(b), .legacyServer(legacy, knownOllama: true)])
        let server = FakeServer(["/api/tags": (200, #"{"ok":true}"#), "/v1/chat/completions": chatOK], shows: ["b": ollamaRemoteShow])
        await XCTAssertThrowsAsync(try await LocalServerClient.completeLegacy(instruction: "i", text: "privat", config: legacy, knownOllama: true, key: "k", transport: server.transport))
        XCTAssertTrue(server.chatRequests.isEmpty)
        // The checks carry the key, so an auth proxy lets them through.
        XCTAssertTrue(server.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer k" })
    }

    func testAnUnknownOldAddressNeedsAClearAnswer() async {
        let legacy = AIProviderConfig(provider: .custom, model: "m", baseURL: "http://localhost:8080/v1")
        for tags in [(200, #"{"ok":true}"#), (307, ""), (401, #"{"error":"unauthorized"}"#), (403, "")] {
            let server = FakeServer(["/api/tags": tags, "/v1/chat/completions": chatOK])
            await XCTAssertThrowsAsync(try await LocalServerClient.completeLegacy(instruction: "i", text: "t", config: legacy, knownOllama: false, key: nil, transport: server.transport))
            XCTAssertTrue(server.chatRequests.isEmpty, "status \(tags.0)")
        }
        // LM Studio answers clearly.
        let lmStudio = FakeServer(["/api/tags": lmStudioTags, "/v1/chat/completions": chatOK])
        _ = try? await LocalServerClient.completeLegacy(instruction: "i", text: "t", config: legacy, knownOllama: false, key: nil, transport: lmStudio.transport)
        XCTAssertEqual(lmStudio.chatRequests.count, 1)
    }

    func testTheStandardOllamaAddressIsAKnownOllama() {
        let legacy = AIProviderConfig(provider: .custom, model: "m", baseURL: "http://[::1]:11434/v1")
        let list = MeetingCandidate.list(chosenBuiltIn: nil, chosenServer: nil, preferredBuiltIn: nil, server: nil, legacy: legacy, legacyHasKey: false)
        XCTAssertEqual(list, [.legacyServer(legacy, knownOllama: true)])
    }

    func testOrigins() {
        XCTAssertEqual(LocalServerClient.origin(of: "http://[::1]:8080/v1"), "http://[::1]:8080")
        XCTAssertEqual(LocalServerClient.origin(of: "http://localhost:11434/v1/"), "http://localhost:11434")
        XCTAssertNil(LocalServerClient.origin(of: "nonsense"))
    }

    // MARK: - AI modes without a model, deleted models, server errors

    func testAIModesOnAServerWithoutAModelStayOnTheMac() async {
        let server = LocalServerConfig(kind: .lmStudio, runsAIModes: true)
        let gateway = AIProviderConfig(provider: .custom, model: "gpt", baseURL: "http://gateway.firma.local/v1")
        XCTAssertEqual(TextRewriter.route(engine: .automatic, localServer: server, appleAvailable: false, provider: gateway), .localServer(server))
        let fake = FakeServer(["/api/tags": lmStudioTags, "/v1/chat/completions": chatOK])
        do {
            _ = try await complete(server, fake)
            XCTFail("No model, no text")
        } catch {
            XCTAssertEqual(error as? LocalServerClient.Failure, .noModel)
        }
        XCTAssertTrue(fake.requests.isEmpty)
    }

    func testADeletedLMStudioModelFailsBeforeTheNotesStart() async {
        let server = FakeServer(["/api/tags": lmStudioTags, "/api/v1/models": lmStudioNative])
        let config = LocalServerConfig(kind: .lmStudio, model: "deleted-model")
        do {
            try await MeetingCandidate.localServer(config).verify(transport: server.transport)
            XCTFail("A deleted model must not start the notes")
        } catch {
            XCTAssertEqual(error as? LocalServerClient.Failure, .missing("deleted-model"))
        }
    }

    func testAServerErrorOnTheNativeListOffersNoEmbeddingModels() async {
        for native in [(500, "oops"), (200, "<html>")] {
            let server = FakeServer(["/api/tags": lmStudioTags, "/api/v1/models": native, "/v1/models": openAIModels])
            await XCTAssertThrowsAsync(try await LocalServerClient.models(of: LocalServerConfig(kind: .lmStudio), transport: server.transport))
        }
    }

    // MARK: - Parsing

    func testTellsTheServersApart() {
        func identity(_ answer: (Int, String)) -> LocalServerAPI.Identity {
            LocalServerAPI.identity(tagsStatus: answer.0, data: Data(answer.1.utf8))
        }
        XCTAssertEqual(identity(ollamaTags), .ollama)
        XCTAssertEqual(identity((200, #"{"models":[]}"#)), .ollama)
        XCTAssertEqual(identity(lmStudioTags), .lmStudio)
        XCTAssertEqual(identity((404, lmStudioTags.1)), .lmStudio)
        XCTAssertEqual(identity((500, lmStudioTags.1)), .unclear)
        XCTAssertEqual(identity((200, #"{"error":"model not found"}"#)), .unclear)
        XCTAssertEqual(identity((200, #"{"models":[{"key":"x"}]}"#)), .unclear)
        XCTAssertEqual(identity((200, "<html>")), .unclear)
        XCTAssertEqual(identity((302, "")), .unclear)
    }

    func testReadsOllamaModelNames() {
        let tags = #"{"models":[{"name":"qwen4:35b-a3b-nvfp4"},{"name":"bge-m3:latest"},{"name":"gemma4:e4b-mlx"}]}"#
        XCTAssertEqual(LocalServerAPI.ollamaModelNames(fromTags: Data(tags.utf8)), ["bge-m3:latest", "gemma4:e4b-mlx", "qwen4:35b-a3b-nvfp4"])
        XCTAssertEqual(LocalServerAPI.ollamaModelNames(fromTags: Data(#"{"models":[]}"#.utf8)), [])
        XCTAssertNil(LocalServerAPI.ollamaModelNames(fromTags: Data("nonsense".utf8)))
    }

    func testOffersOnlyLocalTextModels() {
        func check(_ json: String) -> LocalServerAPI.ModelCheck { LocalServerAPI.check(show: Data(json.utf8)) }
        XCTAssertEqual(check(#"{"capabilities":["completion","vision"]}"#), .usable)
        XCTAssertEqual(check(#"{"capabilities":["embedding"]}"#), .cannotWriteText)
        XCTAssertEqual(check(ollamaRemoteShow.1), .remote)
        // Older Ollama without capabilities.
        XCTAssertEqual(check(#"{"details":{"family":"llama"}}"#), .usable)
        XCTAssertEqual(check(lmStudioShow.1), .unreadable)
        XCTAssertEqual(check("{}"), .unreadable)
        XCTAssertEqual(check("<html>"), .unreadable)
    }

    func testRecognizesOllamaHoweverItIsWritten() {
        for address in ["http://localhost:11434/v1", "http://localhost:11434/v1/", "http://127.0.0.1:11434/v1", "http://[::1]:11434/v1"] {
            XCTAssertTrue(LocalServerAPI.isOllamaStandardEndpoint(address), address)
        }
        for address in ["http://localhost:1234/v1", "http://localhost:11434/api", "http://gateway.firma.local:11434/v1", "nonsense"] {
            XCTAssertFalse(LocalServerAPI.isOllamaStandardEndpoint(address), address)
        }
    }

    func testOnlyTakesOverAddressesTheLocalServerCanReach() {
        XCTAssertEqual(LocalServerAPI.transferablePort(fromCustomAddress: "http://localhost:1234/v1"), 1234)
        XCTAssertEqual(LocalServerAPI.transferablePort(fromCustomAddress: "http://127.0.0.1:11434/v1/"), 11434)
        for address in ["http://[::1]:1234/v1", "http://127.0.0.2:1234/v1", "http://localhost/v1", "https://localhost:1234/v1",
                        "http://localhost:1234/api", "http://gateway.firma.local:1234/v1"] {
            XCTAssertNil(LocalServerAPI.transferablePort(fromCustomAddress: address), address)
        }
    }

    func testPorts() {
        XCTAssertFalse(LocalServerConfig.isValidPort(0))
        XCTAssertTrue(LocalServerConfig.isValidPort(1234))
        XCTAssertFalse(LocalServerConfig.isValidPort(65_536))
        XCTAssertEqual(LocalServerConfig(kind: .lmStudio, port: 8080).chatBaseURL, "http://127.0.0.1:8080/v1")
        XCTAssertFalse(LocalServerConfig(kind: .ollama).isUsable)
    }
}

private func XCTAssertThrowsAsync<T>(_ expression: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await expression()
        XCTFail("Expected an error", file: file, line: line)
    } catch {}
}
