@testable import MentraBluetoothSDK
import XCTest

final class LocalTranslationPromotionTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func decide(
        now: TimeInterval,
        lastChangeAt: TimeInterval,
        utteranceStartAt: TimeInterval,
        textIsEmpty: Bool,
        stableMs: TimeInterval = 1.2,
        maxUtteranceMs: TimeInterval = 30
    ) -> LocalTranslationLocales.PartialPromotion {
        LocalTranslationLocales.partialPromotionDecision(
            now: t0.addingTimeInterval(now),
            lastChangeAt: lastChangeAt == -.infinity
                ? .distantPast
                : t0.addingTimeInterval(lastChangeAt),
            utteranceStartAt: utteranceStartAt == -.infinity
                ? .distantPast
                : t0.addingTimeInterval(utteranceStartAt),
            textIsEmpty: textIsEmpty,
            stableMs: stableMs,
            maxUtteranceMs: maxUtteranceMs
        )
    }

    // MARK: - Stable partial promotes

    func testStablePartialPromotes() {
        // Text last changed 1.3s ago, utterance 5s old -> promote.
        XCTAssertEqual(
            decide(now: 10, lastChangeAt: 8.7, utteranceStartAt: 5, textIsEmpty: false),
            .promote
        )
    }

    func testStillGrowingPartialDoesNotPromote() {
        // Text changed 0.3s ago -> still growing, keep listening.
        XCTAssertEqual(
            decide(now: 10, lastChangeAt: 9.7, utteranceStartAt: 5, textIsEmpty: false),
            .none
        )
    }

    func testEmptyTextNeverPromotes() {
        XCTAssertEqual(
            decide(now: 10, lastChangeAt: 0, utteranceStartAt: 0, textIsEmpty: true),
            .none
        )
    }

    func testNoChangeTimestampDoesNotPromote() {
        // Defensive: non-empty text without a change stamp must not
        // promote (distantPast would otherwise read as infinitely stale).
        XCTAssertEqual(
            decide(now: 10, lastChangeAt: -.infinity, utteranceStartAt: 5, textIsEmpty: false),
            .none
        )
    }

    // MARK: - Rollover

    func testExceedingMaxUtteranceRollsOver() {
        // Utterance 35s old, text still changing -> rollover anyway.
        XCTAssertEqual(
            decide(now: 40, lastChangeAt: 39.9, utteranceStartAt: 5, textIsEmpty: false),
            .rollover
        )
    }

    func testRolloverBeatsStablePromotion() {
        // Both conditions true -> rollover wins so the reason is accurate.
        XCTAssertEqual(
            decide(now: 40, lastChangeAt: 30, utteranceStartAt: 5, textIsEmpty: false),
            .rollover
        )
    }

    func testNoUtteranceStartDoesNotRollOver() {
        XCTAssertEqual(
            decide(now: 100, lastChangeAt: 50, utteranceStartAt: -.infinity, textIsEmpty: false),
            .promote
        )
    }

    // MARK: - Timer reset on text change

    func testTimerResetsWhenTextChanges() {
        // Same utterance, but the last change was recent -> no promote.
        XCTAssertEqual(
            decide(now: 10, lastChangeAt: 9.5, utteranceStartAt: 2, textIsEmpty: false),
            .none
        )
        // Once the change ages past the stable window it promotes.
        XCTAssertEqual(
            decide(now: 11, lastChangeAt: 9.5, utteranceStartAt: 2, textIsEmpty: false),
            .promote
        )
    }

    // MARK: - Boundaries

    func testBoundaryValues() {
        // Exactly at the stable boundary promotes.
        XCTAssertEqual(
            decide(now: 10, lastChangeAt: 8.8, utteranceStartAt: 5, textIsEmpty: false),
            .promote
        )
        // Exactly at the max-utterance boundary rolls over.
        XCTAssertEqual(
            decide(now: 35, lastChangeAt: 34.9, utteranceStartAt: 5, textIsEmpty: false),
            .rollover
        )
    }

    // MARK: - Teleprompter Transcription Anti-Stuck & Resync

    func testTranscriptionBreathPauseDoesNotTearDownRecognizer() {
        let stable = LocalTranslationLocales.transcriptionStablePromoteMs
        let maxU = LocalTranslationLocales.transcriptionMaxUtteranceMs
        XCTAssertGreaterThanOrEqual(stable, 4.0)
        XCTAssertGreaterThanOrEqual(maxU, 45.0)

        // 2.5s stage breath pause must NOT promote/tear down the recognizer!
        XCTAssertEqual(
            decide(now: 12.5, lastChangeAt: 10.0, utteranceStartAt: 5.0, textIsEmpty: false, stableMs: stable, maxUtteranceMs: maxU),
            .none
        )
        // 4.5s quiet pause promotes (with zero-gap rollover in pipeline).
        XCTAssertEqual(
            decide(now: 14.5, lastChangeAt: 10.0, utteranceStartAt: 5.0, textIsEmpty: false, stableMs: stable, maxUtteranceMs: maxU),
            .promote
        )
        // 48s continuous speaking rolls over cleanly before Apple's ~60s limit.
        XCTAssertEqual(
            decide(now: 53.0, lastChangeAt: 52.8, utteranceStartAt: 5.0, textIsEmpty: false, stableMs: stable, maxUtteranceMs: maxU),
            .rollover
        )
    }

    func testTranscriptionUnlimitedRetryBackoffCappedAt3Point5Seconds() {
        XCTAssertEqual(LocalTranslationLocales.transcriptionRetryDelay(attempt: 1), 0.5, accuracy: 0.001)
        XCTAssertEqual(LocalTranslationLocales.transcriptionRetryDelay(attempt: 2), 1.0, accuracy: 0.001)
        XCTAssertEqual(LocalTranslationLocales.transcriptionRetryDelay(attempt: 3), 2.0, accuracy: 0.001)
        XCTAssertEqual(LocalTranslationLocales.transcriptionRetryDelay(attempt: 4), 3.5, accuracy: 0.001)
        // Never overflows or stops retrying even after 50 consecutive transient errors.
        XCTAssertEqual(LocalTranslationLocales.transcriptionRetryDelay(attempt: 10), 3.5, accuracy: 0.001)
        XCTAssertEqual(LocalTranslationLocales.transcriptionRetryDelay(attempt: 50), 3.5, accuracy: 0.001)
    }

    func testSpeechStallWatchdogTriggersOnlyOnSustainedVoicedSpeechWithZeroCallbacks() {
        var wd = LocalTranslationLocales.SpeechStallWatchdog()
        wd.markStarted(at: t0)

        // 1. 60 seconds of quiet room noise (RMS 40 < 320) must NEVER trigger recycle.
        for sec in 1 ... 60 {
            XCTAssertFalse(wd.noteAudioRms(rms: 40, durationSec: 1.0, now: t0.addingTimeInterval(Double(sec))))
        }
        XCTAssertEqual(wd.voicedAccumulatedSeconds, 0, accuracy: 0.001)

        // 2. Healthy speech with periodic callbacks resets accumulator and NEVER triggers.
        var t: TimeInterval = 60
        for _ in 0 ..< 5 {
            for _ in 0 ..< 5 {
                t += 1.0
                XCTAssertFalse(wd.noteAudioRms(rms: 1800, durationSec: 1.0, now: t0.addingTimeInterval(t)))
            }
            wd.noteRecognizerCallback(at: t0.addingTimeInterval(t))
            XCTAssertEqual(wd.voicedAccumulatedSeconds, 0, accuracy: 0.001)
        }

        // 3. Wedged recognizer: 7s voiced PCM -> not yet; 8th second -> triggers recycle!
        for _ in 0 ..< 7 {
            t += 1.0
            XCTAssertFalse(wd.noteAudioRms(rms: 1800, durationSec: 1.0, now: t0.addingTimeInterval(t)))
        }
        t += 1.0
        XCTAssertTrue(wd.noteAudioRms(rms: 1800, durationSec: 1.0, now: t0.addingTimeInterval(t)), "8s of voiced speech with 0 callbacks must recycle lane")
        XCTAssertEqual(wd.voicedAccumulatedSeconds, 0, accuracy: 0.001)

        // 4. Real 16 kHz PCM frame test: 80 x 100ms voiced PCM buffers trigger cleanly after cooldown.
        var voicedSamples = [Int16](repeating: 0, count: 1600)
        for i in 0 ..< voicedSamples.count { voicedSamples[i] = (i % 2 == 0) ? 2000 : -2000 }
        let voicedData = voicedSamples.withUnsafeBytes { Data($0) }

        var triggered = false
        for i in 1 ... 85 {
            t += 0.1
            if wd.noteAudioFrame(pcm16le: voicedData, now: t0.addingTimeInterval(t)) {
                triggered = true
                XCTAssertGreaterThanOrEqual(i, 80)
                break
            }
        }
        XCTAssertTrue(triggered, "8s of 16 kHz voiced PCM with 0 callbacks must trigger stall watchdog")
    }

    @MainActor
    func testResetSpeechRecognitionLocaleMatchingAndDeviceManagerBridge() {
        XCTAssertTrue(LocalTranslationLocales.matchesResetLocale(laneLocale: "en-US", requestedLocale: nil))
        XCTAssertTrue(LocalTranslationLocales.matchesResetLocale(laneLocale: "zh-TW", requestedLocale: ""))
        XCTAssertTrue(LocalTranslationLocales.matchesResetLocale(laneLocale: "zh-TW", requestedLocale: "auto"))
        XCTAssertTrue(LocalTranslationLocales.matchesResetLocale(laneLocale: "en-US", requestedLocale: "*"))
        XCTAssertTrue(LocalTranslationLocales.matchesResetLocale(laneLocale: "en-US", requestedLocale: "en"))
        XCTAssertTrue(LocalTranslationLocales.matchesResetLocale(laneLocale: "en-US", requestedLocale: "en_US"))
        XCTAssertTrue(LocalTranslationLocales.matchesResetLocale(laneLocale: "zh-TW", requestedLocale: "zh-Hant"))
        XCTAssertFalse(LocalTranslationLocales.matchesResetLocale(laneLocale: "zh-TW", requestedLocale: "zh-CN"))
        XCTAssertFalse(LocalTranslationLocales.matchesResetLocale(laneLocale: "zh-TW", requestedLocale: "en-US"))

        let mgr = DeviceManager.shared
        let before = mgr.speechRecognitionResetCount
        mgr.resetSpeechRecognition(locale: "en-US")
        mgr.resetSpeechRecognition(locale: nil)
        XCTAssertEqual(mgr.speechRecognitionResetCount, before + 2)
    }

    func testTranscriptionCallbackGateDropsStaleGenerationAndOutOfOrderSequences() {
        var gate = LocalTranslationLocales.TranscriptionCallbackGate()
        let gen1 = gate.advanceGeneration()
        XCTAssertEqual(gen1, 1)

        // Monotonic callbacks within gen1 are accepted.
        XCTAssertTrue(gate.accept(generation: gen1, seq: 1))
        XCTAssertTrue(gate.accept(generation: gen1, seq: 2))
        XCTAssertTrue(gate.accept(generation: gen1, seq: 5))

        // Out-of-order / duplicate callbacks within gen1 are dropped!
        XCTAssertFalse(gate.accept(generation: gen1, seq: 5))
        XCTAssertFalse(gate.accept(generation: gen1, seq: 3))
        XCTAssertFalse(gate.accept(generation: gen1, seq: 1))

        // Rollover / resetRecognition bumps generation; ANY late callback from gen1 is rejected!
        let gen2 = gate.advanceGeneration()
        XCTAssertEqual(gen2, 2)
        XCTAssertFalse(gate.accept(generation: gen1, seq: 6))
        XCTAssertFalse(gate.accept(generation: gen1, seq: 999))

        // Fresh gen2 starts cleanly from seq 1.
        XCTAssertTrue(gate.accept(generation: gen2, seq: 1))
        XCTAssertFalse(gate.accept(generation: gen2, seq: 1))
        XCTAssertTrue(gate.accept(generation: gen2, seq: 2))
    }

    func testTranscriptionTextGuardBlocksRegressiveFlickerAndTruncatedFinals() {
        var guardState = LocalTranslationLocales.TranscriptionTextGuard()

        // 1. Growing partials are emitted and recorded.
        let p1 = guardState.evaluate(text: "哈囉，我是測試讀者", alternatives: ["哈囉，我是測試讀者"], isFinal: false)
        XCTAssertTrue(p1.shouldEmit)
        XCTAssertEqual(p1.text, "哈囉，我是測試讀者")

        // 2. Comparable-length homophone revision (e.g. 9 chars -> 9 chars) is accepted cleanly.
        let p2 = guardState.evaluate(text: "哈囉，我是測試讀者，這是一個藏文名字", alternatives: ["哈囉，我是測試讀者，這是一個藏文名字"], isFinal: false)
        XCTAssertTrue(p2.shouldEmit)
        XCTAssertEqual(guardState.longestText.count, 18)

        let pHomophone = guardState.evaluate(text: "哈囉，我是丹真央措，這是一個藏文名字", alternatives: ["哈囉，我是丹真央措，這是一個藏文名字"], isFinal: false)
        XCTAssertTrue(pHomophone.shouldEmit)

        // 3. Severe transient shrinkage flicker (18 chars -> 5 chars) is DROPPED so highlight never jumps back!
        let pShrink = guardState.evaluate(text: "哈囉，我是", alternatives: ["哈囉，我是"], isFinal: false)
        XCTAssertFalse(pShrink.shouldEmit, "Drastic partial shrinkage must be dropped")
        XCTAssertEqual(guardState.longestText.count, 18, "longestText must stay preserved")

        // 4. Empty partial is DROPPED.
        let pEmpty = guardState.evaluate(text: "", alternatives: [], isFinal: false)
        XCTAssertFalse(pEmpty.shouldEmit)

        // 5. Truncated Apple `isFinal: true` (e.g. 2 chars after 18 chars) preserves the fuller utterance!
        let fTrunc = guardState.evaluate(text: "名字", alternatives: ["名字"], isFinal: true)
        XCTAssertTrue(fTrunc.shouldEmit)
        XCTAssertEqual(fTrunc.text, "哈囉，我是丹真央措，這是一個藏文名字")
        XCTAssertTrue(fTrunc.alternatives.contains("名字"))
        // Guard resets cleanly for the next utterance after a final.
        XCTAssertTrue(guardState.longestText.isEmpty)

        // 6. Normal full final emits cleanly and resets.
        _ = guardState.evaluate(text: "今天我想分享", alternatives: ["今天我想分享"], isFinal: false)
        let fFull = guardState.evaluate(text: "今天我想分享關懷設計", alternatives: ["今天我想分享關懷設計"], isFinal: true)
        XCTAssertTrue(fFull.shouldEmit)
        XCTAssertEqual(fFull.text, "今天我想分享關懷設計")
        XCTAssertNil(fFull.priorFinalText)
        XCTAssertTrue(guardState.longestText.isEmpty)
    }

    func testTranscriptionTextGuardAcceptsPostPauseResetWithoutDroppingZhTwOrEnUsAndKeepsWatchdogArmedOnFlicker() {
        // 1. zh-TW 90-char cumulative utterance -> breath pause -> Apple resets formattedString to 12-char new phrase.
        var zhGuard = LocalTranslationLocales.TranscriptionTextGuard()
        let longZh = String(repeating: "合成測試語音資料", count: 14)
        XCTAssertGreaterThanOrEqual(longZh.count, 90)
        let dLongZh = zhGuard.evaluate(text: longZh, alternatives: [longZh], isFinal: false)
        XCTAssertTrue(dLongZh.shouldEmit)
        XCTAssertNil(dLongZh.priorFinalText)

        let freshZh = "這是一段合成語音測試文字"
        XCTAssertEqual(freshZh.count, 12)
        let dResetZh = zhGuard.evaluate(text: freshZh, alternatives: [freshZh], isFinal: false)
        XCTAssertTrue(dResetZh.shouldEmit, "Fresh 12-char zh-TW phrase after 90-char utterance must be accepted immediately")
        XCTAssertEqual(dResetZh.text, freshZh)
        XCTAssertEqual(dResetZh.priorFinalText, longZh, "Prior 90-char un-finalized utterance must be flushed as final")
        XCTAssertEqual(zhGuard.longestText, freshZh, "longestText must reset to the new phrase")

        // Subsequent growth on the new phrase emits with 0 drops.
        let growZh = freshZh + "繼續增加合成測試資料"
        let dGrowZh = zhGuard.evaluate(text: growZh, alternatives: [growZh], isFinal: false)
        XCTAssertTrue(dGrowZh.shouldEmit)
        XCTAssertNil(dGrowZh.priorFinalText)
        XCTAssertEqual(zhGuard.longestText, growZh)

        // Shared leading word divergence ("今天這裡..." -> "今天我想...") is also recognized as a fresh phrase.
        var sharedWordGuard = LocalTranslationLocales.TranscriptionTextGuard()
        let prevToday = "今天合成文字資料正在測試第一段辨識內容以及後續的重新開始流程"
        _ = sharedWordGuard.evaluate(text: prevToday, alternatives: [prevToday], isFinal: false)
        let nextToday = "今天另一段新的測試文字"
        let dShared = sharedWordGuard.evaluate(text: nextToday, alternatives: [nextToday], isFinal: false)
        XCTAssertTrue(dShared.shouldEmit)
        XCTAssertEqual(dShared.priorFinalText, prevToday)
        XCTAssertEqual(sharedWordGuard.longestText, nextToday)

        // 2. en-US 90+ char utterance -> breath pause -> Apple resets formattedString to 12-char new sentence.
        var enGuard = LocalTranslationLocales.TranscriptionTextGuard()
        let longEn = "Synthetic test input contains a sufficiently long sequence of words to exercise recognition resets and prefix flicker suppression"
        XCTAssertGreaterThanOrEqual(longEn.count, 90)
        let dLongEn = enGuard.evaluate(text: longEn, alternatives: [longEn], isFinal: false)
        XCTAssertTrue(dLongEn.shouldEmit)

        let freshEn = "Yesterday we"
        XCTAssertEqual(freshEn.count, 12)
        let dResetEn = enGuard.evaluate(text: freshEn, alternatives: [freshEn], isFinal: false)
        XCTAssertTrue(dResetEn.shouldEmit, "Fresh 12-char en-US phrase after 90-char utterance must be accepted immediately")
        XCTAssertEqual(dResetEn.text, freshEn)
        XCTAssertEqual(dResetEn.priorFinalText, longEn)
        XCTAssertEqual(enGuard.longestText, freshEn)

        // True en-US leading-prefix flicker is STILL dropped, and watchdog stays armed when only dropped callbacks arrive.
        var enFlickerGuard = LocalTranslationLocales.TranscriptionTextGuard()
        var wd = LocalTranslationLocales.SpeechStallWatchdog()
        wd.markStarted(at: t0)
        _ = enFlickerGuard.evaluate(text: longEn, alternatives: [longEn], isFinal: false)
        wd.noteRecognizerCallback(at: t0)

        var triggered = false
        for sec in 1 ... 8 {
            let ts = t0.addingTimeInterval(Double(sec))
            // Simulate repeated same-prefix flicker callback while speaker keeps talking.
            let flicker = enFlickerGuard.evaluate(text: "Synthetic test", alternatives: ["Synthetic test"], isFinal: false)
            XCTAssertFalse(flicker.shouldEmit, "Same-prefix flicker must still be dropped")
            if flicker.shouldEmit {
                wd.noteRecognizerCallback(at: ts)
            }
            if wd.noteAudioRms(rms: 1800, durationSec: 1.0, now: ts) {
                triggered = true
            }
        }
        XCTAssertTrue(triggered, "Dropped flicker callbacks must NOT reset stallWatchdog; 8s voiced speech must still recycle")
    }
}
