@testable import MentraBluetoothSDK
import XCTest

final class LocalTranslationLocalesTests: XCTestCase {
    func testTraditionalChineseTagsResolveToZhTW() {
        for tag in ["zh-TW", "zh-HK", "zh-MO", "zh-Hant", "zh-Hant-TW"] {
            XCTAssertEqual(LocalTranslationLocales.speechLocaleIdentifier(for: tag), "zh-TW", tag)
        }
    }

    func testSimplifiedChineseTagsResolveToZhCN() {
        for tag in ["zh", "zh-CN", "zh-SG", "zh-Hans", "zh-Hans-CN"] {
            XCTAssertEqual(LocalTranslationLocales.speechLocaleIdentifier(for: tag), "zh-CN", tag)
        }
    }

    func testTraditionalAndSimplifiedStayDistinct() {
        XCTAssertNotEqual(
            LocalTranslationLocales.speechLocaleIdentifier(for: "zh-TW"),
            LocalTranslationLocales.speechLocaleIdentifier(for: "zh-CN")
        )
    }

    func testSpeechTableDefaults() {
        XCTAssertEqual(LocalTranslationLocales.speechLocaleIdentifier(for: "en"), "en-US")
        XCTAssertEqual(LocalTranslationLocales.speechLocaleIdentifier(for: "ja"), "ja-JP")
        XCTAssertEqual(LocalTranslationLocales.speechLocaleIdentifier(for: "pt"), "pt-BR")
        XCTAssertEqual(LocalTranslationLocales.speechLocaleIdentifier(for: "nb"), "nb-NO")
    }

    func testNorwegianPickerCodeMapsToAppleRecognizerId() {
        XCTAssertEqual(LocalTranslationLocales.speechLocaleIdentifier(for: "no"), "nb-NO")
    }

    func testUnknownTagsPassThrough() {
        XCTAssertEqual(LocalTranslationLocales.speechLocaleIdentifier(for: "sw"), "sw")
        XCTAssertEqual(LocalTranslationLocales.speechLocaleIdentifier(for: "en-GB"), "en-GB")
    }

    // MARK: - probeDecision (iOS availability → cloud fallback policy)

    func testProbeDecisionRejectsPreIOS18() {
        let decision = LocalTranslationLocales.probeDecision(
            isIOS18OrNewer: false,
            speechAuthorized: true,
            hasOnDeviceLane: true,
            translationStatus: "installed"
        )
        XCTAssertEqual(decision.available, false)
        XCTAssertEqual(decision.reason, "ios-version")
    }

    func testProbeDecisionRejectsDeniedSpeechAuthorization() {
        let decision = LocalTranslationLocales.probeDecision(
            isIOS18OrNewer: true,
            speechAuthorized: false,
            hasOnDeviceLane: true,
            translationStatus: "installed"
        )
        XCTAssertEqual(decision.available, false)
        XCTAssertEqual(decision.reason, "speech-denied")
    }

    func testProbeDecisionRejectsMissingOnDeviceLane() {
        let decision = LocalTranslationLocales.probeDecision(
            isIOS18OrNewer: true,
            speechAuthorized: true,
            hasOnDeviceLane: false,
            translationStatus: "installed"
        )
        XCTAssertEqual(decision.available, false)
        XCTAssertEqual(decision.reason, "no-on-device-recognizer")
    }

    func testProbeDecisionRejectsUnsupportedAndUnknownTranslation() {
        for status in ["unsupported", "unknown"] {
            let decision = LocalTranslationLocales.probeDecision(
                isIOS18OrNewer: true,
                speechAuthorized: true,
                hasOnDeviceLane: true,
                translationStatus: status
            )
            XCTAssertEqual(decision.available, false, status)
            XCTAssertEqual(decision.reason, "translation-unsupported", status)
        }
    }

    func testProbeDecisionMarksSupportedAsNeedsDownload() {
        // "supported" is available: the pipeline starts Apple Translation so
        // the system can download the models — not an immediate cloud hop.
        let decision = LocalTranslationLocales.probeDecision(
            isIOS18OrNewer: true,
            speechAuthorized: true,
            hasOnDeviceLane: true,
            translationStatus: "supported"
        )
        XCTAssertEqual(decision.available, true)
        XCTAssertEqual(decision.reason, "needs-download")
    }

