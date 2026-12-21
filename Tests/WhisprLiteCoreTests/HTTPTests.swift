import Foundation
import Testing
import os
@testable import WhisprLiteCore

private final class Responses: @unchecked Sendable {
    let lock = NSLock()
    var values: [String: (Int, Data)] = [:]
    private var requests: [String: [Data]] = [:]
    func set(_ url: URL, status: Int = 200, body: Data) { lock.lock(); values[url.absoluteString] = (status, body); lock.unlock() }
    func get(_ url: URL) -> (Int, Data)? { lock.lock(); defer { lock.unlock() }; return values[url.absoluteString] }
    func record(_ request: URLRequest) {
        guard let url = request.url else { return }
        var body = request.httpBody ?? Data()
        // URLSession presents POST bodies as streams to a custom URLProtocol.
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while body.count < 64 * 1024 {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        guard !body.isEmpty else { return }
        lock.lock(); requests[url.absoluteString, default: []].append(body); lock.unlock()
    }
    func bodies(_ url: URL) -> [Data] { lock.lock(); defer { lock.unlock() }; return requests[url.absoluteString] ?? [] }
}
private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    static let responses = Responses()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.responses.record(request)
        guard let url = request.url, let (status, body) = Self.responses.get(url),
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": String(body.count)]) else {
            client?.urlProtocol(self, didFailWithError: AppError.inference); return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
@Suite struct HTTPTests {
    @Test func releaseWarmupRequiresPreparedPrefixAndDiscardsItsEightTokenReply() async throws {
        let (endpoint, http) = try fixture()
        let cleanup = HTTPCleanup(.init(endpoint: endpoint, prompt: "Synthetic prompt"), http: http)
        let chat = endpoint.url.appendingPathComponent("v1/chat/completions")
        try await cleanup.warmForRelease()
        #expect(FixtureProtocol.responses.bodies(chat).isEmpty)
        try stub(endpoint, "apply-template", json: ["prompt": "Synthetic template"])
        try stub(endpoint, "tokenize", json: ["tokens": [1, 2, 3]])
        try stub(endpoint, "completion", json: ["tokens_predicted": 1, "truncated": false])
        try stub(endpoint, "v1/chat/completions", json: chatReply("Discard this reply", finish: "length"))
        try await cleanup.preparePrefix()
        try await cleanup.warmForRelease()
        let request = try #require(FixtureProtocol.responses.bodies(chat).last)
        let body = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
        #expect(body["max_tokens"] as? Int == 8)
        #expect(body["temperature"] as? Int == 0 && body["stream"] as? Bool == false)
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages[1]["content"] == "<transcript>\nAlpha\n</transcript>\n\nOutput only the cleaned transcript.")
        try stub(endpoint, "v1/chat/completions", json: chatReply("Actual result."))
        #expect(try await cleanup.clean("actual words") == "Actual result.")
        #expect(FixtureProtocol.responses.bodies(endpoint.url.appendingPathComponent("tokenize")).count == 2)
    }
    @Test func optionalMetricsContainOnlyCountsAndNeverAffectCleanup() async throws {
        let (endpoint, http) = try fixture()
        let observed = OSAllocatedUnfairLock(initialState: [CleanupResponseMetrics]())
        let cleanup = HTTPCleanup(.init(endpoint: endpoint, prompt: "Synthetic prompt"), http: http)
            .observingMetrics { metrics in observed.withLock { $0.append(metrics) } }
        try stub(endpoint, "apply-template", json: ["prompt": "Synthetic template"])
        try stub(endpoint, "tokenize", json: ["tokens": [1, 2, 3]])
        var reply = chatReply("Private synthetic result.")
        reply["usage"] = ["prompt_tokens": 100, "completion_tokens": 4,
                          "prompt_tokens_details": ["cached_tokens": 90]]
        reply["timings"] = ["prompt_n": 10, "predicted_n": 4, "draft_n": 6, "draft_n_accepted": 3,
                            "prompt_ms": 5.5, "predicted_ms": 20.0]
        try stub(endpoint, "v1/chat/completions", json: reply)
        #expect(try await cleanup.clean("synthetic words") == "Private synthetic result.")
        let metrics = try #require(observed.withLock { $0.first })
        #expect(metrics.usage?.prompt_tokens == 100 && metrics.usage?.prompt_tokens_details?.cached_tokens == 90)
        #expect(metrics.timings?.draft_n_accepted == 3 && metrics.timings?.prompt_ms == 5.5)
        #expect(!String(describing: metrics).contains("Private"))
        // A user's own server can omit these fields or give a different metrics shape.
        try stub(endpoint, "v1/chat/completions", json: chatReply("Still works."))
        #expect(try await cleanup.clean("synthetic words") == "Still works.")
        reply["usage"] = "unsupported metadata"
        try stub(endpoint, "v1/chat/completions", json: reply)
        #expect(try await cleanup.clean("synthetic words") == "Private synthetic result.")
        #expect(observed.withLock { $0.count } == 2)
    }
    @Test func optionalRawModeSurvivesStartupOutageAndReconnectsThroughHTTP() async throws {
        let (endpoint, http) = try fixture()
        try stub(endpoint, "health", status: 503, json: [:])
        let cleanup = HTTPCleanup(.init(endpoint: endpoint, prompt: "Synthetic prompt"), http: http)
        await #expect(throws: AppError.notReady) { try await cleanup.checkReadiness() }
        var pipeline = BatchPipeline(backend: FakeASRBackend(), cleanup: cleanup)
        pipeline.cleanupPolicy = .whenAvailable
        #expect(try await pipeline.finish("raw words").cleanup == .unavailable)
        try stub(endpoint, "health", json: [:])
        try stub(endpoint, "v1/models", json: ["data": [["id": CleanupConfiguration.defaultModel]]])
        try stub(endpoint, "apply-template", json: ["prompt": "Synthetic template"])
        try stub(endpoint, "tokenize", json: ["tokens": [1, 2, 3]])
        try stub(endpoint, "v1/chat/completions", json: chatReply("Raw words."))
        try await cleanup.checkReadiness()
        #expect(try await pipeline.finish("raw words") == .init(raw: "raw words", cleaned: "Raw words."))
    }
    func fixture() throws -> (LocalEndpoint, LocalHTTP) {
        let endpoint = try LocalEndpoint("http://127.0.0.1:11435/\(UUID().uuidString)")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        return (endpoint, LocalHTTP(session: URLSession(configuration: configuration)))
    }
    func stub(_ endpoint: LocalEndpoint, _ path: String, status: Int = 200,
              json: [String: Any]) throws {
        let body = try JSONSerialization.data(withJSONObject: json)
        FixtureProtocol.responses.set(endpoint.url.appendingPathComponent(path), status: status, body: body)
    }
    func chatReply(_ content: String, finish: String = "stop") -> [String: Any] {
        ["choices": [["message": ["content": content], "finish_reason": finish]]]
    }
    @Test func realHTTPAdaptersProcessFixtureResponsesAndRejectTruncatedCleanup() async throws {
        let (endpoint, http) = try fixture()
        try stub(endpoint, "health", json: [:])
        try stub(endpoint, "v1/audio/transcriptions", json: ["text": "hello"])
        try stub(endpoint, "v1/chat/completions", json: chatReply("Hello."))
        try stub(endpoint, "apply-template", json: ["prompt": "Synthetic template"])
        try stub(endpoint, "tokenize", json: ["tokens": [1, 2, 3]])
        let backend = HTTPASRBackend(endpoint: endpoint, http: http)
        try await backend.prepare()
        let cleanup = HTTPCleanup(.init(endpoint: endpoint, prompt: "Synthetic prompt"), http: http)
        #expect(try await BatchPipeline(backend: backend, cleanup: cleanup).run(PCM16k([0.1])) == "Hello.")
        try stub(endpoint, "v1/chat/completions", json: chatReply("truncated", finish: "length"))
        await #expect(throws: CleanupFailure.length) { try await cleanup.clean("hello") }
        try stub(endpoint, "v1/chat/completions", json: chatReply(String(repeating: "Why is ", count: 20), finish: "length"))
        await #expect(throws: CleanupFailure.repetition) { try await cleanup.clean("why is") }
        try stub(endpoint, "v1/chat/completions", json: chatReply("Hello.", finish: "abort"))
        await #expect(throws: CleanupFailure.unfinished) { try await cleanup.clean("hello") }
        try stub(endpoint, "v1/chat/completions", json: ["choices": "synthetic"])
        await #expect(throws: CleanupFailure.invalidResponse) { try await cleanup.clean("hello") }
    }
    @Test func importedFramingAndExactContextBudgetArePreserved() async throws {
        let (endpoint, http) = try fixture()
        let cleanup = HTTPCleanup(.init(endpoint: endpoint, prompt: "Synthetic prompt", dictionary: "Whispr Lite, Parakeet",
            dictionaryPrefix: "\n\nSynthetic dictionary: "), http: http)
        let body = try #require(JSONSerialization.jsonObject(with: cleanup.request("hello", maxTokens: 512).httpBody!) as? [String: Any])
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages[0]["content"] == "Synthetic prompt\n\nSynthetic dictionary: Whispr Lite, Parakeet")
        #expect(messages[1]["content"] == "<transcript>\nhello\n</transcript>\n\nOutput only the cleaned transcript.")
        try stub(endpoint, "apply-template", json: ["prompt": "Synthetic template"])
        try stub(endpoint, "tokenize", json: ["tokens": Array(repeating: 1, count: 3969)])
        await #expect(throws: AppError.contextLimit) { try await cleanup.clean("hello") }
        // A short transcript needs only its proportional output room beside a large prompt.
        try stub(endpoint, "tokenize", json: ["tokens": Array(repeating: 1, count: 3585)])
        let chat = endpoint.url.appendingPathComponent("v1/chat/completions")
        try stub(endpoint, "v1/chat/completions", json: chatReply("Hello."))
        #expect(try await cleanup.clean("hello") == "Hello.")
        let last = try #require(FixtureProtocol.responses.bodies(chat).last)
        let sent = try #require(JSONSerialization.jsonObject(with: last) as? [String: Any])
        #expect(sent["max_tokens"] as? Int == 128)
    }
    @Test func preparedFramingSkipsPerDictationTokenizerRoundTrips() async throws {
        let (endpoint, http) = try fixture()
        let cleanup = HTTPCleanup(.init(endpoint: endpoint, prompt: "Synthetic prompt"), http: http)
        let tokenizer = endpoint.url.appendingPathComponent("tokenize")
        try stub(endpoint, "apply-template", json: ["prompt": "Synthetic template"])
        try stub(endpoint, "tokenize", json: ["tokens": [2, 3, 4]])
        try stub(endpoint, "completion", json: ["tokens_predicted": 1, "truncated": false])
        try stub(endpoint, "v1/chat/completions", json: chatReply("Hello."))
        try await cleanup.preparePrefix()
        #expect(FixtureProtocol.responses.bodies(tokenizer).count == 2)
        #expect(try await cleanup.clean("hello") == "Hello.")
        #expect(FixtureProtocol.responses.bodies(tokenizer).count == 2)
        // A transcript too long for the byte bound falls back to the exact check.
        #expect(try await cleanup.clean(String(repeating: "x", count: 4000)) == "Hello.")
        #expect(FixtureProtocol.responses.bodies(tokenizer).count == 3)
    }
    @Test func muesliFormatSendsItsTrainedPromptAndReadsNativeCompletion() async throws {
        let (endpoint, http) = try fixture()
        var configuration = CleanupConfiguration(endpoint: endpoint, prompt: "Synthetic prompt",
                                                 dictionary: "whisper light > Whispr Lite")
        configuration.format = .muesli
        let cleanup = HTTPCleanup(configuration, http: http)
        let body = try #require(JSONSerialization.jsonObject(with: cleanup.request("hello", maxTokens: 64).httpBody!) as? [String: Any])
        let prompt = try #require(body["prompt"] as? String)
        #expect(prompt == "<|im_start|>user\n" + HTTPCleanup.muesliInstructions
            + "\n\nhello<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n")
        #expect(HTTPCleanup.muesliInstructions.hasPrefix("Clean up speech-to-text transcription.")
            && HTTPCleanup.muesliInstructions.hasSuffix("Preserve the speaker's original phrasing."))
        #expect(!prompt.contains("Synthetic prompt") && !prompt.contains("Whispr Lite") && !prompt.contains("<transcript>"))
        #expect(body["stop"] as? [String] == ["<|im_end|>"] && body["top_k"] as? Int == 1
            && body["n_predict"] as? Int == 64 && body["repeat_penalty"] as? Int == 1)
        try stub(endpoint, "tokenize", json: ["tokens": [1, 2, 3]])
        try stub(endpoint, "completion", json: ["content": "\n\nOpen whisper light.", "stop_type": "eos"])
        #expect(try await cleanup.clean("open whisper light") == "Open Whispr Lite.")
        try stub(endpoint, "completion", json: ["content": "An answer", "stop_type": "limit"])
        await #expect(throws: CleanupFailure.length) { try await cleanup.clean("hello") }
        try stub(endpoint, "completion", json: ["content": String(repeating: "Where is\n", count: 14) + "Wh", "stop_type": "limit"])
        await #expect(throws: CleanupFailure.repetition) { try await cleanup.clean("Where is") }
        // A loop only counts at the limit: a finished reply that repeats is still text.
        try stub(endpoint, "completion", json: ["content": "Ha ha ha.", "stop_type": "eos"])
        #expect(try await cleanup.clean("ha ha ha") == "Ha ha ha.")
        try stub(endpoint, "completion", json: ["content": "Hello.", "stop_type": "none"])
        await #expect(throws: CleanupFailure.unfinished) { try await cleanup.clean("hello") }
        try stub(endpoint, "completion", json: ["choices": "synthetic"])
        await #expect(throws: CleanupFailure.invalidResponse) { try await cleanup.clean("hello") }
    }
    @Test func repetitionLoopNeedsRepeatsCoveringMostOfTheReply() {
        // A small cleanup model's measured reply to "Where is", cut at the token limit mid-word.
        #expect(HTTPCleanup.isRepetitionLoop(String(repeating: "Where is\n", count: 42) + "Wher"))
        #expect(HTTPCleanup.isRepetitionLoop(String(repeating: "How is ", count: 30)))
        #expect(HTTPCleanup.isRepetitionLoop("Where is? " + String(repeating: "Where is\n", count: 10)))
        #expect(HTTPCleanup.isRepetitionLoop(String(repeating: "!", count: 40)))
        // Ordinary cleanups cut off by the limit, including ones with a short repeated tail.
        #expect(!HTTPCleanup.isRepetitionLoop("An answer"))
        #expect(!HTTPCleanup.isRepetitionLoop("Synthetic text about a review that runs on and gets cut off at the lim"))
        #expect(!HTTPCleanup.isRepetitionLoop("Good morning everyone, I wanted to say thanks thanks thanks"))
        #expect(!HTTPCleanup.isRepetitionLoop("A long synthetic paragraph. A long synthetic paragraph. Then something new"))
        #expect(!HTTPCleanup.isRepetitionLoop(""))
    }
    @Test func stream1MiniFormatFollowsItsTemplateAndVocabularyContract() async throws {
        let (endpoint, http) = try fixture()
        // The prompt digest the release records in its release.json.
        #expect(CleanupFiles.digest(Data(HTTPCleanup.stream1MiniInstructions.utf8))
            == "3555c01ea0594a448603b61d6b08c5bb425e99fb0b5ac43f2a13a2c08bdd1f90")
        var configuration = CleanupConfiguration(endpoint: endpoint, prompt: "Synthetic prompt",
                                                 dictionary: "whisper light > Whispr Lite\nParakeet\nR&D")
        configuration.format = .stream1Mini
        let cleanup = HTTPCleanup(configuration, http: http)
        let body = try #require(JSONSerialization.jsonObject(with: cleanup.request("hello", maxTokens: 64).httpBody!) as? [String: Any])
        let prompt = try #require(body["prompt"] as? String)
        #expect(prompt.hasPrefix("<|im_start|>system\n" + HTTPCleanup.stream1MiniInstructions + "\n\nVocabulary spelling exception:"))
        #expect(prompt.hasSuffix("<|im_end|>\n<|im_start|>user\n<TRANSCRIPT>hello</TRANSCRIPT>\n<VOCABULARY>"
            + #"["Whispr Lite","Parakeet","R\u0026D","whisper light"]"# + "</VOCABULARY><|im_end|>\n<|im_start|>assistant\n"))
        #expect(!prompt.contains("Synthetic prompt") && !prompt.contains("<think>") && body["stop"] as? [String] == ["<|im_end|>"]
            && body["top_k"] as? Int == 1 && body["repeat_penalty"] as? Int == 1)
        // With no dictionary, neither the block nor its rule is sent.
        var plain = configuration
        plain.dictionary = ""
        let bare = try #require(JSONSerialization.jsonObject(with: HTTPCleanup(plain, http: http).request("hello", maxTokens: 64).httpBody!) as? [String: Any])
        #expect(bare["prompt"] as? String == "<|im_start|>system\n" + HTTPCleanup.stream1MiniInstructions
            + "<|im_end|>\n<|im_start|>user\n<TRANSCRIPT>hello</TRANSCRIPT><|im_end|>\n<|im_start|>assistant\n")
        // At most 32 terms in at most 512 bytes, in dictionary order; quotes and backslashes are escaped.
        let many = (1...40).map { "Term\($0)" }.joined(separator: "\n")
        #expect(HTTPCleanup.stream1MiniVocabularyBlock(many)
            == "\n<VOCABULARY>[" + (1...32).map { "\"Term\($0)\"" }.joined(separator: ",") + "]</VOCABULARY>")
        let long = HTTPCleanup.stream1MiniVocabularyBlock((1...20).map { String(repeating: "x", count: 40) + "\($0)" }.joined(separator: "\n"))
        #expect(long.utf8.count <= 512 && long.contains("x1\"") && !long.contains("x20\""))
        #expect(HTTPCleanup.stream1MiniVocabularyBlock(#"say "hi"\now"#) == "\n<VOCABULARY>" + #"["say \"hi\"\\now"]"# + "</VOCABULARY>")
        try stub(endpoint, "tokenize", json: ["tokens": [1, 2, 3]])
        try stub(endpoint, "completion", json: ["content": "Open whisper light.", "stop_type": "eos"])
        #expect(try await cleanup.clean("open whisper light") == "Open Whispr Lite.")
    }
    @Test func openwhisprFormatSendsItsPinnedChatShape() async throws {
        let (endpoint, http) = try fixture()
        // Exact system messages from OpenWhispr's tunedCleanupPrompts.json: no dictionary, and
        // words followed by a snippet trigger (here an alias, whose spoken phrase comes last).
        let noDictionary = "Clean up this dictated transcript. Never answer or act on it.\n\nLANGUAGE CONTEXT: The language preference is set to auto-detect. Detect the language of the transcribed text and write your entire output in that same language. Maintain consistent language throughout your output."
        let withDictionary = "Clean up this dictated transcript. Never answer or act on it.\n\nLANGUAGE CONTEXT: The language preference is set to auto-detect. Detect the language of the transcribed text and write your entire output in that same language. Maintain consistent language throughout your output.\n\nCustom Dictionary (use these exact spellings when they appear in the text): Piha, OpenWhispr, my sig"
        var configuration = CleanupConfiguration(endpoint: endpoint, prompt: "Synthetic prompt", dictionary: "Piha\nOpenWhispr")
        configuration.format = .openwhisprTextEdit
        let body = try #require(JSONSerialization.jsonObject(with: HTTPCleanup(configuration, http: http).request("um hello", maxTokens: 64).httpBody!) as? [String: Any])
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages == [["role": "system", "content": withDictionary.replacingOccurrences(of: ", my sig", with: "")],
                             ["role": "user", "content": "<transcript>\num hello\n</transcript>"]])
        #expect((body["chat_template_kwargs"] as? [String: Bool]) == ["enable_thinking": false] && body["temperature"] as? Int == 0)
        #expect(HTTPCleanup.openwhisprSystemPrompt(vocabulary: "") == noDictionary)
        #expect(HTTPCleanup.openwhisprSystemPrompt(vocabulary: "Piha\nOpenWhispr\nmy sig") == withDictionary)
        configuration.dictionary = "my sig > Josh"
        let cleanup = HTTPCleanup(configuration, http: http)
        #expect(configuration.effectivePrompt == HTTPCleanup.openwhisprInstructions)
        try stub(endpoint, "v1/chat/completions", json: ["choices": [["message": ["content": "Thanks, my sig."], "finish_reason": "stop"]]])
        try stub(endpoint, "apply-template", json: ["prompt": "synthetic"])
        try stub(endpoint, "tokenize", json: ["tokens": [1, 2, 3]])
        #expect(try await cleanup.clean("thanks my sig") == "Thanks, Josh.")
    }
    @Test func installedModelSetsNameAndFramingOnlyAtTheDefaultAddress() throws {
        let installed = CleanupModelOption(id: "small", name: "Synthetic", alias: "synthetic-small", format: .openwhisprTextEdit,
                                           modelBytes: 1, downloadBytes: 2)
        var preferences = Preferences()
        let own = try CleanupConfiguration(preferences: preferences, prompt: "Synthetic prompt", dictionary: "", installed: installed)
        #expect(own.model == "synthetic-small" && own.format == .openwhisprTextEdit && own.effectivePrompt == HTTPCleanup.openwhisprInstructions)
        let none = try CleanupConfiguration(preferences: preferences, prompt: "Synthetic prompt", dictionary: "")
        #expect(none.model == CleanupConfiguration.defaultModel && none.format == .chat && none.effectivePrompt == "Synthetic prompt")
        preferences.cleanupEndpoint = "http://127.0.0.1:11500"
        let other = try CleanupConfiguration(preferences: preferences, prompt: "Synthetic prompt", dictionary: "", installed: installed)
        #expect(other.model == CleanupConfiguration.defaultModel && other.format == .chat)
    }
    @Test func readinessRejectsHealthyServiceWithWrongModel() async throws {
        let (endpoint, http) = try fixture()
        try stub(endpoint, "health", json: [:])
        try stub(endpoint, "v1/models", json: ["data": [["id": "different-model"]]])
        var configuration = CleanupConfiguration(endpoint: endpoint, prompt: "Synthetic prompt")
        configuration.model = "expected-model"
        let cleanup = HTTPCleanup(configuration, http: http)
        await #expect(throws: AppError.notReady) { try await cleanup.checkReadiness() }
        configuration.model = "different-model"
        try await HTTPCleanup(configuration, http: http).checkReadiness()
    }
    @Test func prefixPreparationIncludesBOSAndDiscardsSpeculativeOutput() async throws {
        let (endpoint, http) = try fixture()
        let cleanup = HTTPCleanup(.init(endpoint: endpoint, prompt: "Synthetic prompt"), http: http)
        let tokenizer = endpoint.url.appendingPathComponent("tokenize")
        let prefill = endpoint.url.appendingPathComponent("completion")
        try stub(endpoint, "apply-template", json: ["prompt": "Synthetic template"])
        try stub(endpoint, "tokenize", json: ["tokens": [2, 3, 4]])
        try stub(endpoint, "completion", json: ["tokens_predicted": 1, "truncated": false, "content": "Discard this"])
        try await cleanup.preparePrefix()
        let tokenBodies = FixtureProtocol.responses.bodies(tokenizer)
        #expect(tokenBodies.count == 2)
        for data in tokenBodies {
            let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(body["add_special"] as? Bool == true)
        }
        let data = try #require(FixtureProtocol.responses.bodies(prefill).last)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["prompt"] as? [Int] == [2, 3, 4])
        #expect(body["n_predict"] as? Int == 0)
        #expect(body["cache_prompt"] as? Bool == true)
        #expect(FixtureProtocol.responses.bodies(endpoint.url.appendingPathComponent("v1/chat/completions")).isEmpty)
        try stub(endpoint, "completion", json: ["tokens_predicted": 2, "truncated": false])
        await #expect(throws: AppError.cleanup) { try await cleanup.preparePrefix() }
    }
    @Test func explicitDictionaryAliasesApplyToCompletedCleanup() async throws {
        let (endpoint, http) = try fixture()
        let cleanup = HTTPCleanup(.init(endpoint: endpoint, prompt: "Synthetic prompt",
            dictionary: "fabricam => Fabrikam"), http: http)
        let body = try #require(JSONSerialization.jsonObject(with: cleanup.request("fabricam", maxTokens: 128).httpBody!) as? [String: Any])
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages[0]["content"] == "Synthetic prompt\nCustom dictionary:\nFabrikam\nfabricam")
        try stub(endpoint, "apply-template", json: ["prompt": "Synthetic template"])
        try stub(endpoint, "tokenize", json: ["tokens": [1, 2, 3]])
        try stub(endpoint, "v1/chat/completions", json: chatReply(" Fabricam sent the fabric samples. "))
        #expect(try await cleanup.clean("fabricam sent the fabric samples") == "Fabrikam sent the fabric samples.")
    }
    @Test func unhealthyStatusAndOversizedBodiesFailBeforeDecode() async throws {
        let (endpoint, http) = try fixture()
        try stub(endpoint, "health", status: 503, json: [:])
        await #expect(throws: AppError.notReady) { try await http.health(endpoint) }
        let url = endpoint.url.appendingPathComponent("oversized")
        FixtureProtocol.responses.set(url, body: Data(repeating: 65, count: 100))
        await #expect(throws: HTTPFailure.tooLarge) { try await http.send(URLRequest(url: url), limit: 10) }
    }
    @Test func cleanupStatusFailureKeepsItsOwnDiagnosis() async throws {
        let (endpoint, http) = try fixture()
        let cleanup = HTTPCleanup(.init(endpoint: endpoint, prompt: "Synthetic prompt"), http: http)
        try stub(endpoint, "apply-template", json: ["prompt": "Synthetic template"])
        try stub(endpoint, "tokenize", json: ["tokens": [1, 2, 3]])
        try stub(endpoint, "v1/chat/completions", status: 500, json: [:])
        await #expect(throws: CleanupFailure.status) { try await cleanup.clean("synthetic words") }
        let backend = HTTPASRBackend(endpoint: endpoint, http: http)
        try stub(endpoint, "health", json: [:])
        try await backend.prepare()
        try stub(endpoint, "v1/audio/transcriptions", status: 500, json: [:])
        await #expect(throws: AppError.inference) { try await backend.transcribe(PCM16k([0.1])) }
    }
}
