import Foundation
@testable import MentraBluetoothSDK
import XCTest

final class GeminiLiveTranslateTests: XCTestCase {
    func testApiKeySanitizationRejectsPlaceholdersAndEmpty() {
        XCTAssertNil(GeminiTranslationConfig.sanitizedApiKey(nil))
        XCTAssertNil(GeminiTranslationConfig.sanitizedApiKey(""))
        XCTAssertNil(GeminiTranslationConfig.sanitizedApiKey("   \n\t "))
        XCTAssertNil(GeminiTranslationConfig.sanitizedApiKey("$(EASY2SEE_GEMINI_API_KEY)"))
        XCTAssertNil(GeminiTranslationConfig.sanitizedApiKey("prefix-$(FOO)"))
        XCTAssertEqual(GeminiTranslationConfig.sanitizedApiKey("  test-key-123 \n"), "test-key-123")
    }

    func testLanguageNormalizationAndProbeDecision() {
        // bo-IN maps to "bo" for Gemini API while remaining recognized as Tibetan.
        XCTAssertEqual(GeminiTranslationConfig.liveModel, "models/gemini-4-live-translate")
        XCTAssertEqual(GeminiTranslationConfig.tibetanRestModel, "models/gemini-4-hydrogen")
        XCTAssertEqual(GeminiTranslationConfig.normalizeApiTargetLanguage("bo-IN"), "bo")
        XCTAssertEqual(GeminiTranslationConfig.normalizeApiTargetLanguage("bo-CN"), "bo")
        XCTAssertEqual(GeminiTranslationConfig.normalizeApiTargetLanguage("bo"), "bo")
        XCTAssertTrue(GeminiTranslationConfig.isTibetanLanguage("bo-IN"))
        XCTAssertFalse(GeminiTranslationConfig.isTibetanLanguage("zh-TW"))

        // Traditional vs Simplified Chinese preserved cleanly.
        XCTAssertEqual(GeminiTranslationConfig.normalizeApiTargetLanguage("zh-TW"), "zh-TW")
        XCTAssertEqual(GeminiTranslationConfig.normalizeApiTargetLanguage("zh-Hant"), "zh-TW")
        XCTAssertEqual(GeminiTranslationConfig.normalizeApiTargetLanguage("zh-CN"), "zh-CN")
        XCTAssertEqual(GeminiTranslationConfig.normalizeApiTargetLanguage("en-US"), "en-US")

        // Detected source normalization for TranslationController passthrough checks.
        XCTAssertEqual(GeminiTranslationConfig.normalizeDetectedSourceLanguage("zh-Hant"), "zh-TW")
        XCTAssertEqual(GeminiTranslationConfig.normalizeDetectedSourceLanguage("zh-Hans"), "zh-CN")
        XCTAssertEqual(GeminiTranslationConfig.normalizeDetectedSourceLanguage("en"), "en-US")
        XCTAssertEqual(GeminiTranslationConfig.normalizeDetectedSourceLanguage("bo"), "bo-IN")
        XCTAssertEqual(GeminiTranslationConfig.normalizeDetectedSourceLanguage(nil), "auto")

        // Engine-aware probe policy.
        let boPairs = [["source": "*", "target": "bo-IN"]]
        let zhPairs = [["source": "*", "target": "zh-TW"]]

        let autoWithKey = LocalTranslationLocales.geminiProbeDecision(
            engine: "auto",
            hasGeminiApiKey: true,
            pairs: boPairs
        )
        XCTAssertEqual(autoWithKey?.available, true)
        XCTAssertEqual(autoWithKey?.reason, "gemini-live")

        let tibetanInWithKey = LocalTranslationLocales.geminiProbeDecision(
            engine: "tibetan_in",
            hasGeminiApiKey: true,
            pairs: zhPairs
        )
        XCTAssertEqual(tibetanInWithKey?.available, true)
        XCTAssertEqual(tibetanInWithKey?.reason, "gemini-live")

        let tibetanInNoKey = LocalTranslationLocales.geminiProbeDecision(
            engine: "tibetan_in",
            hasGeminiApiKey: false,
            isOnline: true,
            pairs: zhPairs
        )
        XCTAssertEqual(tibetanInNoKey?.available, false)
        XCTAssertEqual(tibetanInNoKey?.reason, "gemini-no-key")

        let tibetanInOffline = LocalTranslationLocales.geminiProbeDecision(
            engine: "tibetan_in",
            hasGeminiApiKey: true,
            isOnline: false,
            pairs: zhPairs
        )
        XCTAssertEqual(tibetanInOffline?.available, false)
        XCTAssertEqual(tibetanInOffline?.reason, "gemini-offline")

        // Tibetan target (`bo-IN`) in `auto` mode surfaces explicit no-key / offline reasons
        // instead of falling through to Apple's generic "translation-unsupported".
        let autoBoNoKey = LocalTranslationLocales.geminiProbeDecision(
            engine: "auto",
            hasGeminiApiKey: false,
            isOnline: true,
            pairs: boPairs
        )
        XCTAssertEqual(autoBoNoKey?.available, false)
        XCTAssertEqual(autoBoNoKey?.reason, "gemini-no-key")

        let autoBoOffline = LocalTranslationLocales.geminiProbeDecision(
            engine: "auto",
            hasGeminiApiKey: true,
            isOnline: false,
            pairs: boPairs
        )
        XCTAssertEqual(autoBoOffline?.available, false)
        XCTAssertEqual(autoBoOffline?.reason, "gemini-offline")

        // Local mode and non-Tibetan auto-without-key fall through to Apple LanguageAvailability (`nil`).
        XCTAssertNil(LocalTranslationLocales.geminiProbeDecision(engine: "local", hasGeminiApiKey: true, isOnline: true, pairs: zhPairs))
        XCTAssertNil(LocalTranslationLocales.geminiProbeDecision(engine: "auto", hasGeminiApiKey: false, isOnline: true, pairs: zhPairs))
    }

