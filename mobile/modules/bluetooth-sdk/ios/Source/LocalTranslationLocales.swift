import Foundation

/**
 * Wire-tag → Apple speech-locale mapping for the on-device translation
 * pipeline. UIKit-free so it is unit-testable and usable from any target.
 *
 * Resolution order (Easy2Say LanguageCatalog rules):
 * 1. Chinese wire tags map by script: zh-TW/zh-HK/zh-MO/zh-Hant* → zh-TW;
 *    zh-CN/zh-SG/zh-Hans* and bare zh → zh-CN (the platform registry
 *    canonicalizes bare zh to zh-CN).
 * 2. The Easy2Say speech table (bare language codes → regional defaults).
 *    The picker code "no" maps to "nb-NO", Apple's recognizer id for
 *    Norwegian Bokmål — the table itself only carries "nb".
 * 3. Anything else passes through unchanged.
 */
enum LocalTranslationLocales {
    static func speechLocaleIdentifier(for tag: String) -> String {
        switch chineseScript(tag) {
        case "hant": return "zh-TW"
        case "hans": return "zh-CN"
        default: break
        }
        switch tag {
        case "en": return "en-US"
        case "zh-Hans": return "zh-CN"
        case "zh-Hant": return "zh-TW"
        case "nan": return "nan-TW"
        case "yue": return "yue-CN"
        case "es": return "es-ES"
        case "de": return "de-DE"
        case "ja": return "ja-JP"
        case "fr": return "fr-FR"
        case "it": return "it-IT"
        case "ko": return "ko-KR"
        case "ar": return "ar-SA"
        case "pt": return "pt-BR"
        case "ca": return "ca-ES"
        case "cs": return "cs-CZ"
        case "da": return "da-DK"
        case "fi": return "fi-FI"
        case "el": return "el-GR"
        case "he": return "he-IL"
        case "hi": return "hi-IN"
        case "hr": return "hr-HR"
        case "hu": return "hu-HU"
        case "id": return "id-ID"
        case "ms": return "ms-MY"
        case "nb", "no": return "nb-NO"
        case "nl": return "nl-NL"
        case "pl": return "pl-PL"
        case "ro": return "ro-RO"
        case "ru": return "ru-RU"
        case "sk": return "sk-SK"
        case "sv": return "sv-SE"
        case "th": return "th-TH"
        case "tr": return "tr-TR"
        case "uk": return "uk-UA"
        case "vi": return "vi-VN"
        default: return tag
        }
    }

    /// "hant" / "hans" / nil — mirrors the miniapp's chineseScript helper:
    /// explicit Hant/Hans subtags or Traditional-script regions (TW/HK/MO)
    /// are Traditional; bare zh defaults to Simplified (zh-CN canonical).
    static func chineseScript(_ tag: String) -> String? {
        let subtags = tag.lowercased().split(separator: "-").map(String.init)
        guard subtags.first == "zh" else { return nil }
        let traditionalMarkers: Set<String> = ["hant", "tw", "hk", "mo"]
        return subtags.dropFirst().contains(where: { traditionalMarkers.contains($0) }) ? "hant" : "hans"
    }

    /**
     * Availability verdict for the on-device translation hop, evaluated by
     * `LocalTranslationPipeline.probe(pairs:)`. Pure and Foundation-only so
     * `swift test` locks the policy on macOS.
     *
     * `translationStatus` is the aggregate LanguageAvailability verdict for
     * the requested pairs: "installed" | "supported" | "unsupported" |
     * "unknown". "supported" means the pair is offered but its models are not
     * downloaded — available, but the pipeline must start Apple Translation
     * so the system can fetch them; it is not an immediate cloud hop.
     */
    static func probeDecision(
        isIOS18OrNewer: Bool,
        speechAuthorized: Bool,
        hasOnDeviceLane: Bool,
        translationStatus: String
    ) -> (available: Bool, reason: String) {
        guard isIOS18OrNewer else { return (false, "ios-version") }
        guard speechAuthorized else { return (false, "speech-denied") }
        guard hasOnDeviceLane else { return (false, "no-on-device-recognizer") }
        switch translationStatus {
        case "installed": return (true, "ok")
        case "supported": return (true, "needs-download")
        default: return (false, "translation-unsupported")
        }
    }