    func testProbeDecisionMarksInstalledAsOk() {
        let decision = LocalTranslationLocales.probeDecision(
            isIOS18OrNewer: true,
            speechAuthorized: true,
            hasOnDeviceLane: true,
            translationStatus: "installed"
        )
        XCTAssertEqual(decision.available, true)
        XCTAssertEqual(decision.reason, "ok")
    }

    // MARK: - transcriptionProbeDecision (Contract A transcribe-only route)

    func testTranscriptionProbeDecisionRejectsDeniedSpeechAuthorization() {
        let verdict = LocalTranslationLocales.transcriptionProbeDecision(
            speechAuthorized: false,
            hasOnDeviceLane: true
        )
        XCTAssertFalse(verdict.available)
        XCTAssertEqual(verdict.reason, "speech-denied")
    }

    func testTranscriptionProbeDecisionRejectsMissingOnDeviceLane() {
        let verdict = LocalTranslationLocales.transcriptionProbeDecision(
            speechAuthorized: true,
            hasOnDeviceLane: false
        )
        XCTAssertFalse(verdict.available)
        XCTAssertEqual(verdict.reason, "no-on-device-recognizer")
    }

    func testTranscriptionProbeDecisionMarksCapableAsOk() {
        let verdict = LocalTranslationLocales.transcriptionProbeDecision(
            speechAuthorized: true,
            hasOnDeviceLane: true
        )
        XCTAssertTrue(verdict.available)
        XCTAssertEqual(verdict.reason, "ok")
    }

    // MARK: - candidateSourceLocales (EN ↔ zh-TW single-language coverage & target exclusion)

    func testSingleLanguageZhTWDeviceTargetingZhTWIncludesEnUSAndExcludesTarget() {
        for source in ["*", "auto"] {
            for target in ["zh-TW", "zh-Hant", "zh-HK"] {
                let candidates = LocalTranslationLocales.candidateSourceLocales(
                    pairs: [(source: source, target: target)],
                    preferredLanguages: ["zh-Hant-TW"]
                )
                XCTAssertEqual(candidates.map(\.speechId), ["en-US"], "\(source) -> \(target)")
            }
        }
    }

    func testSingleLanguageEnglishDeviceTargetingEnIncludesZhTWAndExcludesTarget() {
        for preferred in [["en-US"], ["en-GB"], ["en-AU"]] {
            for target in ["en", "en-US"] {
                let candidates = LocalTranslationLocales.candidateSourceLocales(
                    pairs: [(source: "*", target: target)],
                    preferredLanguages: preferred
                )
                XCTAssertEqual(candidates.map(\.speechId), ["zh-TW"], "\(preferred) -> \(target)")
            }
        }
    }

    func testBilingualDeviceExcludesTargetOwnLocaleFromLaneBudget() {
        let toZhTW = LocalTranslationLocales.candidateSourceLocales(
            pairs: [(source: "*", target: "zh-TW")],
            preferredLanguages: ["en-US", "zh-Hant-TW"]
        )
        XCTAssertEqual(toZhTW.map(\.speechId), ["en-US"])

        let toEn = LocalTranslationLocales.candidateSourceLocales(
            pairs: [(source: "*", target: "en")],
            preferredLanguages: ["en-US", "zh-Hant-TW"]
        )
        XCTAssertEqual(toEn.map(\.speechId), ["zh-TW"])
    }

    func testMultilingualDeviceReservesOppositeSlotWithinMaxLanesForEnZhTW() {
        let toZhTW = LocalTranslationLocales.candidateSourceLocales(
            pairs: [(source: "*", target: "zh-TW")],
            preferredLanguages: ["ja-JP", "fr-FR", "de-DE", "zh-Hant-TW"],
            maxLanes: 3
        )
        XCTAssertEqual(toZhTW.count, 3)
        XCTAssertEqual(toZhTW.map(\.speechId), ["ja-JP", "fr-FR", "en-US"])

        let toEn = LocalTranslationLocales.candidateSourceLocales(
            pairs: [(source: "*", target: "en")],
            preferredLanguages: ["en-US", "ja-JP", "ko-KR", "fr-FR"],
            maxLanes: 3
        )
        XCTAssertEqual(toEn.count, 3)
        XCTAssertEqual(toEn.map(\.speechId), ["ja-JP", "ko-KR", "zh-TW"])

        // When the opposite is already in preferredLanguages, all 3 slots stay filled without duplication.
        let alreadyHasEn = LocalTranslationLocales.candidateSourceLocales(
            pairs: [(source: "*", target: "zh-TW")],
            preferredLanguages: ["en-US", "ja-JP", "fr-FR", "de-DE"],
            maxLanes: 3
        )
        XCTAssertEqual(alreadyHasEn.map(\.speechId), ["en-US", "ja-JP", "fr-FR"])
    }