    func testRuntimeKeyStoreReturnsOnlyStatusAndClearsWithoutBundleFallback() {
        let store = GeminiApiKeyStore(backing: InMemoryGeminiApiKeyBackingStore())
        XCTAssertNil(store.resolveKey())
        XCTAssertEqual(store.status(), .init(configured: false, source: .none))
        let saved = store.setKey("  synthetic-runtime-key  ")
        XCTAssertEqual(saved, .init(configured: true, source: .keychain))
        XCTAssertEqual(store.resolveKey(), "synthetic-runtime-key")
        XCTAssertEqual(Set(saved.dictionary.keys), Set(["configured", "source"]))
        XCTAssertFalse(String(describing: saved.dictionary).contains("synthetic-runtime-key"))
        XCTAssertEqual(store.setKey(""), .init(configured: false, source: .none))
        XCTAssertNil(store.resolveKey())
    }

    @MainActor
    func testGoAwayFlushesOpenTurnAndStartsProactiveMakeBeforeBreakRotation() {
        let client = GeminiLiveTranslateClient()
        var emitted: [[String: Any]] = []
        var proactiveCalls: [(timeLeft: String?, handle: String?)] = []
        client.onEvent = { emitted.append($0) }
        client.onProactiveGoAwayReconnect = { timeLeft, handle in
            proactiveCalls.append((timeLeft, handle))
        }

        // Start in `.auto` mode with a test key (no real audio needed; messages are injected deterministically).
        XCTAssertTrue(client.configure(engine: .auto, pairs: [["source": "*", "target": "bo-IN"]], apiKeyOverride: "fake-key-for-unit-test"))
        defer { client.shutdown() }

        // 1. Primary socket completes setup and receives a resumption handle + partial turn.
        client.injectServerMessageForTesting(["setupComplete": [:]], fromStandby: false)
        XCTAssertTrue(client.isWebSocketReady)
        client.injectServerMessageForTesting([
            "sessionResumptionUpdate": ["resumable": true, "newHandle": "resume-handle-abc123"],
        ])
        XCTAssertEqual(client.storedResumeHandle, "resume-handle-abc123")

        client.injectServerMessageForTesting([
            "serverContent": [
                "inputTranscription": ["text": "大家好", "languageCode": "zh-Hant"],
                "outputTranscription": ["text": "སྐུ་ཁམས་བཟང་།"],
            ],
        ])
        XCTAssertEqual(emitted.last?["isFinal"] as? Bool, false)

        // 2. Server sends `goAway`: open turn flushes as `isFinal: true`, proactive standby socket opens,
        //    AND active socket remains `isWebSocketReady == true` until standby finishes `setupComplete`!
        client.injectServerMessageForTesting([
            "goAway": ["timeLeft": "30s"],
        ])
        XCTAssertEqual(emitted.last?["isFinal"] as? Bool, true)
        XCTAssertEqual(emitted.last?["text"] as? String, "སྐུ་ཁམས་བཟང་།")
        XCTAssertEqual(proactiveCalls.count, 1)
        XCTAssertEqual(proactiveCalls[0].timeLeft, "30s")
        XCTAssertEqual(proactiveCalls[0].handle, "resume-handle-abc123")
        XCTAssertTrue(client.isProactiveRotationInFlight, "Standby resumed WS must open proactively before old WS closes")
        XCTAssertTrue(client.isWebSocketReady, "Active WS must stay live during make-before-break handshake")

        // 3. Standby socket receives `setupComplete`: atomic swap completes and standby slot clears!
        client.injectServerMessageForTesting(["setupComplete": [:]], fromStandby: true)
        XCTAssertFalse(client.isProactiveRotationInFlight, "Standby WS should be promoted to active")
        XCTAssertTrue(client.isWebSocketReady)
    }

