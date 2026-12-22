import AppKit
import Carbon.HIToolbox
import Foundation
import os
import XCTest
@testable import TinySnip

final class TranslationAndResultTests: XCTestCase {
    @MainActor
    func testAITranslationDefaultsOnAndPersistsOff() throws {
        let suite = "TinySnipTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertTrue(settings.aiTranslationEnabled)
        settings.aiTranslationEnabled = false
        XCTAssertFalse(AppSettings(defaults: defaults).aiTranslationEnabled)
    }

    @MainActor
    func testDisabledAILeavesSystemTranslationAvailableAndIgnoresDirectRetry() {
        let settings = AppSettings(defaults: nil)
        settings.aiTranslationEnabled = false
        settings.aiTranslationEndpoint = "http://localhost:1/v1"
        settings.aiTranslationModel = "fixture"
        let model = OCRResultViewModel(settings: settings)
        model.sourceText = "Synthetic input"
        model.sourceLanguage = "en"
        model.targetLanguage = "en"
        model.translate()
        model.triggerAITranslation()
        XCTAssertFalse(model.isAITranslating)
        XCTAssertFalse(model.showAIConfigPrompt)
        XCTAssertFalse(model.sendsTextToAI)
        XCTAssertTrue(model.aiTranslatedText.isEmpty)
        if OCRResultViewModel.supportsSystemTranslation {
            XCTAssertEqual(model.systemTranslatedText, "Synthetic input")
        } else {
            XCTAssertFalse(model.canTranslate)
        }
    }

    func testCancellationRetainsOnlyThisRequestTiming() {
        let now = ContinuousClock.now
        var timing = AITranslationTiming()
        let sent = UUID()
        timing.begin(sent)
        timing.start(sent, model: "actual-model", at: now)
        timing.finish(sent, at: now.advanced(by: .milliseconds(3200)), cancelled: true)
        XCTAssertTrue(timing.wasCancelled)
        XCTAssertEqual(timing.model, "actual-model")
        XCTAssertEqual(timing.duration, .milliseconds(3200))

        let beforeSend = UUID()
        timing.begin(beforeSend)
        XCTAssertFalse(timing.wasCancelled)
        timing.finish(sent, at: now, cancelled: true) // Superseded.
        XCTAssertFalse(timing.wasCancelled)
        timing.finish(beforeSend, at: now, cancelled: true)
        XCTAssertTrue(timing.wasCancelled)
        XCTAssertNil(timing.model)
        XCTAssertNil(timing.duration)
    }

    func testAIRequestTimingRejectsStaleCallbacksAndFormatsMonotonicDuration() {
        var timing = AITranslationTiming()
        let first = UUID(), second = UUID()
        let initial = ContinuousClock.now
        timing.begin(first)
        XCTAssertNil(timing.model) // A Keychain wait is not an attempted send.
        timing.start(first, model: "first-model", at: initial)
        timing.begin(second)
        timing.finish(first, at: initial.advanced(by: .seconds(6)))
        timing.start(first, model: "stale-model", at: initial)
        XCTAssertNil(timing.model)
        XCTAssertNil(timing.duration)
        timing.start(second, model: "actual-model", at: initial)
        timing.finish(second, at: initial.advanced(by: .milliseconds(3200)))
        XCTAssertEqual(timing.model, "actual-model")
        XCTAssertEqual(timing.duration, .milliseconds(3200))
        XCTAssertEqual(AITranslationTiming.elapsedLabel(.milliseconds(3200), locale: Locale(identifier: "en_US")), "3.2 s")
        XCTAssertEqual(AITranslationTiming.elapsedLabel(.milliseconds(3200), locale: Locale(identifier: "fr_FR")), "3,2 s")
        timing.finish(second, at: initial.advanced(by: .seconds(9)))
        XCTAssertEqual(timing.duration, .milliseconds(3200))
    }

    override func tearDown() {
        MockURLProtocol.reset()
        AITranslationService.resetThinkingStrategyCache()
        super.tearDown()
    }