    /**
     * Engine-aware pre-probe for Gemini Live / Tibetan-In modes.
     * Returns a non-nil verdict when Gemini short-circuits Apple `LanguageAvailability`
     * (e.g. `"bo-IN"` or `"tibetan_in"` where Apple returns `"unsupported"`), or `nil`
     * when the caller should fall through to Apple `LocalTranslationPipeline.probe(pairs:)`.
     * Pure and Foundation-only so `swift test` locks the policy on macOS.
     */
    static func geminiProbeDecision(
        engine: String?,
        hasGeminiApiKey: Bool,
        isOnline: Bool = true,
        pairs: [[String: String]]
    ) -> (available: Bool, reason: String)? {
        let mode = TranslationEngineMode(wireValue: engine)
        let firstTarget = pairs.compactMap { pair -> String? in
            let trimmed = pair["target"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }.first
        let hasTarget = firstTarget != nil
        let targetIsTibetan = firstTarget.map(GeminiTranslationConfig.isTibetanLanguage) ?? false

        switch mode {
        case .local:
            return nil
        case .auto:
            if targetIsTibetan {
                guard hasGeminiApiKey else { return (false, "gemini-no-key") }
                guard isOnline else { return (false, "gemini-offline") }
                return (true, "gemini-live")
            }
            guard hasGeminiApiKey, hasTarget else { return nil }
            return (true, "gemini-live")
        case .tibetanIn:
            guard hasTarget else { return (false, "no-target") }
            guard hasGeminiApiKey else { return (false, "gemini-no-key") }
            guard isOnline else { return (false, "gemini-offline") }
            return (true, "gemini-live")
        }
    }

    /// What a speech-lane recognition-task error means for the lane.
    /// Ported from Easy2Say's
    /// LiveTranscriptionSession.LegacyRecognitionErrorDisposition.
    enum LaneErrorDisposition: Equatable {
        case ignore
        case restartImmediately
        case retryWithBackoff
        case stopAndSurface
    }

    /**
     * Decides what to do about a lane's recognition-task error.
     *
     * `message` is the error's localized description. Code 203 is a bucket
     * Apple uses for unrelated failures — the transient "Retry"/"Corrupt"
     * faults that a restart clears, and the server quota rejection that no
     * amount of retrying clears — so only the quota text earns a hard stop.
     * Pure and Foundation-only so `swift test` locks the table on macOS.
     */
    static func laneErrorDisposition(
        domain: String,
        code: Int,
        message: String = ""
    ) -> LaneErrorDisposition {
        guard domain == "kAFAssistantErrorDomain" else {
            return .retryWithBackoff
        }

        if message.range(of: "quota", options: .caseInsensitive) != nil {
            return .stopAndSurface
        }

        switch code {
        case 216, 301:
            return .ignore
        case 1110:
            return .restartImmediately
        default:
            return .retryWithBackoff
        }
    }

    /**
     * Availability verdict for the transcribe-only Apple Speech route
     * (Contract A), evaluated by `LocalTranslationPipeline.probeTranscription`.
     * No iOS-18 or Translation-availability gate — the lanes only need speech
     * authorization and an on-device recognizer for the locale. Pure and
     * Foundation-only so `swift test` locks the policy on macOS.
     */
    static func transcriptionProbeDecision(
        speechAuthorized: Bool,
        hasOnDeviceLane: Bool
    ) -> (available: Bool, reason: String) {
        guard speechAuthorized else { return (false, "speech-denied") }
        guard hasOnDeviceLane else { return (false, "no-on-device-recognizer") }
        return (true, "ok")
    }

    /**
     * Partial-result lane arbitration. Apple only populates
     * `SFTranscriptionSegment.confidence` on FINAL results — it is 0 on
     * partials — so partials pick the lane with the longest transcript,
     * tie-broken by the most recent result. Finals still use confidence.
     *
     * `preferredLaneIndex` makes partials sticky: raw length is
     * script-biased (a wrong-script lane's phonetic gibberish out-grows
     * the real transcript), so once a lane has won a FINAL arbitration
     * its partials keep winning while non-empty. A nil or empty
     * preferred lane falls back to longest+recency. Pure and
     * Foundation-only so `swift test` locks the policy on macOS.
     */
    static func bestPartialLaneIndex(
        _ lanes: [(textCount: Int, resultAt: Date)],
        preferredLaneIndex: Int? = nil
    ) -> Int? {
        if let preferred = preferredLaneIndex,
           lanes.indices.contains(preferred),
           lanes[preferred].textCount > 0 {
            return preferred
        }
        return lanes.indices.max { a, b in
            lanes[a].textCount != lanes[b].textCount
                ? lanes[a].textCount < lanes[b].textCount
                : lanes[a].resultAt < lanes[b].resultAt
        }
    }

    /// Outcome of the stable-partial promotion check: should this lane's
    /// request be endAudio'd now?
    enum PartialPromotion {
        /// Keep listening - text is still changing or nothing heard yet.
        case none
        /// Partial unchanged for the stable window - promote to final.
        case promote
        /// Utterance exceeded the hard cap - force a rollover even though
        /// the text is still changing.
        case rollover
    }

    /**
     * Utterance-promotion policy for locales that never emit isFinal
     * (zh-TW among them): a partial whose text has been stable for
     * `stableMs` is promoted; any utterance older than `maxUtteranceMs`
     * rolls over regardless. Rollover wins over promote - a runaway
     * utterance must end even if the text just changed. `.distantPast`
     * timestamps mean "never happened". Pure and Foundation-only so
     * `swift test` locks the policy on macOS.
     */
    static func partialPromotionDecision(
        now: Date,
        lastChangeAt: Date,
        utteranceStartAt: Date,
        textIsEmpty: Bool,
        stableMs: TimeInterval = 1.2,
        maxUtteranceMs: TimeInterval = 30
    ) -> PartialPromotion {
        guard !textIsEmpty else { return .none }
        if utteranceStartAt != .distantPast,
           now.timeIntervalSince(utteranceStartAt) >= maxUtteranceMs {
            return .rollover
        }
        guard lastChangeAt != .distantPast else { return .none }
        return now.timeIntervalSince(lastChangeAt) >= stableMs ? .promote : .none
    }

    // MARK: - Teleprompter Transcription Anti-Stuck & Resync Policies

    /// Calm promotion & rollover windows for `.transcription` mode (teleprompter voice-follow):
    /// avoids tearing down `SFSpeechRecognitionTask` during 1.2–3.0s stage breath pauses while
    /// keeping utterances safely under Apple's ~60s on-device recognition cap.
    static let transcriptionStablePromoteMs: TimeInterval = 4.5
    static let transcriptionMaxUtteranceMs: TimeInterval = 48.0
    static let transcriptionMaxRetryBackoffSec: TimeInterval = 3.5

    /// Indefinite capped exponential backoff for `.transcription` mode so transient Apple
    /// Speech errors can NEVER permanently kill voice-follow mid-talk (`0.5, 1.0, 2.0, 3.5, ...`).
    static func transcriptionRetryDelay(attempt: Int) -> TimeInterval {
        let clampedAttempt = max(1, attempt)
        let exp = min(clampedAttempt - 1, 10)
        return min(0.5 * pow(2.0, Double(exp)), transcriptionMaxRetryBackoffSec)
    }

    /// True if `laneLocale` should be recycled for `resetSpeechRecognition(locale:)`.
    /// `nil`, empty, `"auto"`, or `"*"` matches every active lane.
    static func matchesResetLocale(laneLocale: String, requestedLocale: String?) -> Bool {
        let raw = (requestedLocale ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
        if raw.isEmpty || raw.lowercased() == "auto" || raw == "*" {
            return true
        }
        let laneNorm = speechLocaleIdentifier(for: laneLocale.replacingOccurrences(of: "_", with: "-")).lowercased()
        let reqNorm = speechLocaleIdentifier(for: raw).lowercased()
        if laneNorm == reqNorm {
            return true
        }
        if let laneScript = chineseScript(laneNorm), let reqScript = chineseScript(reqNorm) {
            return laneScript == reqScript
        }
        let lanePrimary = laneNorm.split(separator: "-").first
        let reqPrimary = reqNorm.split(separator: "-").first
        return lanePrimary != nil && lanePrimary == reqPrimary
    }

    /// Active-speech stall watchdog for `.transcription` mode: accumulates duration of voiced
    /// 16 kHz PCM frames (RMS >= `voicedRmsThreshold`) received with ZERO recognizer callbacks.
    /// Silence never triggers false recycles; once voiced speech reaches `stallThresholdSeconds`
    /// (default 8.0s) with no callbacks, triggers a clean lane recycle (rate-limited by cooldown).
    struct SpeechStallWatchdog: Equatable {
        let voicedRmsThreshold: Double
        let stallThresholdSeconds: TimeInterval
        let minCooldownSeconds: TimeInterval

        private(set) var voicedAccumulatedSeconds: TimeInterval = 0
        private(set) var lastRecycleAt: Date = .distantPast
        private(set) var lastResultAt: Date = .distantPast

        init(
            voicedRmsThreshold: Double = 320.0,
            stallThresholdSeconds: TimeInterval = 8.0,
            minCooldownSeconds: TimeInterval = 8.0
        ) {
            self.voicedRmsThreshold = voicedRmsThreshold
            self.stallThresholdSeconds = stallThresholdSeconds
            self.minCooldownSeconds = minCooldownSeconds
        }

        mutating func markStarted(at now: Date) {
            voicedAccumulatedSeconds = 0
            lastRecycleAt = now
            lastResultAt = now
        }

        mutating func noteRecognizerCallback(at now: Date) {
            voicedAccumulatedSeconds = 0
            lastResultAt = now
        }

        mutating func noteAudioFrame(pcm16le data: Data, sampleRate: Double = 16_000, now: Date) -> Bool {
            let samples = data.count / 2
            guard samples > 0, sampleRate > 0 else { return false }
            let durationSec = Double(samples) / sampleRate
            let rms = TibetanAudioVadChunker.computeRms(data)
            return noteAudioRms(rms: rms, durationSec: durationSec, now: now)
        }

        mutating func noteAudioRms(rms: Double, durationSec: TimeInterval, now: Date) -> Bool {
            guard durationSec > 0 else { return false }
            if rms >= voicedRmsThreshold {
                voicedAccumulatedSeconds += durationSec
            }
            guard voicedAccumulatedSeconds >= stallThresholdSeconds else {
                return false
            }
            if lastRecycleAt != .distantPast,
               now.timeIntervalSince(lastRecycleAt) < minCooldownSeconds {
                return false
            }
            voicedAccumulatedSeconds = 0
            lastRecycleAt = now
            return true
        }
    }

    /// Strict monotonic callback gate for a single speech-recognition lane:
    /// rejects callbacks stamped with any superseded `generation` (e.g. cancelled or rolled-over
    /// `SFSpeechRecognitionTask` firing a late XPC reply) AND rejects out-of-order `seq` numbers
    /// within the current generation so older callbacks can never overtake newer ones.
    struct TranscriptionCallbackGate: Equatable {
        private(set) var currentGeneration: Int = 0
        private(set) var lastAcceptedSeq: UInt64 = 0

        mutating func advanceGeneration() -> Int {
            currentGeneration &+= 1
            lastAcceptedSeq = 0
            return currentGeneration
        }

        mutating func accept(generation: Int, seq: UInt64) -> Bool {
            guard generation == currentGeneration else { return false }
            guard seq > lastAcceptedSeq else { return false }
            lastAcceptedSeq = seq
            return true
        }
    }

    /// Anti-regression guard for `.transcription` mode (teleprompter voice-follow):
    /// Apple's on-device `zh-TW` / `en-US` `SFSpeechRecognizer` can briefly flicker to a truncated
    /// leading prefix of the current utterance, OR reset `formattedString` mid-session after a
    /// breath pause / sliding window shift to a brand-new phrase with `isFinal: false`, OR emit
    /// an empty/truncated `isFinal: true` on `endAudio`.
    /// - Allows normal forward growth and in-place homophone revisions of comparable length.
    /// - Drops severe transient shrinkage ONLY when it shares the same leading prefix as
    ///   `longestText` (true same-utterance flicker) so downstream highlight never jumps back.
    /// - Immediately accepts fresh post-pause resets / sliding-window phrases (different leading
    ///   prefix): flushes prior `longestText` via `priorFinalText` and resets `longestText` to
    ///   the new phrase with ZERO dropped partials and ZERO 4.5s blind blackouts.
    /// - Preserves the fuller utterance if `isFinal: true` delivers empty/severely truncated text.
    struct TranscriptionTextGuard: Equatable {
        private(set) var longestText: String = ""
        private(set) var longestAlternatives: [String] = []

        mutating func reset() {
            longestText = ""
            longestAlternatives = []
        }

        struct Decision: Equatable {
            let shouldEmit: Bool
            let text: String
            let alternatives: [String]
            let priorFinalText: String?
            let priorFinalAlternatives: [String]

            init(
                shouldEmit: Bool,
                text: String,
                alternatives: [String],
                priorFinalText: String? = nil,
                priorFinalAlternatives: [String] = []
            ) {
                self.shouldEmit = shouldEmit
                self.text = text
                self.alternatives = alternatives
                self.priorFinalText = priorFinalText
                self.priorFinalAlternatives = priorFinalAlternatives
            }
        }

        private static func normalizedChars(_ s: String) -> [Character] {
            s.lowercased().filter { $0.isLetter || $0.isNumber }
        }

        /// Returns true ONLY when `candidate` is a truncated leading prefix of `previous`
        /// (same-utterance transient flicker), NOT a fresh post-pause sentence or sliding suffix.
        static func isLeadingPrefixFlicker(previous: String, candidate: String) -> Bool {
            let prevChars = normalizedChars(previous)
            let candChars = normalizedChars(candidate)
            guard !candChars.isEmpty, !prevChars.isEmpty else { return true }
            let compareLen = min(candChars.count, prevChars.count)
            if candChars.count <= 3 {
                return prevChars.starts(with: candChars)
            }
            var matches = 0
            for i in 0 ..< compareLen where prevChars[i] == candChars[i] {
                matches += 1
            }
            return Double(matches) / Double(compareLen) >= 0.80
        }

        mutating func evaluate(
            text: String,
            alternatives: [String],
            isFinal: Bool
        ) -> Decision {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let prevCount = longestText.count
            let newCount = trimmed.count

            if isFinal {
                // If Apple's final came back empty or drastically truncated compared to what this
                // utterance already recognized, preserve the fuller text (keeping the raw final as
                // a fallback alternative if non-empty).
                if prevCount >= 4 && (newCount == 0 || (Double(newCount) < Double(prevCount) * 0.65 && newCount + 2 < prevCount)) {
                    var mergedAlts = longestAlternatives.isEmpty ? [longestText] : longestAlternatives
                    if !trimmed.isEmpty && !mergedAlts.contains(trimmed) {
                        mergedAlts.append(trimmed)
                    }
                    let preserved = longestText
                    reset()
                    return Decision(shouldEmit: true, text: preserved, alternatives: mergedAlts)
                }
                let finalAlts = alternatives.isEmpty ? (trimmed.isEmpty ? [] : [trimmed]) : alternatives
                reset()
                return Decision(shouldEmit: !trimmed.isEmpty, text: trimmed, alternatives: finalAlts)
            }

            guard !trimmed.isEmpty else {
                return Decision(shouldEmit: false, text: longestText, alternatives: longestAlternatives)
            }

            let outAlts = alternatives.isEmpty ? [trimmed] : alternatives

            // When a partial shrinks sharply (<75% of longestText and >=3 chars shorter):
            // - Same leading prefix => transient same-utterance flicker => drop it.
            // - Different leading prefix => Apple Speech reset `formattedString` after a breath
            //   pause or shifted to a brand-new phrase => flush prior `longestText` as final,
            //   reset `longestText` to the new phrase, and emit immediately!
            if prevCount >= 6 && newCount + 2 < prevCount && Double(newCount) < Double(prevCount) * 0.75 {
                if Self.isLeadingPrefixFlicker(previous: longestText, candidate: trimmed) {
                    return Decision(shouldEmit: false, text: longestText, alternatives: longestAlternatives)
                }
                let priorText = longestText
                let priorAlts = longestAlternatives.isEmpty ? [priorText] : longestAlternatives
                longestText = trimmed
                longestAlternatives = outAlts
                return Decision(
                    shouldEmit: true,
                    text: trimmed,
                    alternatives: outAlts,
                    priorFinalText: priorText,
                    priorFinalAlternatives: priorAlts
                )
            }

            if newCount >= prevCount {
                longestText = trimmed
                longestAlternatives = outAlts
            }
            return Decision(shouldEmit: true, text: trimmed, alternatives: outAlts)
        }
    }
}