    @MainActor
    func testDeviceManagerGeminiApiKeyBridgeLifecycle() async {
        let mgr = DeviceManager.shared
        // Clear any prior test state.
        let cleared0 = mgr.setGeminiApiKey("")
        XCTAssertEqual(cleared0["configured"] as? Bool, false)
        XCTAssertEqual(cleared0["source"] as? String, "none")

        // Probing Tibetan without a key returns explicit "gemini-no-key".
        let probeNoKey = await mgr.probeLocalTranslation(pairs: [["source": "*", "target": "bo-IN"]], engine: "auto")
        XCTAssertEqual(probeNoKey["available"] as? Bool, false)
        XCTAssertEqual(probeNoKey["reason"] as? String, "gemini-no-key")

        // Saving a key updates status to keychain without ever exposing key bytes, and makes bo-IN immediately available!
        let saved = mgr.setGeminiApiKey("test-runtime-key-xyz")
        XCTAssertEqual(saved["configured"] as? Bool, true)
        XCTAssertEqual(saved["source"] as? String, "keychain")
        XCTAssertEqual(Set(saved.keys), Set(["configured", "source"]))
        XCTAssertFalse(String(describing: saved).contains("test-runtime-key-xyz"))

        let status = mgr.getGeminiApiKeyStatus()
        XCTAssertEqual(status["configured"] as? Bool, true)
        XCTAssertEqual(status["source"] as? String, "keychain")

        let probeWithKey = await mgr.probeLocalTranslation(pairs: [["source": "*", "target": "bo-IN"]], engine: "auto")
        XCTAssertEqual(probeWithKey["available"] as? Bool, true)
        XCTAssertEqual(probeWithKey["reason"] as? String, "gemini-live")

        // Clean up back to none.
        let cleared1 = mgr.setGeminiApiKey("")
        XCTAssertEqual(cleared1["configured"] as? Bool, false)
        XCTAssertEqual(cleared1["source"] as? String, "none")
    }

    func testTibetanBpeGlitchSanitizerRemovesForeignGlitchesPreservesValidMixedText() {
        // Real empirical g4lt outputs captured during Phase 1 (#83):
        let sample1 = "སྐུ་ཁམས་བཟང་།ང་ནི་བསྟན་འཛིན་དབྱངས་ཅན་མཚོ་ཡིན།ᱤང་ལིशམིང་ལ་Tensin Yusoཟེར། འདི་ནི་བོད་མིང་ཞིག་རེད།բայցང་ཐའེ་ཝན་ནས་ཡིན།"
        let clean1 = GeminiTibetanSanitizer.sanitize(sample1, targetLanguage: "bo-IN")
        XCTAssertTrue(clean1.contains("སྐུ་ཁམས་བཟང་།"))
        XCTAssertTrue(clean1.contains("བསྟན་འཛིན་དབྱངས་ཅན་མཚོ"))
        XCTAssertTrue(clean1.contains("Tensin Yuso"), "Must preserve proper Latin names: \(clean1)")
        XCTAssertTrue(clean1.contains("ཐའེ་ཝན་ནས་ཡིན།"))
        XCTAssertFalse(clean1.contains("ᱤ"), "Must strip Ol Chiki scalar")
        XCTAssertFalse(clean1.contains("श"), "Must strip Devanagari scalar")
        XCTAssertFalse(clean1.contains("բ"), "Must strip Armenian scalars")

        let sample2 = "གྲོགས་པོ་རྙིнгཔ་དང་2026ལོའི་འབྱུང་འཕriད་པའི་ཀུན་སྤྱོད་དང་མཐunཔའི་ AI སྲིད་སྐྱོང་།"
        let clean2 = GeminiTibetanSanitizer.sanitize(sample2, targetLanguage: "bo")
        XCTAssertTrue(clean2.contains("2026"), "Must preserve digits")
        XCTAssertTrue(clean2.contains("AI"), "Must preserve Latin acronyms")
        XCTAssertFalse(clean2.contains("нг"), "Must strip Cyrillic glitch")
        XCTAssertFalse(clean2.contains("ri"), "Must strip embedded lowercase ASCII BPE glitch inside Tibetan word")
        XCTAssertFalse(clean2.contains("un"), "Must strip embedded lowercase ASCII BPE glitch inside Tibetan word")

        // Non-Tibetan targets are completely untouched.
        let nonTibetan = "Привет, 台灣 AI 2026!"
        XCTAssertEqual(GeminiTibetanSanitizer.sanitize(nonTibetan, targetLanguage: "zh-TW"), nonTibetan)
    }