    @MainActor
    func testEditingSourceInvalidatesCopyableTranslation() throws {
        guard OCRResultViewModel.supportsSystemTranslation else {
            throw XCTSkip("Requires System Translation")
        }
        let model = OCRResultViewModel()
        model.prepare(text: "Original source", initialMode: .edit)
        model.sourceLanguage = "en"
        model.targetLanguage = "en"
        XCTAssertFalse(model.showsTranslations)
        model.translate()
        XCTAssertTrue(model.showsTranslations)
        XCTAssertTrue(model.showAIConfigPrompt)
        XCTAssertEqual(model.systemTranslatedText, "Original source")

        model.sourceText = "Revised source"
        XCTAssertFalse(model.showAIConfigPrompt)
        XCTAssertTrue(model.systemTranslatedText.isEmpty)

        model.translate()
        XCTAssertEqual(model.systemTranslatedText, "Revised source")
    }

    @MainActor
    func testTranslateEntryAndNewSession() {
        let model = OCRResultViewModel()
        var expansions = 0
        model.onExpand = { expansions += 1 }
        model.prepare(text: "   ", initialMode: .translate)
        XCTAssertFalse(model.showsTranslations)
        model.prepare(text: "Hello", initialMode: .translate)
        XCTAssertTrue(model.showsTranslations)
        XCTAssertTrue(model.showAIConfigPrompt)
        XCTAssertEqual(model.isSystemTranslating, OCRResultViewModel.supportsSystemTranslation)
        model.cancelAllTranslations()
        model.translate()
        XCTAssertEqual(expansions, 1)
        model.prepare(text: "Hello", initialMode: .edit)
        XCTAssertFalse(model.showsTranslations)
        XCTAssertFalse(model.isTranslating)
        XCTAssertFalse(model.showAIConfigPrompt)
        model.swapLanguages()
        XCTAssertFalse(model.showsTranslations)
    }