    func testEnTWLocaleStillIncludesGuaranteedEnUSForZhTWTarget() {
        let candidates = LocalTranslationLocales.candidateSourceLocales(
            pairs: [(source: "*", target: "zh-TW")],
            preferredLanguages: ["en-TW", "zh-Hant-TW"]
        )
        XCTAssertEqual(candidates.map(\.speechId), ["en-TW", "en-US"])
    }

    func testExplicitSourceAndDistinctChineseScriptsArePreserved() {
        let explicit = LocalTranslationLocales.candidateSourceLocales(
            pairs: [(source: "fr", target: "en")],
            preferredLanguages: ["en-US"]
        )
        XCTAssertEqual(explicit.map(\.speechId), ["fr-FR"])

        // Simplified and Traditional stay distinct; zh-CN device targeting zh-TW keeps zh-CN + en-US.
        XCTAssertFalse(LocalTranslationLocales.isSameLanguage("zh-CN", "zh-TW"))
        XCTAssertTrue(LocalTranslationLocales.isSameLanguage("zh-Hant-TW", "zh-TW"))
        XCTAssertTrue(LocalTranslationLocales.isSameLanguage("en-GB", "en"))

        let hansToHant = LocalTranslationLocales.candidateSourceLocales(
            pairs: [(source: "*", target: "zh-TW")],
            preferredLanguages: ["zh-Hans-CN"]
        )
        XCTAssertEqual(hansToHant.map(\.speechId), ["zh-CN", "en-US"])

        // Non-EN/zh-TW single-language device targeting its own language gets en-US instead of 0 lanes.
        let jaOnly = LocalTranslationLocales.candidateSourceLocales(
            pairs: [(source: "*", target: "ja")],
            preferredLanguages: ["ja-JP"]
        )
        XCTAssertEqual(jaOnly.map(\.speechId), ["en-US"])
    }

    // MARK: - UnavailableEmissionGate (secondary fallback suppression vs primary emission)

    func testSecondaryFallbackNeverEmitsLocalTranslationUnavailable() {
        var gate = LocalTranslationLocales.UnavailableEmissionGate(isSecondaryFallback: true)
        XCTAssertFalse(gate.shouldEmit())
        XCTAssertFalse(gate.shouldEmit())
        gate.markRecovered()
        XCTAssertFalse(gate.shouldEmit())
    }

    func testPrimaryLocalModeEmitsUnavailableOncePerEpisodeAndResetsOnRecovery() {
        var gate = LocalTranslationLocales.UnavailableEmissionGate(isSecondaryFallback: false)
        XCTAssertTrue(gate.shouldEmit())
        XCTAssertFalse(gate.shouldEmit())
        gate.markRecovered()
        XCTAssertTrue(gate.shouldEmit())
        XCTAssertFalse(gate.shouldEmit())
    }

    // MARK: - translationActivationRoute (DeviceManager auto-without-key & fallback routing)

    func testAutoWithoutGeminiKeyRoutesNonTibetanToAppleLocalPrimary() {
        XCTAssertEqual(
            LocalTranslationLocales.translationActivationRoute(
                engine: "auto",
                hasGeminiApiKey: false,
                targetIsTibetan: false
            ),
            .appleLocalPrimary
        )
        XCTAssertEqual(
            LocalTranslationLocales.translationActivationRoute(
                engine: "auto",
                hasGeminiApiKey: false,
                targetIsTibetan: true
            ),
            .unavailableGeminiNoKey
        )
        XCTAssertEqual(
            LocalTranslationLocales.translationActivationRoute(
                engine: "tibetan_in",
                hasGeminiApiKey: false,
                targetIsTibetan: false
            ),
            .unavailableGeminiNoKey
        )
        XCTAssertEqual(
            LocalTranslationLocales.translationActivationRoute(
                engine: "auto",
                hasGeminiApiKey: true,
                targetIsTibetan: false
            ),
            .geminiPrimary
        )
        XCTAssertEqual(
            LocalTranslationLocales.translationActivationRoute(
                engine: "local",
                hasGeminiApiKey: true,
                targetIsTibetan: false
            ),
            .appleLocalPrimary
        )
    }
}