    func testTurnAccumulatorCumulativeInterimsEchoTargetAndBoundaryFlush() {
        var acc = GeminiTurnAccumulator(subscribedTarget: "bo-IN")
        let firstUid = acc.currentUtteranceId

        // 1. Input arrives ahead of output: emits cumulative interim echoing exact subscribed target "bo-IN".
        let e1 = acc.appendInput("大家好，", languageCode: "zh-Hant")
        XCTAssertEqual(e1?.utteranceId, firstUid)
        XCTAssertEqual(e1?.isFinal, false)
        XCTAssertEqual(e1?.originalText, "大家好，")
        XCTAssertEqual(e1?.text, "")
        XCTAssertEqual(e1?.sourceLanguage, "zh-TW")
        XCTAssertEqual(e1?.targetLanguage, "bo-IN")
        XCTAssertEqual(e1?.provider, "gemini-live")

        // 2. Output deltas accumulate (never overwrite earlier deltas!).
        let o1 = acc.appendOutput("སྐུ་ཁམས་")
        XCTAssertEqual(o1.count, 1)
        XCTAssertEqual(o1[0].text, "སྐུ་ཁམས་")
        XCTAssertEqual(o1[0].originalText, "大家好，")
        XCTAssertEqual(o1[0].isFinal, false)

        let o2 = acc.appendOutput("བཟང་།")
        XCTAssertEqual(o2.count, 1)
        XCTAssertEqual(o2[0].text, "སྐུ་ཁམས་བཟང་།")
        XCTAssertEqual(o2[0].utteranceId, firstUid)

        // 3. turnComplete emits ONE isFinal:true, resets buffers, and mints a fresh utteranceId.
        let final1 = acc.completeTurn()
        XCTAssertEqual(final1?.isFinal, true)
        XCTAssertEqual(final1?.utteranceId, firstUid)
        XCTAssertEqual(final1?.text, "སྐུ་ཁམས་བཟང་།")
        XCTAssertEqual(final1?.targetLanguage, "bo-IN")
        XCTAssertNotEqual(acc.currentUtteranceId, firstUid)

        // Subsequent empty completeTurn returns nil (never emits blank finals).
        XCTAssertNil(acc.completeTurn())

        // 4. Long continuous speech (>180 chars) flushes cleanly at Tibetan shad `།` boundary.
        let sentenceA = String(repeating: "བོད་སྐད་དང་ཐའེ་ཝན་གྱི་མཛའ་འབྲེལ། ", count: 6) // ~186 chars with shad
        let tailB = "ཐུགས་རྗེ་ཆེ་"
        let longEmissions = acc.appendOutput(sentenceA + tailB)
        XCTAssertEqual(longEmissions.count, 2, "Should emit committed final up to shad + interim remainder")
        XCTAssertTrue(longEmissions[0].isFinal)
        XCTAssertTrue(longEmissions[0].text.hasSuffix("།"))
        XCTAssertFalse(longEmissions[1].isFinal)
        XCTAssertEqual(longEmissions[1].text, tailB)
        XCTAssertNotEqual(longEmissions[0].utteranceId, longEmissions[1].utteranceId)
    }