    @MainActor
    func testEditorReturnShortcuts() throws {
        let editor = ResultNSTextView(frame: NSRect(x: 0, y: 0, width: 250, height: 100))
        var translations = 0
        var copies = 0
        editor.onReturn = { translations += 1 }
        editor.onCommandReturn = { copies += 1 }
        func press(_ flags: NSEvent.ModifierFlags = [], key: Int = kVK_Return) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: UInt16(key)
            ))
            editor.keyDown(with: event)
        }
        try press()
        try press(.numericPad, key: kVK_ANSI_KeypadEnter)
        try press(.shift)
        try press(.command)
        XCTAssertEqual(translations, 2)
        XCTAssertEqual(copies, 1)
        XCTAssertEqual(editor.string, "\n")
    }

    // MARK: - LanguageTools

    func testLanguageNormalizationAndEquality() {
        XCTAssertEqual(LanguageTools.normalized("en-US"), "en")
        XCTAssertEqual(LanguageTools.normalized("en-GB"), "en")
        XCTAssertEqual(LanguageTools.normalized("zh-CN"), "zh-Hans")
        XCTAssertEqual(LanguageTools.normalized("zh-TW"), "zh-Hant")
        XCTAssertEqual(LanguageTools.normalized("zh-Hant-HK"), "zh-Hant")

        XCTAssertTrue(LanguageTools.sameLanguage("en-US", "en-GB"))
        XCTAssertTrue(LanguageTools.sameLanguage("zh-CN", "zh-Hans"))
        XCTAssertFalse(LanguageTools.sameLanguage("zh-Hans", "zh-Hant"))
        XCTAssertFalse(LanguageTools.sameLanguage("en", "ja"))
    }

    func testDetectLanguageCoversProseJapaneseAndShortSymbols() {
        XCTAssertEqual(LanguageTools.detectLanguage(of: "你好，这是一段用于测试本地识别与翻译的简体中文文本。"), "zh-Hans")
        XCTAssertEqual(LanguageTools.detectLanguage(of: "This is a standard English paragraph from a technical document."), "en")
        XCTAssertEqual(LanguageTools.detectLanguage(of: "これはテスト用の日本語テキストです。"), "ja")
        // Short text with symbols must still produce a sensible source language rather than nil.
        XCTAssertEqual(LanguageTools.detectLanguage(of: "Error: ENOENT (line 42)"), "en")
        XCTAssertEqual(LanguageTools.detectLanguage(of: "确定 [⌘↩]"), "zh-Hans")
    }

    func testDefaultTargetSelection() {
        XCTAssertEqual(LanguageTools.defaultTarget(forSource: "zh-Hans", preferred: ["zh-Hans-CN"]), "en")
        XCTAssertEqual(LanguageTools.defaultTarget(forSource: "en", preferred: ["zh-Hans-CN"]), "zh-Hans")
        XCTAssertEqual(LanguageTools.defaultTarget(forSource: "ja", preferred: ["zh-Hans-CN"]), "zh-Hans")
        XCTAssertEqual(LanguageTools.defaultTarget(forSource: "en", preferred: ["en-US"]), "zh-Hans")
        XCTAssertEqual(LanguageTools.defaultTarget(forSource: "ja", preferred: ["en-US"]), "en")
    }

    func testMergeWrappedLinesPreservesParagraphsListsAndTerminalPunctuation() {
        let englishWrapped = """
        This is a long sentence that was
        wrapped across two visual lines
        by the UI layout.

        Second paragraph starts here.
        Next sentence after period.
        - First bullet item
        - Second bullet item
        1. Numbered step
        """
        let merged = LanguageTools.mergeWrappedLines(englishWrapped)
        XCTAssertEqual(
            merged,
            """
            This is a long sentence that was wrapped across two visual lines by the UI layout.

            Second paragraph starts here.
            Next sentence after period.
            - First bullet item
            - Second bullet item
            1. Numbered step
            """
        )

        let chineseWrapped = "这是一段被界面宽度\n自动折行的中文内容。\n下一行保持独立。"
        XCTAssertEqual(
            LanguageTools.mergeWrappedLines(chineseWrapped),
            "这是一段被界面宽度自动折行的中文内容。\n下一行保持独立。"
        )
    }

    // MARK: - AITranslationService

    func testResolvedEndpointURLValidationAndNormalization() throws {
        XCTAssertEqual(
            try AITranslationService.resolvedEndpointURL("https://api.openai.com").absoluteString,
            "https://api.openai.com/v1/chat/completions"
        )
        XCTAssertEqual(
            try AITranslationService.resolvedEndpointURL("https://api.openai.com/v1/").absoluteString,
            "https://api.openai.com/v1/chat/completions"
        )
        XCTAssertEqual(
            try AITranslationService.resolvedEndpointURL("https://api.deepseek.com/chat/completions").absoluteString,
            "https://api.deepseek.com/chat/completions"
        )
        XCTAssertEqual(
            try AITranslationService.resolvedEndpointURL("http://localhost:11434/v1").absoluteString,
            "http://localhost:11434/v1/chat/completions"
        )
        XCTAssertEqual(
            try AITranslationService.resolvedEndpointURL("http://127.0.0.1:8080/v1/chat/completions").absoluteString,
            "http://127.0.0.1:8080/v1/chat/completions"
        )

        XCTAssertThrowsError(try AITranslationService.resolvedEndpointURL("http://api.example.com/v1/chat/completions")) { error in
            XCTAssertEqual(error as? AITranslationError, .invalidEndpoint)
        }
        XCTAssertThrowsError(try AITranslationService.resolvedEndpointURL("https://user:pass@api.example.com/v1")) { error in
            XCTAssertEqual(error as? AITranslationError, .invalidEndpoint)
        }
        XCTAssertThrowsError(try AITranslationService.resolvedEndpointURL("https://api.example.com/v1?foo=bar")) { error in
            XCTAssertEqual(error as? AITranslationError, .invalidEndpoint)
        }
        XCTAssertThrowsError(try AITranslationService.resolvedEndpointURL("https://api.example.com/v1\nHeader: bad")) { error in
            XCTAssertEqual(error as? AITranslationError, .invalidEndpoint)
        }
    }

    func testBuildRequestValidationAndPayload() throws {
        let config = AITranslationConfig(endpoint: "https://api.example.com/v1", model: "gpt-4o-mini")
        XCTAssertThrowsError(
            try AITranslationService.buildRequest(text: "Hello", source: "en", target: "zh-Hans", config: config, apiKey: "", stream: true)
        ) { error in
            XCTAssertEqual(error as? AITranslationError, .missingConfiguration)
        }

        // Localhost allows empty API key.
        let localConfig = AITranslationConfig(endpoint: "http://localhost:11434", model: "qwen2.5")
        let localReq = try AITranslationService.buildRequest(text: "Hello", source: "en", target: "zh-Hans", config: localConfig, apiKey: "", stream: true)
        XCTAssertEqual(localReq.url?.absoluteString, "http://localhost:11434/v1/chat/completions")
        XCTAssertNil(localReq.value(forHTTPHeaderField: "Authorization"))

        let remoteReq = try AITranslationService.buildRequest(text: "Hello", source: "en", target: "zh-Hans", config: config, apiKey: "sk-secret", stream: true)
        XCTAssertEqual(remoteReq.value(forHTTPHeaderField: "Authorization"), "Bearer sk-secret")
        let body = try XCTUnwrap(remoteReq.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "gpt-4o-mini")
        XCTAssertEqual(json["stream"] as? Bool, true)
    }

    func testStreamingSSEParsesDeltasAndStripsThinkBlock() async throws {
        let sse = """
        data: {"choices":[{"delta":{"content":"<think>reasoning "}}]}

        data: {"choices":[{"delta":{"content":"steps</think>你好"}}]}

        data: {"choices":[{"delta":{"content":"，世界！"},"finish_reason":"stop"}]}

        data: [DONE]

        """
        let requestModel = OSAllocatedUnfairLock(initialState: String?.none)
        let session = makeMockSession { request in
            XCTAssertEqual(requestModel.withLock { $0 }, "deepseek-r1")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
            return (response, Data(sse.utf8))
        }

        let partials = OSAllocatedUnfairLock(initialState: [String]())
        let result = try await AITranslationService.translate(
            text: "Hello, world!",
            source: "en",
            target: "zh-Hans",
            config: AITranslationConfig(endpoint: "https://api.example.com/v1", model: "  deepseek-r1  "),
            apiKey: "sk-test",
            session: session,
            onRequestStart: { model in requestModel.withLock { $0 = model } },
            onPartial: { partial in partials.withLock { $0.append(partial) } }
        )

        XCTAssertEqual(result, "你好，世界！")
        let emitted = partials.withLock { $0 }
        XCTAssertFalse(emitted.contains { $0.contains("<think>") })
        XCTAssertEqual(emitted.last, "你好，世界！")
    }

    func testNonStreamingJSONFallbackWhenServerIgnoresStreamFlag() async throws {
        let payload = """
        {
          "choices": [
            {
              "message": { "content": "你好，世界！" },
              "finish_reason": "stop"
            }
          ]
        }
        """
        let session = makeMockSession { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (response, Data(payload.utf8))
        }

        let result = try await AITranslationService.translate(
            text: "Hello, world!",
            source: "en",
            target: "zh-Hans",
            config: AITranslationConfig(endpoint: "https://api.example.com/v1", model: "gpt-4o-mini"),
            apiKey: "sk-test",
            session: session
        )
        XCTAssertEqual(result, "你好，世界！")
    }

    func testHTTPErrorMappingMasksAPIKey() async {
        let secret = "sk-very-secret-token-123"
        let errorPayload = """
        {
          "error": {
            "message": "Invalid API key provided: sk-very-secret-token-123"
          }
        }
        """
        let session = makeMockSession { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (response, Data(errorPayload.utf8))
        }

        do {
            _ = try await AITranslationService.translate(
                text: "Hello",
                source: "en",
                target: "zh-Hans",
                config: AITranslationConfig(endpoint: "https://api.example.com/v1", model: "gpt-4o-mini"),
                apiKey: secret,
                session: session
            )
            XCTFail("Expected HTTP 401 error")
        } catch let error as AITranslationError {
            guard case .http(let code, let detail) = error else {
                return XCTFail("Unexpected error case: \(error)")
            }
            XCTAssertEqual(code, 401)
            XCTAssertNotNil(detail)
            XCTAssertFalse(detail?.contains(secret) ?? true)
            XCTAssertTrue(detail?.contains("••••") ?? false)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testConnectionTestProbeSuccess() async throws {
        let payload = """
        {
          "choices": [
            {
              "message": { "content": "你好" },
              "finish_reason": "stop"
            }
          ]
        }
        """
        let session = makeMockSession { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(payload.utf8))
        }

        let result = try await AITranslationService.testConnection(
            config: AITranslationConfig(endpoint: "https://api.example.com/v1", model: "gpt-4o-mini"),
            apiKey: "sk-test",
            session: session
        )
        XCTAssertEqual(result.thinkingOutcome, .followDefault)
    }

    func testFollowDefaultOmitsThinkingParameters() throws {
        let config = AITranslationConfig(endpoint: "https://api.example.com/v1", model: "gpt-5.4")
        let req = try AITranslationService.buildRequest(
            text: "Hello",
            source: "en",
            target: "zh-Hans",
            config: config,
            apiKey: "sk-test",
            stream: true
        )
        let json = try XCTUnwrap(Self.requestBodyJSON(req))
        XCTAssertNil(json["reasoning_effort"])
        XCTAssertNil(json["thinking"])
        XCTAssertNil(json["enable_thinking"])
    }

    func testMinimizeModeFallsBackFromNoneToLowAndCachesWinningStrategy() async throws {
        let seenEfforts = OSAllocatedUnfairLock(initialState: [String?]())
        let session = makeMockSession { request in
            let effort = Self.requestBodyJSON(request)?["reasoning_effort"] as? String
            seenEfforts.withLock { $0.append(effort) }
            if effort == "none" {
                let err = #"{"error":{"message":"Invalid reasoning_effort: none. Valid values are: high, low, medium"}}"#
                let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (response, Data(err.utf8))
            }
            let sse = """
            data: {"choices":[{"delta":{"content":"你好"},"finish_reason":"stop"}]}

            data: [DONE]

            """
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
            return (response, Data(sse.utf8))
        }

        let config = AITranslationConfig(
            endpoint: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions",
            model: "gemini-3-flash",
            thinkingMode: .minimize
        )
        let first = try await AITranslationService.translate(
            text: "Hello",
            source: "en",
            target: "zh-Hans",
            config: config,
            apiKey: "sk-test",
            session: session
        )
        XCTAssertEqual(first, "你好")
        XCTAssertEqual(seenEfforts.withLock { $0 }, ["none", "low"])

        // Second request should reuse cached `.reasoningEffortLow` with zero fallback roundtrips.
        let second = try await AITranslationService.translate(
            text: "Hello",
            source: "en",
            target: "zh-Hans",
            config: config,
            apiKey: "sk-test",
            session: session
        )
        XCTAssertEqual(second, "你好")
        XCTAssertEqual(seenEfforts.withLock { $0 }, ["none", "low", "low"])
    }

    func testMinimizeModeSkipsDirectlyToOmitForNonReasoningModel() async throws {
        let seenEfforts = OSAllocatedUnfairLock(initialState: [String?]())
        let session = makeMockSession { request in
            let effort = Self.requestBodyJSON(request)?["reasoning_effort"] as? String
            seenEfforts.withLock { $0.append(effort) }
            if effort != nil {
                let err = #"{"error":{"message":"Invalid 'reasoning_effort' for non-reasoning model: gpt-4o-mini"}}"#
                let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (response, Data(err.utf8))
            }
            let payload = #"{"choices":[{"message":{"content":"你好"},"finish_reason":"stop"}]}"#
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(payload.utf8))
        }

        let config = AITranslationConfig(
            endpoint: "https://api.openai.com/v1",
            model: "gpt-4o-mini",
            thinkingMode: .minimize
        )
        let result = try await AITranslationService.testConnection(
            config: config,
            apiKey: "sk-test",
            session: session
        )
        XCTAssertEqual(result.thinkingOutcome, .unsupportedFallback)
        XCTAssertEqual(seenEfforts.withLock { $0 }, ["none", nil])
    }

    func testMinimizeModeDoesNotRetryUnrelatedErrors() async {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let session = makeMockSession { request in
            attempts.withLock { $0 += 1 }
            let err = #"{"error":{"code":"context_length_exceeded","message":"Input is too long"}}"#
            let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
            return (response, Data(err.utf8))
        }

        let config = AITranslationConfig(
            endpoint: "https://api.openai.com/v1",
            model: "gpt-5.4",
            thinkingMode: .minimize
        )
        do {
            _ = try await AITranslationService.translate(
                text: "Hello",
                source: "en",
                target: "zh-Hans",
                config: config,
                apiKey: "sk-test",
                session: session
            )
            XCTFail("Expected inputTooLong error")
        } catch let error as AITranslationError {
            XCTAssertEqual(error, .inputTooLong)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(attempts.withLock { $0 }, 1)
    }

    func testMinimizeModeUsesProviderSpecificStrategiesWithFallback() async throws {
        let seenBodies = OSAllocatedUnfairLock(initialState: [[String]]())
        let session = makeMockSession { request in
            let body = Self.requestBodyJSON(request) ?? [:]
            var markers: [String] = []
            if let enable = body["enable_thinking"] as? Bool {
                markers.append("enable_thinking:\(enable)")
            }
            if let effort = body["reasoning_effort"] as? String {
                markers.append("reasoning_effort:\(effort)")
            }
            seenBodies.withLock { $0.append(markers) }

            if body["enable_thinking"] != nil {
                let err = #"{"error":{"code":"invalid_parameter_error","message":"enable_thinking=false is not supported"}}"#
                let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (response, Data(err.utf8))
            }
            if (body["reasoning_effort"] as? String) == "none" {
                let err = #"{"error":{"message":"Invalid value 'none' for reasoning_effort"}}"#
                let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (response, Data(err.utf8))
            }
            let payload = #"{"choices":[{"message":{"content":"你好"},"finish_reason":"stop"}]}"#
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(payload.utf8))
        }

        let config = AITranslationConfig(
            endpoint: "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions",
            model: "glm-5.4",
            thinkingMode: .minimize
        )
        let result = try await AITranslationService.testConnection(
            config: config,
            apiKey: "sk-test",
            session: session
        )
        XCTAssertEqual(result.thinkingOutcome, .minimized)
        XCTAssertEqual(seenBodies.withLock { $0 }, [
            ["enable_thinking:false"],
            ["reasoning_effort:none"],
            ["reasoning_effort:low"]
        ])
    }

    func testConnectionTestReportsStillThinkingWhenReasoningObserved() async throws {
        let payload = """
        {
          "choices": [
            {
              "message": {
                "content": "你好",
                "reasoning_content": "Translate Hello to Chinese."
              },
              "finish_reason": "stop"
            }
          ]
        }
        """
        let session = makeMockSession { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(payload.utf8))
        }

        let result = try await AITranslationService.testConnection(
            config: AITranslationConfig(
                endpoint: "https://api.example.com/v1",
                model: "custom-reasoner",
                thinkingMode: .minimize
            ),
            apiKey: "sk-test",
            session: session
        )
        XCTAssertEqual(result.thinkingOutcome, .stillThinking)
    }

    func testStreamingReasoningContentAndThoughtTagTriggerOnThinking() async throws {
        let sse = """
        data: {"choices":[{"delta":{"reasoning_content":"step 1","reasoning":{"summary":"ignored"}}}]}

        data: {"choices":[{"delta":{"content":"<thought>inner</thought>你好"},"finish_reason":"stop"}]}

        data: [DONE]

        """
        let session = makeMockSession { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
            return (response, Data(sse.utf8))
        }

        let thinkingEvents = OSAllocatedUnfairLock(initialState: 0)
        let partials = OSAllocatedUnfairLock(initialState: [String]())
        let result = try await AITranslationService.translate(
            text: "Hello",
            source: "en",
            target: "zh-Hans",
            config: AITranslationConfig(endpoint: "https://api.example.com/v1", model: "reasoner"),
            apiKey: "sk-test",
            session: session,
            onThinking: { thinkingEvents.withLock { $0 += 1 } },
            onPartial: { partial in partials.withLock { $0.append(partial) } }
        )
        XCTAssertEqual(result, "你好")
        XCTAssertEqual(thinkingEvents.withLock { $0 }, 1)
        XCTAssertEqual(partials.withLock { $0 }, ["你好"])
    }

    // MARK: - Helpers

    private static func requestBodyJSON(_ request: URLRequest) -> [String: Any]? {
        let data: Data
        if let body = request.httpBody {
            data = body
        } else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var collected = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                collected.append(buffer, count: count)
            }
            data = collected
        } else {
            return nil
        }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func makeMockSession(handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) -> URLSession {
        MockURLProtocol.setHandler(handler)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }
}

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let handlerLock = OSAllocatedUnfairLock<(@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?>(initialState: nil)

    static func setHandler(_ handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) {
        handlerLock.withLock { $0 = handler }
    }

    static func reset() {
        handlerLock.withLock { $0 = nil }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handlerLock.withLock({ $0 }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