    func testTibetanVadChunkerSilenceNoiseSplitAndWavHeader() {
        var vad = TibetanAudioVadChunker()

        func makeFrame(amplitude: Int16) -> Data {
            var samples = [Int16](repeating: 0, count: TibetanAudioVadChunker.frameSamples)
            if amplitude > 0 {
                for i in 0 ..< samples.count {
                    samples[i] = (i % 2 == 0) ? amplitude : -amplitude
                }
            }
            return samples.withUnsafeBytes { Data($0) }
        }

        let silence = makeFrame(amplitude: 20) // RMS = 20 << 380
        let speech = makeFrame(amplitude: 3000) // RMS = 3000 >> 380

        // 1. Pure silence + brief 200ms cough (< 0.5s minVoicedFrames) emits 0 chunks.
        for _ in 0 ..< 5 { XCTAssertTrue(vad.append(pcm16le: silence).isEmpty) }
        for _ in 0 ..< 2 { XCTAssertTrue(vad.append(pcm16le: speech).isEmpty) }
        for _ in 0 ..< 10 { XCTAssertTrue(vad.append(pcm16le: silence).isEmpty) }

        // 2. 1.2s voiced speech + 0.5s trailing silence emits 1 chunk (200ms pre-roll + 12 speech + 5 silence = 19 frames).
        var emitted: [Data] = []
        for _ in 0 ..< 12 { emitted.append(contentsOf: vad.append(pcm16le: speech)) }
        XCTAssertTrue(emitted.isEmpty)
        for _ in 0 ..< 5 { emitted.append(contentsOf: vad.append(pcm16le: silence)) }
        XCTAssertEqual(emitted.count, 1)
        XCTAssertEqual(emitted[0].count, 19 * TibetanAudioVadChunker.frameBytes)

        // Verify valid 44-byte RIFF/WAVE PCM header.
        let wav = WavEncoder.encodePcm16Mono16k(emitted[0])
        XCTAssertEqual(wav.count, 44 + emitted[0].count)
        XCTAssertEqual(String(data: wav[0 ..< 4], encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav[8 ..< 12], encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: wav[12 ..< 16], encoding: .ascii), "fmt ")
        XCTAssertEqual(String(data: wav[36 ..< 40], encoding: .ascii), "data")

        // 3. Continuous 6.5s speech splits at 4.5s ceiling with 300ms overlap, and flush returns remainder.
        var longChunks: [Data] = []
        for _ in 0 ..< 65 { longChunks.append(contentsOf: vad.append(pcm16le: speech)) }
        XCTAssertEqual(longChunks.count, 1)
        XCTAssertEqual(longChunks[0].count, 45 * TibetanAudioVadChunker.frameBytes)
        let tail = vad.flush()
        XCTAssertNotNil(tail)
        // 3 overlap frames + 20 remaining frames = 23 frames
        XCTAssertEqual(tail?.count, 23 * TibetanAudioVadChunker.frameBytes)
    }

    func testOrderedResultBufferDeliversStrictlyInSequence() {
        var buf = OrderedResultBuffer<String>()
        XCTAssertEqual(buf.complete(seq: 3, value: "c"), [])
        XCTAssertEqual(buf.complete(seq: 1, value: "a"), ["a"])
        // seq 2 fails (nil) -> advances cursor and immediately releases seq 3!
        XCTAssertEqual(buf.complete(seq: 2, value: nil), ["c"])
        XCTAssertEqual(buf.complete(seq: 4, value: "d"), ["d"])
    }

    func testParseTibetanRestResponseHandlesRawAndFencedJson() {
        let rawPayload = """
        {"candidates":[{"content":{"parts":[{"text":"{\\"bo\\":\\"སྐུ་ཁམས་བཟང་།\\",\\"translation\\":\\"您好。\\"}"}]}}]}
        """
        let r1 = GeminiLiveTranslateClient.parseTibetanRestResponse(Data(rawPayload.utf8))
        XCTAssertEqual(r1?.bo, "སྐུ་ཁམས་བཟང་།")
        XCTAssertEqual(r1?.translation, "您好。")

        let fencedPayload = """
        {"candidates":[{"content":{"parts":[{"text":"```json\\n{\\"bo\\":\\"ཐུགས་རྗེ་ཆེ།\\",\\"translation\\":\\"謝謝。\\"}\\n```"}]}}]}
        """
        let r2 = GeminiLiveTranslateClient.parseTibetanRestResponse(Data(fencedPayload.utf8))
        XCTAssertEqual(r2?.bo, "ཐུགས་རྗེ་ཆེ།")
        XCTAssertEqual(r2?.translation, "謝謝。")
    }

    @MainActor
    func testLiveSetupRequestsAudioModalityAndSkipsModelTurnAudioFrames() {
        let setup = GeminiLiveTranslateClient.setupMessage(targetWireTag: "zh-TW", resumeHandle: nil)
        let inner = setup["setup"] as? [String: Any]
        let gen = inner?["generationConfig"] as? [String: Any]
        let modalities = gen?["responseModalities"] as? [String]
        let tx = gen?["translationConfig"] as? [String: Any]
        XCTAssertEqual(inner?["model"] as? String, GeminiTranslationConfig.liveModel)
        XCTAssertEqual(modalities, ["AUDIO"])
        XCTAssertEqual(tx?["targetLanguageCode"] as? String, "zh-TW")
        XCTAssertEqual(tx?["echoTargetLanguage"] as? Bool, true)
        XCTAssertNotNil(inner?["inputAudioTranscription"] as? [String: Any])
        XCTAssertNotNil(inner?["outputAudioTranscription"] as? [String: Any])

        let client = GeminiLiveTranslateClient()
        var emitted: [[String: Any]] = []
        client.onEvent = { emitted.append($0) }
        XCTAssertTrue(client.configure(engine: .auto, pairs: [["source": "*", "target": "zh-TW"]], apiKeyOverride: "fake-key-for-unit-test"))
        defer { client.shutdown() }

        client.injectServerMessageForTesting(["setupComplete": [:]])
        client.injectServerMessageForTesting([
            "serverContent": [
                "modelTurn": [
                    "parts": [
                        ["inlineData": ["mimeType": "audio/pcm;rate=24000", "data": "AAAAAAAAAAAAAAAA"]],
                    ],
                ],
            ],
        ])
        XCTAssertTrue(emitted.isEmpty)

        client.injectServerMessageForTesting([
            "serverContent": [
                "inputTranscription": ["text": "Hello", "languageCode": "en"],
            ],
        ])
        client.injectServerMessageForTesting([
            "serverContent": [
                "modelTurn": [
                    "parts": [
                        ["inlineData": ["mimeType": "audio/pcm;rate=24000", "data": "BBBBBBBBBBBBBBBB"]],
                    ],
                ],
                "outputTranscription": ["text": "你好"],
            ],
        ])
        client.injectServerMessageForTesting(["serverContent": ["turnComplete": true]])

        XCTAssertEqual(emitted.count, 3)
        XCTAssertEqual(emitted.map { $0["isFinal"] as? Bool }, [false, false, true])
        XCTAssertEqual(emitted.last?["text"] as? String, "你好")
        XCTAssertEqual(emitted.last?["originalText"] as? String, "Hello")
    }

    /// Live-fire end-to-end verification against Google's real endpoints using the production
    /// `GeminiLiveTranslateClient` (skipped unless `GEMINI_LIVE_TEST_KEY` and
    /// `GEMINI_LIVE_FIXTURE_DIR` are set in memory by the test runner).
    @MainActor
    func testLiveFireGeminiTranslateWhenEnvConfigured() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let key = env["GEMINI_LIVE_TEST_KEY"], !key.isEmpty,
              let fixtureDir = env["GEMINI_LIVE_FIXTURE_DIR"], !fixtureDir.isEmpty
        else {
            return
        }

        // --- 1. Live WS `"auto"` mode: zh-TW -> bo-IN on fixture-b-zhtw.pcm (12s + 2s silence) ---
        let zhPath = URL(fileURLWithPath: fixtureDir).appendingPathComponent("fixture-b-zhtw.pcm")
        let zhPcm = try Data(contentsOf: zhPath)
        let client = GeminiLiveTranslateClient()
        var wsEvents: [[String: Any]] = []
        client.onEvent = { ev in wsEvents.append(ev) }

        XCTAssertTrue(client.configure(engine: .auto, pairs: [["source": "*", "target": "bo-IN"]], apiKeyOverride: key))

        // Wait up to 5s for WS setupComplete before streaming.
        let waitDeadline = Date().addingTimeInterval(5.0)
        while !client.isWebSocketReady && Date() < waitDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(client.isWebSocketReady, "Gemini Live WS must complete setup within 5s")

        let maxZhBytes = min(zhPcm.count, 12 * 32_000)
        let stepBytes = 3_200 // 100ms
        var off = 0
        while off < maxZhBytes {
            let end = min(off + stepBytes, maxZhBytes)
            client.acceptAudio(pcm16le: zhPcm.subdata(in: off ..< end))
            off = end
            try await Task.sleep(nanoseconds: 50_000_000) // 2x real-time
        }
        // Stream 2s silence so g4lt flushes the final Tibetan clause cleanly.
        let sil = Data(count: stepBytes)
        for _ in 0 ..< 20 {
            client.acceptAudio(pcm16le: sil)
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        client.flushPendingAudio()
        try await Task.sleep(nanoseconds: 2_500_000_000)
        client.shutdown()

        let wsTexts = wsEvents.compactMap { $0["text"] as? String }.filter { !$0.isEmpty }
        XCTAssertFalse(wsTexts.isEmpty, "Live WS zh-TW->bo-IN must emit non-empty Tibetan text")
        let lastWsText = wsTexts.last ?? ""
        XCTAssertTrue(G2TwoToneCaptionRenderer.containsTibetan(lastWsText), "Output must contain Tibetan Unicode: \(lastWsText)")
        XCTAssertTrue(wsEvents.allSatisfy { ($0["targetLanguage"] as? String) == "bo-IN" }, "Must echo subscribed target bo-IN")
        XCTAssertTrue(wsEvents.allSatisfy { ($0["provider"] as? String) == "gemini-live" })
        // Verify sanitizer removed any stray Ol Chiki / Armenian / Cyrillic glitches.
        XCTAssertFalse(lastWsText.unicodeScalars.contains { ($0.value >= 0x1C50 && $0.value <= 0x1C7F) || ($0.value >= 0x0530 && $0.value <= 0x058F) })
        print("LIVE_FIRE_WS_ZH_TO_BO events=\(wsEvents.count) lastText=\(lastWsText)")

        // --- 2. Live REST `"tibetan_in"` mode: bo -> zh-TW on fixture-c-bo-16k.pcm ---
        let boPath = URL(fileURLWithPath: fixtureDir).appendingPathComponent("fixture-c-bo-16k.pcm")
        let boPcm = try Data(contentsOf: boPath)
        var restEvents: [[String: Any]] = []
        client.onEvent = { ev in restEvents.append(ev) }

        XCTAssertTrue(client.configure(engine: .tibetanIn, pairs: [["source": "bo", "target": "zh-TW"]], apiKeyOverride: key))
        var boOff = 0
        while boOff < boPcm.count {
            let end = min(boOff + stepBytes, boPcm.count)
            client.acceptAudio(pcm16le: boPcm.subdata(in: boOff ..< end))
            boOff = end
        }
        client.flushPendingAudio()
        await client.waitForInFlightRestRequests()
        client.shutdown()

        XCTAssertGreaterThanOrEqual(restEvents.count, 2, "Full 25s Tibetan fixture should emit >=2 VAD-chunked translations")
        let combinedBo = restEvents.compactMap { $0["originalText"] as? String }.joined(separator: " ")
        let combinedZh = restEvents.compactMap { $0["text"] as? String }.joined(separator: " ")
        XCTAssertTrue(G2TwoToneCaptionRenderer.containsTibetan(combinedBo), "originalText must be Tibetan: \(combinedBo)")
        XCTAssertTrue(combinedZh.contains("丹增") || combinedZh.contains("台灣") || combinedZh.contains("臺灣") || combinedZh.contains("藏"), "zh-TW translation must match spoken Tibetan content: \(combinedZh)")
        XCTAssertTrue(restEvents.allSatisfy { ($0["provider"] as? String) == "gemini-tibetan-in" })
        XCTAssertTrue(restEvents.allSatisfy { ($0["sourceLanguage"] as? String) == "bo" })
        XCTAssertTrue(restEvents.allSatisfy { ($0["targetLanguage"] as? String) == "zh-TW" })
        XCTAssertTrue(restEvents.allSatisfy { ($0["isFinal"] as? Bool) == true })
        print("LIVE_FIRE_REST_BO_TO_ZH chunks=\(restEvents.count) bo=\(combinedBo) zh=\(combinedZh)")
    }
}
