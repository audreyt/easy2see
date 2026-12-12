#if !os(macOS)
import AVFoundation
import Speech
import SwiftUI
import Translation
import UIKit

/**
 * On-device speech + translation pipeline — the Easy2Say stack
 * (SFSpeechRecognizer lanes + Apple's Translation framework) driven by
 * glasses PCM instead of the phone microphone.
 *
 * One SFSpeechRecognizer lane runs per candidate source language. Each lane
 * streams the same PCM feed; the lane with the highest mean segment
 * confidence is treated as the heard language, mirroring Easy2Say's
 * dual-lane arbitration. The winning lane's text is translated on-device via
 * a view-anchored TranslationSession and emitted as `local_translation`
 * Bridge events.
 *
 * v1 scope: a single target language per activation (the first pair's
 * target). Additional distinct targets are logged and unserved — the
 * Translation framework anchors one session per language pair.
 *
 * The class itself is ungated so DeviceManager can hold it as a stored
 * property; every Translation-framework type lives inside the iOS-18-gated
 * LocalTranslationEngine held as AnyObject.
 */
@MainActor
final class LocalTranslationPipeline {
    /// Max simultaneous speech-recognizer lanes.
    private static let maxLanes = 3
    /// Minimum confidence for a lane to win arbitration.
    private static let minLaneConfidence: Float = 0.05
    /// retryWithBackoff budget per failure streak: 0.5s doubling, capped at
    /// 8s, at most this many scheduled restarts before the lane gives up.
    private static let maxLaneRetries = 5
    private static let retryBaseDelay: TimeInterval = 0.5
    private static let retryMaxDelay: TimeInterval = 8
    /// Utterance promotion: some locales (zh-TW among them) never emit
    /// isFinal, so consumers that commit only on finals stall forever. A
    /// partial whose text has been stable this long is promoted by
    /// endAudio'ing the request so Apple emits a genuine final.
    private static let stablePartialPromoteMs: TimeInterval = 1.2
    /// Hard cap: an utterance older than this rolls over even while the
    /// text is still changing.
    private static let maxUtteranceMs: TimeInterval = 30
    /// After a promoted endAudio, wait this long for Apple's final before
    /// committing the last partial as final ourselves.
    private static let promotionFallbackMs: TimeInterval = 1.5
    /// Promotion evaluation cadence.
    private static let promotionTickNanos: UInt64 = 250_000_000
    /// Dev-only experiment switches (overnight device lab), read from the
    /// launch-argument domain like the other E2S flags. E2S_PROMOTE=0
    /// disables the promotion loop entirely; E2S_START_GAP_MS>0 makes
    /// startLane wait that long after a torn-down request before creating
    /// the next one, and staggers startLanes by the same gap per lane.
    private static var promotionEnabled: Bool {
        guard let raw = UserDefaults.standard.string(forKey: "E2S_PROMOTE") else { return true }
        return raw != "0"
    }
    private static var startGapMs: Int {
        Int(UserDefaults.standard.string(forKey: "E2S_START_GAP_MS") ?? "0") ?? 0
    }

    /// Transcribe-only (Contract A) vs. speech+translation. Transcription
    /// mode shares the lane machinery but skips the Translation engine and
    /// emits `local_transcription` events instead.
    private enum Mode {
        case translation
        case transcription
    }
    private var mode: Mode = .translation

    // MARK: - Lane state

    /// Thread-safe monotonic sequence counter per recognition task so XPC callbacks are stamped
    /// synchronously in arrival order and can never execute out of order on `@MainActor`.
    private final class LockedCallbackSequence: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UInt64 = 0

        func next() -> UInt64 {
            lock.lock()
            value &+= 1
            let current = value
            lock.unlock()
            return current
        }
    }

    private final class Lane {
        let wireSource: String
        let speechLocale: Locale
        let recognizer: SFSpeechRecognizer
        var request: SFSpeechAudioBufferRecognitionRequest?
        var task: SFSpeechRecognitionTask?
        /// Monotonic `(generation, seq)` gate bumped on every (re)start/teardown; callbacks from
        /// superseded tasks or out-of-order hops no-op before touching state or emitting.
        var callbackGate = LocalTranslationLocales.TranscriptionCallbackGate()
        var generation: Int { callbackGate.currentGeneration }
        /// Anti-regression guard for `.transcription` mode (drops transient partial shrinkage and
        /// preserves fuller text if Apple's `isFinal: true` returns empty/severely truncated text).
        var textGuard = LocalTranslationLocales.TranscriptionTextGuard()
        /// Consecutive retryWithBackoff restarts scheduled for the current
        /// failure streak; cleared by a real result or an utterance reset.
        var retryAttempt = 0
        /// Pending backoff restart, if any. Cancelled when the lane is
        /// restarted by another path or torn down.
        var retryTask: Task<Void, Never>?
        /// Lane gave up: stopAndSurface, or the backoff budget ran out.
        /// A new utterance (resetLanes) is a fresh restart budget.
        var failed = false
        /// PCM buffers appended to the current request — diagnostics only.
        var appendedBuffers = 0
        /// Per-request converter to the request's nativeAudioFormat (Easy2Say
        /// pattern): recreated when a new request's native format differs.
        var audioConverter: AVAudioConverter?
        var converterInputSignature: AudioFormatSignature?
        var lastText = ""
        var lastAlternatives: [String] = []
        var lastConfidence: Float = 0
        /// Wall-clock of the most recent recognition result — partial
        /// arbitration tiebreak (segment confidence is 0 on non-finals).
        var lastResultAt = Date.distantPast
        /// Wall-clock of the last change to lastText — a partial stable
        /// for stablePartialPromoteMs is promoted to a final.
        var partialChangedAt = Date.distantPast
        /// Wall-clock when the current utterance's text first became
        /// non-empty — the maxUtteranceMs rollover clock.
        var utteranceStartAt = Date.distantPast
        /// Set after a promoted endAudio while we wait for Apple's final;
        /// cleared by a real final or a restart.
        var awaitingPromotion = false
        /// Fallback timer that commits the last partial as final when no
        /// Apple final arrives within promotionFallbackMs of a promoted
        /// endAudio.
        var promotionTask: Task<Void, Never>?

        init(wireSource: String, speechLocale: Locale, recognizer: SFSpeechRecognizer) {
            self.wireSource = wireSource
            self.speechLocale = speechLocale
            self.recognizer = recognizer
        }
    }

    /// One-shot: the first PCM buffer accepted after each configure is
    /// logged (bytes + frameCount) so audio starvation is provable.
    private var loggedFirstAudioBuffer = false
    /// Rolling 5s audio-feed window: buffers/bytes accepted and the window
    /// start. A summary line logs at most once per 5s while audio flows.
    private var audioWindowStart: TimeInterval = 0
    private var audioWindowBuffers = 0
    private var audioWindowBytes = 0
    /// Per-episode dedup + secondary-fallback suppression gate for
    /// `local_translation_unavailable` when every lane gives up. Cleared when
    /// a lane later produces a result so a primary-mode transient outage can
    /// re-report; always suppressed when running as secondary fallback behind
    /// Gemini Live.
    private var speechUnavailableGate = LocalTranslationLocales.UnavailableEmissionGate()

    private var lanes: [Lane] = []
    private var targetWireTag: String?
    private var active = false
    private var authorizationRequested = false
    private var lastEmittedPartial = ""
    private var utteranceCounter = 0
    /// Bumped on every configure/teardown so a late authorization callback
    /// from a superseded configure cannot start the new lanes twice.
    private var configureGeneration = 0
    /// Repeating task that promotes stable partials to finals — the fix
    /// for locales that never emit isFinal.
    private var promotionLoopTask: Task<Void, Never>?
    /// Lane that won the most recent final arbitration — partials stay
    /// sticky to it while non-empty (raw partial length is script-biased).
    /// Weak: lanes are owned by `lanes`; cleared on teardown.
    private weak var preferredPartialLane: Lane?
    private var loggedSameLanguage = false

    /// Active-speech stall watchdog (used in `.transcription` mode so a silently wedged
    /// on-device `SFSpeechRecognitionTask` auto-recycles after >=8s of voiced PCM with 0 callbacks).
    private var stallWatchdog = LocalTranslationLocales.SpeechStallWatchdog()

    /// LocalTranslationEngine on iOS 18+; AnyObject so this class compiles on
    /// every deployment target (stored properties can't carry @available).
    private var engine: AnyObject?

    // MARK: - Configuration

    /**
     * (Re)configure the pipeline for the requested pairs. `source` may be a
     * BCP-47 wire tag, "auto", or "*"; "auto"/"*" expands to the device's
     * preferred languages filtered by available on-device recognizers.
     *
     * Reconfiguring tears down the previous lanes, recognition tasks, and
     * translation host before installing new ones; the speech-authorization
     * grant is kept so a reconfigure does not re-prompt.
     */
    func configure(
        pairs: [[String: String]],
        probeReason: String? = nil,
        isSecondaryFallback: Bool = false
    ) {
        Bridge.log(
            "LocalTranslation: configure pairs=\(pairs) probeReason=\(probeReason ?? "nil") isSecondaryFallback=\(isSecondaryFallback)"
        )
        mode = .translation
        guard #available(iOS 18.0, *) else {
            Bridge.log("LocalTranslation: Apple Translation requires iOS 18; pipeline disabled")
            return
        }

        teardownPipeline(reason: "configure")
        loggedFirstAudioBuffer = false
        audioWindowStart = 0
        audioWindowBuffers = 0
        audioWindowBytes = 0
        speechUnavailableGate = LocalTranslationLocales.UnavailableEmissionGate(
            isSecondaryFallback: isSecondaryFallback
        )

        let parsed: [(source: String, target: String)] = pairs.compactMap { pair in
            guard let target = pair["target"], !target.isEmpty else { return nil }
            return (source: pair["source"] ?? "auto", target: target)
        }
        guard let first = parsed.first else {
            return
        }

        targetWireTag = first.target
        if parsed.contains(where: { $0.target != first.target }) {
            Bridge.log("LocalTranslation: multiple targets requested; serving only \(first.target) in v1")
        }

        // Resolve candidate source locales (excludes target's own language and
        // guarantees EN ↔ zh-TW opposite coverage for "*" / "auto").
        let speechLocales: [(wire: String, locale: Locale)] = LocalTranslationLocales
            .candidateSourceLocales(
                pairs: parsed,
                preferredLanguages: Locale.preferredLanguages,
                maxLanes: Self.maxLanes
            )
            .map { (wire: $0.wire, locale: Locale(identifier: $0.speechId)) }

        // Keep only locales with an on-device recognizer — this hop is
        // on-device; there is no server-fallback lane.
        lanes = speechLocales.compactMap { candidate in
            guard let recognizer = SFSpeechRecognizer(locale: candidate.locale) else {
                Bridge.log("LocalTranslation: no recognizer for \(candidate.locale.identifier); lane dropped")
                return nil
            }
            guard recognizer.supportsOnDeviceRecognition else {
                Bridge.log("LocalTranslation: \(candidate.locale.identifier) lacks on-device recognition; lane dropped")
                return nil
            }
            return Lane(wireSource: candidate.wire, speechLocale: candidate.locale, recognizer: recognizer)
        }

        guard !lanes.isEmpty else {
            Bridge.log("LocalTranslation: no usable on-device speech recognizer lanes; pipeline inactive")
            return
        }

        let translationEngine = LocalTranslationEngine(
            targetWireTag: first.target,
            probeReason: probeReason,
            isSecondaryFallback: isSecondaryFallback
        )
        translationEngine.onEvent = { event in
            Bridge.sendLocalTranslation(translation: event)
        }
        translationEngine.attachHost()
        engine = translationEngine

        let generation = configureGeneration
        requestAuthorizationIfNeeded { [weak self] granted in
            guard let self, self.configureGeneration == generation else { return }
            if granted {
                self.active = true
                self.startLanes()
            } else {
                Bridge.log("LocalTranslation: speech recognition authorization denied")
            }
        }
    }

    func shutdown() {
        Bridge.log("LocalTranslation: shutdown")
        teardownPipeline(reason: "shutdown")
    }

    // MARK: - Availability probe

    /**
     * Whether the on-device hop can serve `pairs` right now. Mirrors
     * configure's lane filter exactly — same speech-locale resolution,
     * same supportsOnDeviceRecognition drop, same maxLanes cap — so the
     * verdict cannot disagree with what configure would build. Requests
     * speech authorization once when undetermined (the system only shows
     * the dialog once). The policy itself lives in
     * LocalTranslationLocales.probeDecision so `swift test` locks it.
     */
    static func probe(pairs: [[String: String]]) async -> (available: Bool, reason: String) {
        guard #available(iOS 18.0, *) else {
            return LocalTranslationLocales.probeDecision(
                isIOS18OrNewer: false,
                speechAuthorized: false,
                hasOnDeviceLane: false,
                translationStatus: "unknown"
            )
        }

        var speechAuthorized = SFSpeechRecognizer.authorizationStatus() == .authorized
        if !speechAuthorized, SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            speechAuthorized = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        }

        let parsed: [(source: String, target: String)] = pairs.compactMap { pair in
            guard let target = pair["target"], !target.isEmpty else { return nil }
            return (source: pair["source"] ?? "auto", target: target)
        }

        let speechLocales: [Locale] = LocalTranslationLocales
            .candidateSourceLocales(
                pairs: parsed,
                preferredLanguages: Locale.preferredLanguages,
                maxLanes: maxLanes
            )
            .map { Locale(identifier: $0.speechId) }

        let hasOnDeviceLane = speechLocales.contains { locale in
            SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true
        }

        // Aggregate LanguageAvailability for the first target against every
        // candidate source: installed if ANY pair is installed, else
        // supported if ANY is supported, else unsupported.
        var translationStatus = "unknown"
        if let targetWireTag = parsed.first?.target {
            let targetSpeechId = LocalTranslationLocales.speechLocaleIdentifier(for: targetWireTag)
            let targetLanguage = Locale.Language(identifier: targetSpeechId)
            let availability = LanguageAvailability()
            var anySupported = false
            for locale in speechLocales {
                switch await availability.status(from: locale.language, to: targetLanguage) {
                case .installed:
                    translationStatus = "installed"
                case .supported:
                    anySupported = true
                case .unsupported:
                    break
                @unknown default:
                    break
                }
                if translationStatus == "installed" { break }
            }
            if translationStatus != "installed", anySupported {
                translationStatus = "supported"
            } else if translationStatus == "unknown" {
                translationStatus = "unsupported"
            }
        }

        return LocalTranslationLocales.probeDecision(
            isIOS18OrNewer: true,
            speechAuthorized: speechAuthorized,
            hasOnDeviceLane: hasOnDeviceLane,
            translationStatus: translationStatus
        )
    }

    // MARK: - Transcribe-only mode (Contract A)

    /**
     * (Re)configure the pipeline for on-device transcription only — the same
     * SFSpeechRecognizer lanes, no Translation engine. `locales` are BCP-47
     * wire tags; "auto"/"*" expands to the device's preferred languages.
     * Recognized text is emitted as `local_transcription` Bridge events with
     * `provider: "apple-speech"`. No iOS-18 gate: speech recognition is all
     * this mode needs.
     */
    func configureTranscription(locales: [String]) {
        Bridge.log("LocalTranscription: configure locales=\(locales)")
        mode = .transcription

        teardownPipeline(reason: "configureTranscription")
        loggedFirstAudioBuffer = false
        audioWindowStart = 0
        audioWindowBuffers = 0
        audioWindowBytes = 0
        speechUnavailableGate = LocalTranslationLocales.UnavailableEmissionGate(isSecondaryFallback: false)

        // Resolve candidate speech locales — same expansion and cap as the
        // translation configure so the two modes arbitrate identically.
        var speechLocales: [(wire: String, locale: Locale)] = []
        var seen = Set<String>()
        outer: for source in locales {
            let sources = (source == "auto" || source == "*")
                ? Locale.preferredLanguages
                : [source]
            for candidate in sources {
                let speechId = LocalTranslationLocales.speechLocaleIdentifier(for: candidate)
                guard !seen.contains(speechId) else { continue }
                seen.insert(speechId)
                speechLocales.append((wire: candidate, locale: Locale(identifier: speechId)))
                if speechLocales.count >= Self.maxLanes { break outer }
            }
        }

        // Keep only locales with an on-device recognizer — this hop is
        // on-device; there is no server-fallback lane.
        lanes = speechLocales.compactMap { candidate in
            guard let recognizer = SFSpeechRecognizer(locale: candidate.locale) else {
                Bridge.log("LocalTranscription: no recognizer for \(candidate.locale.identifier); lane dropped")
                return nil
            }
            guard recognizer.supportsOnDeviceRecognition else {
                Bridge.log("LocalTranscription: \(candidate.locale.identifier) lacks on-device recognition; lane dropped")
                return nil
            }
            return Lane(wireSource: candidate.wire, speechLocale: candidate.locale, recognizer: recognizer)
        }

        guard !lanes.isEmpty else {
            Bridge.log("LocalTranscription: no usable on-device speech recognizer lanes; pipeline inactive")
            return
        }

        let generation = configureGeneration
        stallWatchdog.markStarted(at: Date())
        requestAuthorizationIfNeeded { [weak self] granted in
            guard let self, self.configureGeneration == generation else { return }
            if granted {
                self.active = true
                self.stallWatchdog.markStarted(at: Date())
                self.startLanes()
            } else {
                Bridge.log("LocalTranscription: speech recognition authorization denied")
            }
        }
    }

    /**
     * Force an immediate clean ASR reset for the active transcription lane(s):
     * cancels the active `SFSpeechRecognitionTask`, resets retry counters & timers,
     * and synchronously launches a fresh `SFSpeechAudioBufferRecognitionRequest`
     * seeded with the newly updated `SpeechBiasStore` (`SFCustomLanguageModelData` +
     * `contextualStrings`) with ZERO dead gap and ZERO stale ASR prefix lag.
     */
    func resetRecognition(locale: String? = nil) {
        guard active, !lanes.isEmpty else {
            Bridge.log("LocalTranscription: resetRecognition(locale=\(locale ?? "all")) ignored (inactive)")
            return
        }
        let matched = lanes.filter {
            LocalTranslationLocales.matchesResetLocale(
                laneLocale: $0.speechLocale.identifier,
                requestedLocale: locale
            )
        }
        let targets = matched.isEmpty ? lanes : matched
        lastEmittedPartial = ""
        speechUnavailableGate.markRecovered()
        stallWatchdog.markStarted(at: Date())
        for lane in targets {
            lane.retryAttempt = 0
            lane.failed = false
            startLane(lane, immediate: true)
        }
        Bridge.log("LocalTranscription: resetRecognition(locale=\(locale ?? "all")) recycled \(targets.count) lane(s) with fresh SpeechBiasStore")
    }

    /**
     * Whether the transcribe-only hop can serve `locales` right now — speech
     * authorization plus an on-device recognizer lane. Mirrors
     * configureTranscription's locale resolution exactly so the verdict
     * cannot disagree with what configure would build. The policy itself
     * lives in LocalTranslationLocales.transcriptionProbeDecision so
     * `swift test` locks it.
     */
    static func probeTranscription(locales: [String]) async -> (available: Bool, reason: String) {
        var speechAuthorized = SFSpeechRecognizer.authorizationStatus() == .authorized
        if !speechAuthorized, SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            speechAuthorized = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        }

        var speechLocales: [Locale] = []
        var seen = Set<String>()
        outer: for source in locales {
            let sources = (source == "auto" || source == "*")
                ? Locale.preferredLanguages
                : [source]
            for candidate in sources {
                let speechId = LocalTranslationLocales.speechLocaleIdentifier(for: candidate)
                guard !seen.contains(speechId) else { continue }
                seen.insert(speechId)
                speechLocales.append(Locale(identifier: speechId))
                if speechLocales.count >= maxLanes { break outer }
            }
        }

        let hasOnDeviceLane = speechLocales.contains { locale in
            SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true
        }

        return LocalTranslationLocales.transcriptionProbeDecision(
            speechAuthorized: speechAuthorized,
            hasOnDeviceLane: hasOnDeviceLane
        )
    }

    /// Tears down lanes, recognition tasks, and the translation host without
    /// forgetting the speech-authorization grant.
    private func teardownPipeline(reason: String) {
        Bridge.log("LocalTranslation: teardownPipeline reason=\(reason) lanes=\(lanes.count)")
        configureGeneration += 1
        active = false
        promotionLoopTask?.cancel()
        promotionLoopTask = nil
        for lane in lanes {
            lane.retryTask?.cancel()
            lane.retryTask = nil
            lane.promotionTask?.cancel()
            lane.promotionTask = nil
            lane.awaitingPromotion = false
            // Same ordering as startLane: advance generation and nil refs BEFORE
            // cancelling the task so late XPC replies are dropped as stale, and
            // cancel task BEFORE endAudio so Apple doesn't emit a trailing final.
            _ = lane.callbackGate.advanceGeneration()
            lane.textGuard.reset()
            let oldTask = lane.task
            let oldRequest = lane.request
            lane.task = nil
            lane.request = nil
            lane.lastText = ""
            lane.lastAlternatives = []
            lane.lastConfidence = 0
            oldTask?.cancel()
            oldRequest?.endAudio()
        }
        lanes = []
        if #available(iOS 18.0, *) {
            (engine as? LocalTranslationEngine)?.shutdown()
        }
        engine = nil
        targetWireTag = nil
        lastEmittedPartial = ""
        loggedSameLanguage = false
        preferredPartialLane = nil
    }

    // MARK: - Audio input

    func acceptAudio(pcm16le data: Data) {
        guard active else { return }
        if mode == .transcription, !lanes.isEmpty,
           stallWatchdog.noteAudioFrame(pcm16le: data, now: Date()) {
            Bridge.log("LocalTranscription: active-speech stall watchdog triggered (>=8s voiced PCM with 0 callbacks); recycling lane(s)")
            resetRecognition(locale: nil)
        }
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16000,
            channels: 1,
            interleaved: true
        ) else { return }
        let frameCount = AVAudioFrameCount(data.count / 2)
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)
        else { return }
        buffer.frameLength = frameCount
        data.withUnsafeBytes { raw in
            if let src = raw.baseAddress, let dst = buffer.int16ChannelData?[0] {
                memcpy(dst, src, data.count)
            }
        }
        if !loggedFirstAudioBuffer {
            loggedFirstAudioBuffer = true
            Bridge.log("LocalTranslation: first PCM buffer accepted bytes=\(data.count) frames=\(frameCount)")
        }
        for lane in lanes {
            guard let request = lane.request else { continue }
            let nativeFormat = request.nativeAudioFormat
            let outBuffer: AVAudioPCMBuffer?
            if format.matches(nativeFormat) {
                outBuffer = buffer
            } else {
                let inputSignature = AudioFormatSignature(format)
                if lane.converterInputSignature != inputSignature || lane.audioConverter == nil {
                    lane.audioConverter = AVAudioConverter(from: format, to: nativeFormat)
                    lane.converterInputSignature = inputSignature
                }
                guard let converter = lane.audioConverter else {
                    Bridge.log("LocalTranslation: lane \(lane.speechLocale.identifier) no converter to native format")
                    continue
                }
                outBuffer = Self.convertBuffer(buffer, using: converter, to: nativeFormat)
            }
            guard let outBuffer else { continue }
            request.append(outBuffer)
            lane.appendedBuffers += 1
        }
        // (or that it starved) without per-frame logging.
        let now = Date().timeIntervalSince1970
        if audioWindowStart == 0 { audioWindowStart = now }
        audioWindowBuffers += 1
        audioWindowBytes += data.count
        if now - audioWindowStart >= 5 {
            let perLane = lanes.map { "\($0.speechLocale.identifier)=\($0.appendedBuffers)" }.joined(separator: ",")
            Bridge.log("LocalTranslation: audio feed buffers=\(audioWindowBuffers) bytes=\(audioWindowBytes) laneAppends=[\(perLane)]")
            audioWindowStart = now
            audioWindowBuffers = 0
            audioWindowBytes = 0
        }
    }

    // MARK: - Speech lanes

    private func requestAuthorizationIfNeeded(completion: @escaping (Bool) -> Void) {
        if authorizationRequested {
            completion(SFSpeechRecognizer.authorizationStatus() == .authorized)
            return
        }
        authorizationRequested = true
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                completion(status == .authorized)
            }
        }
    }
    private func startLanes() {
        Bridge.log("LocalTranslation: experiment E2S_PROMOTE=\(Self.promotionEnabled ? 1 : 0) E2S_START_GAP_MS=\(Self.startGapMs)")
        for (index, lane) in lanes.enumerated() {
            if index == 0 || Self.startGapMs <= 0 {
                startLane(lane)
            } else {
                // Stagger lane starts so two fresh requests are not born in
                // the same tick (experiment: same-tick creation may be what
                // makes fresh requests die together).
                let generation = lane.generation
                lane.retryTask = Task { @MainActor [weak self, weak lane] in
                    try? await Task.sleep(nanoseconds: UInt64(Self.startGapMs) * 1_000_000)
                    guard let self, let lane, !Task.isCancelled else { return }
                    lane.retryTask = nil
                    guard self.active, lane.generation == generation else { return }
                    self.startLane(lane)
                }
            }
        }
        if Self.promotionEnabled {
            startPromotionLoop()
        }
    }

    /// Repeating promotion check: some locales (zh-TW among them) never
    /// emit isFinal, so consumers that commit only on finals stall
    /// forever. A partial stable for stablePartialPromoteMs is promoted
    /// by endAudio'ing the request so Apple emits a genuine final; an
    /// utterance older than maxUtteranceMs rolls over regardless.
    private func startPromotionLoop() {
        promotionLoopTask?.cancel()
        promotionLoopTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.promotionTickNanos)
                guard let self, !Task.isCancelled, self.active else { return }
                self.evaluatePromotions()
            }
        }
    }

    private func evaluatePromotions() {
        let now = Date()
        let stableMs = (mode == .transcription)
            ? LocalTranslationLocales.transcriptionStablePromoteMs
            : Self.stablePartialPromoteMs
        let maxUtteranceMs = (mode == .transcription)
            ? LocalTranslationLocales.transcriptionMaxUtteranceMs
            : Self.maxUtteranceMs
        for lane in lanes where !lane.awaitingPromotion && !lane.failed {
            switch LocalTranslationLocales.partialPromotionDecision(
                now: now,
                lastChangeAt: lane.partialChangedAt,
                utteranceStartAt: lane.utteranceStartAt,
                textIsEmpty: lane.lastText.isEmpty,
                stableMs: stableMs,
                maxUtteranceMs: maxUtteranceMs
            ) {
            case .none:
                break
            case .promote:
                if mode == .transcription {
                    rolloverTranscriptionLaneZeroGap(lane, reason: "stable")
                } else {
                    promoteLane(lane, reason: "stable")
                }
            case .rollover:
                if mode == .transcription {
                    rolloverTranscriptionLaneZeroGap(lane, reason: "max")
                } else {
                    promoteLane(lane, reason: "max")
                }
            }
        }
    }

    /// Zero-dead-gap rollover for `.transcription` mode (teleprompter): emits the current
    /// hypothesis as `isFinal: true` and IMMEDIATELY installs a fresh recognition request on
    /// the same MainActor tick so opening words after a pause or long rollover are never
    /// fed into an ended request and dropped.
    private func rolloverTranscriptionLaneZeroGap(_ lane: Lane, reason: String) {
        Bridge.log("LocalTranscription: lane \(lane.speechLocale.identifier) zero-gap rollover reason=\(reason) chars=\(lane.lastText.count)")
        if !lane.lastText.isEmpty, bestLane(isFinal: false) === lane {
            preferredPartialLane = lane
            emit(lane: lane, text: lane.lastText, isFinal: true)
        }
        lastEmittedPartial = ""
        stallWatchdog.markStarted(at: Date())
        lane.retryAttempt = 0
        lane.failed = false
        startLane(lane, immediate: true)
    }

    /// Promote a stable partial to a final: endAudio the request so Apple
    /// emits a genuine isFinal, and arm the fallback that commits the
    /// last partial ourselves when no final arrives.
    private func promoteLane(_ lane: Lane, reason: String) {
        lane.awaitingPromotion = true
        lane.promotionTask?.cancel()
        Bridge.log("LocalTranslation: lane \(lane.speechLocale.identifier) promote reason=\(reason) chars=\(lane.lastText.count)")
        lane.request?.endAudio()
        let generation = lane.generation
        lane.promotionTask = Task { @MainActor [weak self, weak lane] in
            try? await Task.sleep(nanoseconds: UInt64(Self.promotionFallbackMs * 1_000_000_000))
            guard let self, let lane, !Task.isCancelled else { return }
            guard self.active, lane.awaitingPromotion, !lane.failed,
                  lane.generation == generation else { return }
            self.commitPromotedFinal(lane)
        }
    }

    /// No Apple final arrived after a promoted endAudio — commit the last
    /// partial as final so consumers always see one. Emits only when this
    /// lane still wins partial arbitration; otherwise the lane just
    /// restarts and the other lane's utterance continues.
    private func commitPromotedFinal(_ lane: Lane) {
        lane.awaitingPromotion = false
        lane.promotionTask = nil
        if bestLane(isFinal: false) === lane {
            Bridge.log("LocalTranslation: lane \(lane.speechLocale.identifier) promoted final outcome=partial-fallback chars=\(lane.lastText.count)")
            // A committed final wins the preference too — its lane keeps
            // partial arbitration until the next final says otherwise.
            preferredPartialLane = lane
            emit(lane: lane, text: lane.lastText, isFinal: true)
            resetLanes()
        } else {
            Bridge.log("LocalTranslation: lane \(lane.speechLocale.identifier) promoted final outcome=lost-arbitration; restarting")
            startLane(lane)
        }
    }

    private func startLane(_ lane: Lane, immediate: Bool = false) {
        lane.retryTask?.cancel()
        lane.retryTask = nil
        lane.promotionTask?.cancel()
        lane.promotionTask = nil
        lane.awaitingPromotion = false
        lane.partialChangedAt = .distantPast
        lane.utteranceStartAt = .distantPast
        // Bump generation and clear lane state BEFORE cancelling the old task:
        // any late callback or teardown-induced 1110 arrives stamped with a stale
        // generation and is dropped before mutating state or emitting. Cancel the
        // task BEFORE endAudio so Apple does not flush a trailing stale final.
        let generation = lane.callbackGate.advanceGeneration()
        lane.textGuard.reset()
        let oldTask = lane.task
        let oldRequest = lane.request
        let hadRequest = oldRequest != nil || oldTask != nil
        lane.task = nil
        lane.request = nil
        lane.lastText = ""
        lane.lastAlternatives = []
        lane.lastConfidence = 0
        oldTask?.cancel()
        oldRequest?.endAudio()

        // E2S_START_GAP_MS>0: wait after tearing down the previous request
        // before creating the next one — skipped on explicit immediate zero-gap
        // rollovers/resyncs so spoken words are never dropped.
        if !immediate, Self.startGapMs > 0, hadRequest {
            lane.retryTask = Task { @MainActor [weak self, weak lane] in
                try? await Task.sleep(nanoseconds: UInt64(Self.startGapMs) * 1_000_000)
                guard let self, let lane, !Task.isCancelled else { return }
                lane.retryTask = nil
                guard self.active, !lane.failed, lane.generation == generation else { return }
                self.createRequest(lane, generation: generation)
            }
            return
        }
        createRequest(lane, generation: generation)
    }

    private func createRequest(_ lane: Lane, generation: Int) {

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if mode == .transcription {
            let localeId = lane.speechLocale.identifier
            let isZhTw = DuoStudioFormatting.canonicalSpeechLocale(localeId).key == "zh-tw"
            if #available(iOS 17.0, *), let lm = SpeechBiasStore.shared.languageModelConfig(for: localeId) {
                request.customizedLanguageModel = lm
            } else if #available(iOS 27.1, *), isZhTw, let stage = DuoStage.active {
                request.customizedLanguageModel = stage.languageModel
            }
            let biasStrings = SpeechBiasStore.shared.contextualStrings(for: localeId)
            if !biasStrings.isEmpty {
                request.contextualStrings = biasStrings
            } else if #available(iOS 27.1, *), isZhTw, let stage = DuoStage.active {
                // Short, nearby phrases bias the existing recognition request. They
                // are never emitted as transcripts or used to move the cursor.
                let start = max(0, stage.index ?? 0)
                request.contextualStrings = stage.pack.cues.dropFirst(start).prefix(6).map(\.zh)
            }
        }
        #endif
        lane.request = request
        lane.lastText = ""
        lane.lastAlternatives = []
        lane.lastConfidence = 0
        lane.appendedBuffers = 0
        // New request may carry a different nativeAudioFormat — drop the
        // converter so the next buffer rebuilds it (Easy2Say pattern).
        lane.audioConverter = nil
        lane.converterInputSignature = nil
        let nf = request.nativeAudioFormat
        Bridge.log("LocalTranslation: lane \(lane.speechLocale.identifier) request nativeAudioFormat commonFormat=\(nf.commonFormat.rawValue) sampleRate=\(nf.sampleRate) channels=\(nf.channelCount) interleaved=\(nf.isInterleaved)")

        let seqCounter = LockedCallbackSequence()
        lane.task = lane.recognizer.recognitionTask(with: request) { [weak self, weak lane] result, error in
            let seq = seqCounter.next()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let lane, self.active else { return }
                    // Strict `(generation, seq)` gate BEFORE any state mutation or
                    // bridge emission: a callback from a cancelled/rolled-over task
                    // or an out-of-order hop can never touch state or emit stale text.
                    guard lane.callbackGate.accept(generation: generation, seq: seq) else { return }
                    if let result {
                        // A real result clears the failure streak and proves the
                        // lane recovered — a previously reported all-lanes-down
                        // episode may re-report if it happens again. It also
                        // cancels a pending low-buffer-1110 retry: the task
                        // demonstrably survived, so restarting it would only
                        // drop the in-flight utterance.
                        lane.retryAttempt = 0
                        lane.retryTask?.cancel()
                        lane.retryTask = nil
                        lane.failed = false
                        self.speechUnavailableGate.markRecovered()
                        self.handleLaneResult(lane: lane, result: result)
                    }
                    if let error {
                        // Re-check generation in case handleLaneResult (e.g. isFinal) already
                        // rolled the lane over onto a fresh generation.
                        guard lane.generation == generation else { return }
                        let nsError = error as NSError
                        let disposition = LocalTranslationLocales.laneErrorDisposition(
                            domain: nsError.domain,
                            code: nsError.code,
                            message: error.localizedDescription
                        )
                        Bridge.log("LocalTranslation: lane \(lane.speechLocale.identifier) error domain=\(nsError.domain) code=\(nsError.code) disposition=\(disposition): \(error.localizedDescription)")
                        guard self.active, !lane.failed else { return }
                        // An error during a promoted endAudio means no Apple
                        // final is coming — for restart dispositions, commit
                        // the last partial as final first so the utterance is
                        // not lost. stopAndSurface still fails the lane.
                        if lane.awaitingPromotion,
                           disposition == .restartImmediately || disposition == .retryWithBackoff {
                            self.commitPromotedFinal(lane)
                            return
                        }
                        switch disposition {
                        case .ignore:
                            break
                        case .restartImmediately:
                            // A 1110 on a request that saw almost no audio is
                            // ambiguous: it may be a teardown artifact on a task
                            // that keeps running, or a terminal error that leaves
                            // the lane silently dead (observed on-device: en-US
                            // 1110 166ms after request start, then zero results
                            // forever). Bounded retry covers both — a surviving
                            // task's next result cancels the pending restart, a
                            // dead one gets restarted, and a recognizer that
                            // keeps erroring exhausts into markLaneFailed where
                            // the failure surfaces instead of hiding.
                            if nsError.domain == "kAFAssistantErrorDomain", nsError.code == 1110,
                               lane.appendedBuffers < 10 {
                                Bridge.log("LocalTranslation: lane \(lane.speechLocale.identifier) 1110 with only \(lane.appendedBuffers) buffers appended; bounded retry")
                                self.scheduleLaneRetry(lane)
                                break
                            }
                            self.startLane(lane, immediate: self.mode == .transcription)
                        case .retryWithBackoff:
                            self.scheduleLaneRetry(lane)
                        case .stopAndSurface:
                            if self.mode == .transcription {
                                // On-device teleprompter transcription must never permanently die;
                                // recover with capped backoff instead of stranding the speaker.
                                self.scheduleLaneRetry(lane)
                            } else {
                                self.markLaneFailed(lane, reason: "stopAndSurface")
                            }
                        }
                    }
                }
            }
        }
    }

    /// Exponential backoff for retryWithBackoff errors.
    /// - In `.transcription` mode (teleprompter): NEVER permanently gives up while active —
    ///   caps backoff at `3.5s` and recovers indefinitely (any valid result resets `retryAttempt = 0`).
    /// - In `.translation` mode: bounded at `maxLaneRetries` (`5`) before surfacing unavailable.
    private func scheduleLaneRetry(_ lane: Lane) {
        if mode == .transcription {
            lane.retryAttempt += 1
            let attempt = lane.retryAttempt
            let delay = LocalTranslationLocales.transcriptionRetryDelay(attempt: attempt)
            let generation = lane.generation
            Bridge.log("LocalTranscription: lane \(lane.speechLocale.identifier) recovery retry #\(attempt) in \(delay)s")
            lane.retryTask?.cancel()
            lane.retryTask = Task { @MainActor [weak self, weak lane] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard let self, let lane, !Task.isCancelled else { return }
                lane.retryTask = nil
                guard self.active, lane.generation == generation else { return }
                self.stallWatchdog.markStarted(at: Date())
                self.startLane(lane, immediate: true)
            }
            return
        }

        guard lane.retryAttempt < Self.maxLaneRetries else {
            markLaneFailed(lane, reason: "backoff-exhausted")
            return
        }
        lane.retryAttempt += 1
        let attempt = lane.retryAttempt
        let delay = min(Self.retryBaseDelay * pow(2.0, Double(attempt - 1)), Self.retryMaxDelay)
        let generation = lane.generation
        Bridge.log("LocalTranslation: lane \(lane.speechLocale.identifier) retry \(attempt)/\(Self.maxLaneRetries) in \(delay)s")
        lane.retryTask = Task { @MainActor [weak self, weak lane] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, let lane, !Task.isCancelled else { return }
            lane.retryTask = nil
            // Stale-generation guard: our own endAudio/cancel or a newer
            // start must never let this fire a second restart.
            guard self.active, !lane.failed, lane.generation == generation else { return }
            self.startLane(lane)
        }
    }

    /// Lane is done for this utterance: stopAndSurface or backoff budget
    /// spent. When every lane is down the hop reports unavailable with a
    /// speech-specific reason — in local mode there is no cloud fallback,
    /// so the coordinator deactivates the hop and the miniapp can surface
    /// the failure instead of showing silence.
    private func markLaneFailed(_ lane: Lane, reason: String) {
        lane.failed = true
        lane.retryTask?.cancel()
        lane.retryTask = nil
        Bridge.log("LocalTranslation: lane \(lane.speechLocale.identifier) failed (\(reason))")
        guard lanes.allSatisfy({ $0.failed }) else { return }
        if speechUnavailableGate.isSecondaryFallback {
            Bridge.log("LocalTranslation: all fallback lanes failed; suppressing unavailable so primary engine keeps reconnecting")
            return
        }
        guard speechUnavailableGate.shouldEmit() else { return }
        Bridge.log("LocalTranslation: all lanes failed; reporting speech-recognizer-failed")
        if mode == .transcription {
            Bridge.sendLocalTranscriptionUnavailable(reason: "speech-recognizer-failed")
        } else {
            Bridge.sendLocalTranslationUnavailable(reason: "speech-recognizer-failed")
        }
    }

    private func handleLaneResult(lane: Lane, result: SFSpeechRecognitionResult) {
        guard active else { return }
        let transcription = result.bestTranscription
        let rawText = transcription.formattedString
        var rawAlts: [String] = []
        var seenAlts = Set<String>()
        for candidate in result.transcriptions.prefix(5) {
            let trimmedAlt = candidate.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedAlt.isEmpty, seenAlts.insert(trimmedAlt).inserted {
                rawAlts.append(trimmedAlt)
            }
        }
        let now = Date()

        let effectiveText: String
        let effectiveAlts: [String]
        if mode == .transcription {
            let decision = lane.textGuard.evaluate(
                text: rawText,
                alternatives: rawAlts,
                isFinal: result.isFinal
            )
            if !decision.shouldEmit {
                if result.isFinal {
                    startLane(lane, immediate: true)
                }
                return
            }
            // Only accepted, non-dropped results reset the active-speech stall watchdog so a
            // stream of empty or truncated flicker callbacks can never suppress stall recovery.
            self.stallWatchdog.noteRecognizerCallback(at: now)
            if let priorFinal = decision.priorFinalText, !priorFinal.isEmpty {
                let savedAlts = lane.lastAlternatives
                lane.lastAlternatives = decision.priorFinalAlternatives
                emit(lane: lane, text: priorFinal, isFinal: true)
                lane.lastAlternatives = savedAlts
                lastEmittedPartial = ""
            }
            effectiveText = decision.text
            effectiveAlts = decision.alternatives
        } else {
            self.stallWatchdog.noteRecognizerCallback(at: now)
            effectiveText = rawText
            effectiveAlts = rawAlts
        }

        if effectiveText != lane.lastText {
            // Text actually changed — reset the stability clock; a fresh
            // non-empty text also (re)starts the utterance-age clock.
            lane.partialChangedAt = now
            if lane.utteranceStartAt == .distantPast, !effectiveText.isEmpty {
                lane.utteranceStartAt = now
            }
        }
        lane.lastText = effectiveText
        lane.lastAlternatives = effectiveAlts
        let confidences = transcription.segments.map { $0.confidence }
        lane.lastConfidence = confidences.isEmpty ? 0 : confidences.reduce(0, +) / Float(confidences.count)
        lane.lastResultAt = now
        Bridge.log("LocalTranslation: lane \(lane.speechLocale.identifier) result final=\(result.isFinal) chars=\(lane.lastText.count) conf=\(lane.lastConfidence)")

        if result.isFinal {
            if lane.awaitingPromotion {
                lane.awaitingPromotion = false
                lane.promotionTask?.cancel()
                lane.promotionTask = nil
                Bridge.log("LocalTranslation: lane \(lane.speechLocale.identifier) promoted final outcome=apple-final")
            }
            let winner: Lane?
            if mode == .transcription, lanes.count == 1, !lane.lastText.isEmpty {
                // Single-lane on-device zh-TW transcription: Apple occasionally reports 0.0 segment
                // confidence on valid finals; never silently drop the only lane's final.
                winner = lane
            } else {
                winner = bestLane(isFinal: true)
            }
            guard let best = winner else {
                // A final below the confidence floor still terminates the
                // request — restart the lane or it goes silent forever.
                startLane(lane, immediate: mode == .transcription)
                return
            }
            // The final winner becomes the preferred partial lane: raw
            // partial length is script-biased (a wrong-script lane's
            // phonetic gibberish out-grows the real transcript), so once
            // a lane proves itself on a final its partials stay sticky.
            preferredPartialLane = best
            if best === lane {
                emit(lane: lane, text: lane.lastText, isFinal: true)
                resetLanes(immediate: mode == .transcription)
            } else {
                // A final from a non-best lane is dropped — but the final
                // also terminated this lane's request, so restart it or
                // the lane goes silent while the other lane talks.
                startLane(lane, immediate: mode == .transcription)
            }
            return
        }
        guard let best = bestLane(isFinal: false) else { return }
        if best === lane, lane.lastText != lastEmittedPartial {
            lastEmittedPartial = lane.lastText
            emit(lane: lane, text: lane.lastText, isFinal: false)
        }
    }

    /// Picks the lane whose text should be emitted. Apple only populates
    /// SFTranscriptionSegment.confidence on FINAL results — it is 0 on
    /// partials — so partials arbitrate on the longest transcript (the lane
    /// actually hearing the utterance accumulates text; the wrong-language
    /// lane stays short or empty), tie-broken by most recent result. Finals
    /// keep the confidence comparison where the value is real.
    private func bestLane(isFinal: Bool) -> Lane? {
        let candidates = lanes.filter { !$0.lastText.isEmpty }
        if isFinal {
            return candidates
                .filter { $0.lastConfidence >= Self.minLaneConfidence }
                .max { $0.lastConfidence < $1.lastConfidence }
        }
        let preferredIndex = preferredPartialLane.flatMap { preferred in
            candidates.firstIndex(where: { $0 === preferred })
        }
        guard let index = LocalTranslationLocales.bestPartialLaneIndex(
            candidates.map { (textCount: $0.lastText.count, resultAt: $0.lastResultAt) },
            preferredLaneIndex: preferredIndex
        ) else { return nil }
        return candidates[index]
    }

    private func resetLanes(immediate: Bool = false) {
        // A finalized request cannot accept more audio; restart every lane so
        // recognition continues seamlessly into the next utterance. A new
        // utterance is a fresh restart budget for a previously failing lane.
        lastEmittedPartial = ""
        for lane in lanes {
            lane.retryAttempt = 0
            lane.failed = false
            startLane(lane, immediate: immediate)
        }
    }

    // MARK: - Emission

    private func emit(lane: Lane, text: String, isFinal: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Transcribe-only mode (Contract A): emit the winning lane's text
        // directly as a local_transcription event — no translation engine,
        // no same-language passthrough rule.
        if mode == .transcription {
            let utteranceId = "at-\(utteranceCounter)"
            if isFinal { utteranceCounter += 1 }
            let now = Int(Date().timeIntervalSince1970 * 1000)
            let alts = lane.lastAlternatives.isEmpty ? [trimmed] : lane.lastAlternatives
            Bridge.sendLocalTranscription(transcription: [
                "type": "local_transcription",
                "text": trimmed,
                "alternatives": alts,
                "isFinal": isFinal,
                "transcribeLanguage": lane.speechLocale.identifier,
                "provider": "apple-speech",
                "utteranceId": utteranceId,
                "startTime": now - 1000,
                "endTime": now,
                "speakerId": 0,
            ])
            return
        }

        guard let targetWireTag else { return }
        let targetSpeechId = LocalTranslationLocales.speechLocaleIdentifier(for: targetWireTag)
        // Same-language pair: the miniapp's passthrough owns this path — do
        // not call Apple translate and do not emit.
        guard !LocalTranslationLocales.isSameLanguage(lane.speechLocale.identifier, targetSpeechId) else {
            if !loggedSameLanguage {
                loggedSameLanguage = true
                Bridge.log("LocalTranslation: source \(lane.speechLocale.identifier) equals target \(targetSpeechId); passthrough owns it")
            }
            return
        }
        let sourceWireTag = (lane.wireSource == "auto" || lane.wireSource == "*")
            ? lane.speechLocale.identifier
            : lane.wireSource
        let utteranceId = "lt-\(utteranceCounter)"
        if isFinal { utteranceCounter += 1 }

        if #available(iOS 18.0, *) {
            (engine as? LocalTranslationEngine)?.submit(
                sourceText: trimmed,
                sourceWireTag: sourceWireTag,
                utteranceId: utteranceId,
                isFinal: isFinal
            )
        }
    }
}

/**
 * iOS-18-gated translation half of the pipeline: owns the view-anchored
 * TranslationSession (same mechanism Easy2Say's TranslationCoordinator uses)
 * and serializes translate calls.
 *
 * Like Easy2Say, the session configuration pins BOTH source and target —
 * source: nil auto-detect treats Chinese as one language and will not
 * reliably produce Traditional. The source follows the winning lane's
 * speech locale; when that locale id changes the configuration is replaced
 * and translation waits for the new session to arrive.
 */
@available(iOS 18.0, *)
@MainActor
private final class LocalTranslationEngine: ObservableObject {
    /// Partial results coalesce into one translate call per this window;
    /// finals flush immediately.
    private static let partialCoalesceNanos: UInt64 = 250_000_000
    /// Delay before re-trying host attachment when no root view controller
    /// was ready yet.
    private static let attachRetryNanos: UInt64 = 1_000_000_000
    /// A submitted job waiting for its TranslationSession gives up after
    /// this window and reports the hop unavailable. In local mode there is
    /// no cloud fallback: the coordinator deactivates the hop so the
    /// miniapp can surface the failure instead of showing silence.
    private static let sessionWaitNanos: UInt64 = 8_000_000_000

    @Published var configuration: TranslationSession.Configuration?
    var onEvent: ([String: Any]) -> Void = { _ in }

    private let targetWireTag: String
    private let targetSpeechId: String
    private let targetLanguage: Locale.Language
    /// Speech-locale id of the session's source; nil until the first submit.
    private var activeSourceSpeechId: String?
    private var session: TranslationSession?
    private var hostController: UIHostingController<TranslationHostView>?
    private var attachRetryTask: Task<Void, Never>?
    private var partialFlushTask: Task<Void, Never>?
    private var partialReady = false
    private var inFlight = false
    private var pending: (sourceText: String, sourceWireTag: String, utteranceId: String, isFinal: Bool)?
    private var loggedMissingHost = false
    private var loggedWaitingForSession = false
    /// The probeLocalTranslation reason that let this hop activate (e.g.
    /// "needs-download"); reported on local_translation_unavailable.
    private let probeReason: String?
    /// Bumped on every session swap/arrival so a stale prepare or wait
    /// cannot report unavailable for a superseded session.
    private var sessionGeneration = 0
    private var sessionWaitTask: Task<Void, Never>?
    /// Dedups local_translation_unavailable events per episode and suppresses
    /// emission completely when running as a secondary fallback behind Gemini Live.
    /// Does NOT gate translate attempts — a transient failure must not silence
    /// the hop permanently.
    private var unavailableGate: LocalTranslationLocales.UnavailableEmissionGate

    init(targetWireTag: String, probeReason: String? = nil, isSecondaryFallback: Bool = false) {
        self.targetWireTag = targetWireTag
        self.probeReason = probeReason
        self.unavailableGate = LocalTranslationLocales.UnavailableEmissionGate(
            isSecondaryFallback: isSecondaryFallback
        )
        self.targetSpeechId = LocalTranslationLocales.speechLocaleIdentifier(for: targetWireTag)
        self.targetLanguage = Locale.Language(identifier: targetSpeechId)
    }

    func attachHost() {
        guard hostController == nil else { return }
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let root = scene.windows.first?.rootViewController
        else {
            if !loggedMissingHost {
                loggedMissingHost = true
                Bridge.log("LocalTranslation: no root view controller for translation host; retrying")
            }
            scheduleAttachRetry()
            return
        }
        loggedMissingHost = false
        let host = UIHostingController(rootView: TranslationHostView(engine: self))
        host.view.frame = .zero
        host.view.alpha = 0.01
        host.view.isUserInteractionEnabled = false
        root.addChild(host)
        root.view.addSubview(host.view)
        host.didMove(toParent: root)
        hostController = host
    }

    private func scheduleAttachRetry() {
        guard attachRetryTask == nil else { return }
        attachRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.attachRetryNanos)
            guard let self, !Task.isCancelled else { return }
            self.attachRetryTask = nil
            self.attachHost()
        }
    }
    func sessionArrived(_ newSession: TranslationSession) {
        session = newSession
        sessionGeneration += 1
        sessionWaitTask?.cancel()
        sessionWaitTask = nil
        loggedWaitingForSession = false
        // Warm the models for this pair once per session. A thrown prepare
        // (e.g. a needs-download pair the system cannot fetch) is a late
        // failure: report unavailable once — in local mode the coordinator
        // deactivates the hop since no cloud fallback exists.
        let generation = sessionGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await newSession.prepareTranslation()
                guard self.sessionGeneration == generation else { return }
                // A successful prepare proves the hop recovered; allow a
                // later failure episode to report unavailable again.
                self.unavailableGate.markRecovered()
            } catch {
                guard self.sessionGeneration == generation else { return }
                let nsError = error as NSError
                Bridge.log("LocalTranslation: prepareTranslation failed domain=\(nsError.domain) code=\(nsError.code): \(error.localizedDescription)")
                self.emitUnavailable()
            }
        }
        drain()
    }

    func submit(sourceText: String, sourceWireTag: String, utteranceId: String, isFinal: Bool) {
        // emittedUnavailable only dedups the unavailable event — it does
        // not gate jobs. In local mode there is no cloud fallback, so a
        // transient failure must not silence the hop permanently.
        let sourceSpeechId = LocalTranslationLocales.speechLocaleIdentifier(for: sourceWireTag)
        // Same-language pair: the miniapp's passthrough owns this path — do
        // not call Apple translate and do not emit.
        guard !LocalTranslationLocales.isSameLanguage(sourceSpeechId, targetSpeechId) else { return }

        // The heard language follows the winning lane. Swap the session only
        // when the speech-locale id actually changes — no thrash.
        if sourceSpeechId != activeSourceSpeechId {
            activeSourceSpeechId = sourceSpeechId
            session = nil
            sessionGeneration += 1
            configuration = TranslationSession.Configuration(
                source: Locale.Language(identifier: sourceSpeechId),
                target: targetLanguage
            )
        }

        // If the host never attached (no root VC at configure time), nudge
        // it now that audio is flowing.
        if hostController == nil {
            attachHost()
        }

        pending = (sourceText: sourceText, sourceWireTag: sourceWireTag, utteranceId: utteranceId, isFinal: isFinal)
        if isFinal {
            partialFlushTask?.cancel()
            partialFlushTask = nil
            drain()
        } else {
            // A new partial starts its own coalesce window even if an
            // earlier flush already fired while a translate was in flight.
            partialReady = false
            schedulePartialFlush()
        }
    }

    private func schedulePartialFlush() {
        guard partialFlushTask == nil else { return }
        partialFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.partialCoalesceNanos)
            guard let self, !Task.isCancelled else { return }
            self.partialFlushTask = nil
            self.partialReady = true
            self.drain()
        }
    }

    private func drain() {
        guard !inFlight, let job = pending else { return }
        // Partials wait for the coalesce window; finals flush immediately.
        guard job.isFinal || partialReady else { return }
        guard let session else {
            // Session not delivered yet (first use or a source-locale swap):
            // hold the latest job until sessionArrived — but only for the
            // wait window, then report the hop unavailable (in local mode
            // the coordinator deactivates the hop; there is no cloud path).
            if !loggedWaitingForSession {
                loggedWaitingForSession = true
                Bridge.log("LocalTranslation: waiting for TranslationSession; holding latest job")
            }
            scheduleSessionWait()
            return
        }
        inFlight = true
        pending = nil
        partialReady = false
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.inFlight = false
                self.drain()
            }
            // Never emit source text as a translation: a missing session, a
            // thrown translate, or an empty targetText emits nothing.
            guard let translated = await self.translate(
                job.sourceText,
                sourceSpeechID: LocalTranslationLocales.speechLocaleIdentifier(for: job.sourceWireTag),
                over: session
            ) else { return }
            self.onEvent([
                "text": translated,
                "isFinal": job.isFinal,
                "sourceLanguage": job.sourceWireTag,
                "targetLanguage": self.targetWireTag,
                "originalText": job.sourceText,
                "utteranceId": job.utteranceId,
                "provider": "apple-local",
            ])
        }
    }

    private func translate(_ text: String, sourceSpeechID: String, over session: TranslationSession) async -> String? {
        do {
            // The glossary is read fresh per job, so an edit applies from the
            // next utterance after `refreshLocalTranslation()` with no
            // reconfigure. Only the translator input is masked; the emitted
            // `originalText` stays the untouched transcript. Non-EN sources
            // and non-zh-TW targets bypass the lexicon entirely.
            let responseText: String?
            if TranslationLexiconGate.shouldProtect(sourceSpeechID: sourceSpeechID, targetSpeechID: targetSpeechId) {
                responseText = try await TranslationLexiconStore.shared.glossary()
                    .protectedTranslation(of: text) { segment in
                        try await session.translate(segment).targetText
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    }
            } else {
                responseText = try await session.translate(text).targetText
            }
            guard let responseText else {
                Bridge.log("LocalTranslation: translate outcome=empty sourceChars=\(text.count)")
                return nil
            }
            let out = responseText.trimmingCharacters(in: .whitespacesAndNewlines)
            if out.isEmpty {
                Bridge.log("LocalTranslation: translate outcome=empty sourceChars=\(text.count)")
                return nil
            }
            Bridge.log("LocalTranslation: translate outcome=ok chars=\(out.count)")
            // A successful translate proves the hop recovered; allow a
            // later failure episode to report unavailable again.
            unavailableGate.markRecovered()
            return out
        } catch {
            let nsError = error as NSError
            Bridge.log("LocalTranslation: translate outcome=error domain=\(nsError.domain) code=\(nsError.code): \(error.localizedDescription)")
            // A thrown translate is a late failure: report unavailable once
            // per episode — in local mode the coordinator deactivates the
            // hop since no cloud fallback exists.
            emitUnavailable()
            return nil
        }
    }

    /// Arms the give-up window for a job waiting on its TranslationSession.
    /// Idempotent: the first waiter owns the timer; sessionArrived cancels it.
    private func scheduleSessionWait() {
        guard sessionWaitTask == nil else { return }
        let generation = sessionGeneration
        sessionWaitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.sessionWaitNanos)
            guard let self, !Task.isCancelled else { return }
            self.sessionWaitTask = nil
            guard self.session == nil, self.sessionGeneration == generation else { return }
            Bridge.log("LocalTranslation: TranslationSession never arrived")
            self.emitUnavailable()
        }
    }

    /// Late-failure report, deduped per episode: JS marks the probe
    /// unavailable and reconciles — in local mode (cloudSpeech off) there
    /// is no cloud fallback, so the coordinator deactivates the hop and
    /// the miniapp can surface the failure. When running as a secondary
    /// fallback behind Gemini Live, unavailable emission is suppressed so
    /// Gemini's reconnect loop stays alive. The latch does not stop
    /// translate attempts; a later successful prepare/translate clears it
    /// so a new episode can report again.
    private func emitUnavailable() {
        if unavailableGate.isSecondaryFallback {
            Bridge.log("LocalTranslation: fallback translation unavailable (reason=\(probeReason ?? "unknown")); suppressing unavailable so primary engine keeps reconnecting")
            return
        }
        guard unavailableGate.shouldEmit() else { return }
        Bridge.sendLocalTranslationUnavailable(reason: probeReason ?? "unknown")
    }

    func shutdown() {
        partialFlushTask?.cancel()
        partialFlushTask = nil
        attachRetryTask?.cancel()
        attachRetryTask = nil
        sessionWaitTask?.cancel()
        sessionWaitTask = nil
        configuration?.invalidate()
        configuration = nil
        session = nil
        sessionGeneration += 1
        pending = nil
        partialReady = false
        activeSourceSpeechId = nil
        if let host = hostController {
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            hostController = nil
        }
    }
}

/// Invisible SwiftUI anchor for `.translationTask` — the same mechanism
/// Easy2Say uses to obtain a TranslationSession.
@available(iOS 18.0, *)
private struct TranslationHostView: View {
    @ObservedObject var engine: LocalTranslationEngine

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .translationTask(engine.configuration) { session in
                await MainActor.run {
                    engine.sessionArrived(session)
                }
            }
    }
}

/// Audio-format identity for converter reuse — mirrors Easy2Say's
/// AudioFormatSignature (sample rate, channels, common format, interleave).
private struct AudioFormatSignature: Equatable {
    let sampleRate: Double
    let channelCount: AVAudioChannelCount
    let commonFormat: AVAudioCommonFormat
    let isInterleaved: Bool

    init(_ format: AVAudioFormat) {
        sampleRate = format.sampleRate
        channelCount = format.channelCount
        commonFormat = format.commonFormat
        isInterleaved = format.isInterleaved
    }
}

private extension AVAudioFormat {
    func matches(_ other: AVAudioFormat) -> Bool {
        AudioFormatSignature(self) == AudioFormatSignature(other)
    }
}

private extension LocalTranslationPipeline {
    /// Single-shot AVAudioConverter pass — mirrors Easy2Say's convertBuffer:
    /// feed the whole input once, then report noDataNow.
    static func convertBuffer(
        _ inputBuffer: AVAudioPCMBuffer,
        using converter: AVAudioConverter,
        to outputFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let outputFrameCapacity = max(
            AVAudioFrameCount(ceil(Double(inputBuffer.frameLength) * outputFormat.sampleRate / inputBuffer.format.sampleRate)),
            1
        )
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: outputFrameCapacity) else {
            return nil
        }
        var didProvideInput = false
        var conversionError: NSError?
        let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
            if didProvideInput {
                outStatus.pointee = .noDataNow
                return nil
            }
            didProvideInput = true
            outStatus.pointee = .haveData
            return inputBuffer
        }
        if conversionError != nil { return nil }
        switch status {
        case .haveData, .inputRanDry, .endOfStream:
            return outputBuffer.frameLength > 0 ? outputBuffer : nil
        case .error:
            return nil
        @unknown default:
            return nil
        }
    }
}

/// Shared on-device multi-locale speech biasing store (iOS 17+ SFCustomLanguageModelData +
/// all-iOS contextualStrings) for talk hotwords and sliding upcoming-sentence windows.
/// Buckets are isolated per canonical locale (`en-us`, `zh-tw`, etc.) so English Studio
/// speeches and the zh-TW 1204 deck never overwrite each other.
@MainActor
final class SpeechBiasStore {
    static let shared = SpeechBiasStore()

    private var bucketStore = SpeechBiasLocaleBucketStore()
    private var prepTasks: [String: Task<Void, Never>] = [:]
    private var modelDirectories: [String: URL] = [:]
    private var languageModels: [String: AnyObject] = [:]

    /// Backward-compatible convenience accessor for DuoStage (zh-TW).
    @available(iOS 17.0, *)
    var languageModelConfig: SFSpeechLanguageModel.Configuration? {
        languageModelConfig(for: "zh-TW")
    }

    @available(iOS 17.0, *)
    func languageModelConfig(for locale: String = "zh-TW") -> SFSpeechLanguageModel.Configuration? {
        let key = DuoStudioFormatting.canonicalSpeechLocale(locale).key
        return languageModels[key] as? SFSpeechLanguageModel.Configuration
    }

    func configure(hotwords: [String], phrases: [String], locale: String? = nil) {
        let result = bucketStore.configure(hotwords: hotwords, phrases: phrases, locale: locale)
        guard result.changed else { return }

        if #available(iOS 17.0, *) {
            prepTasks[result.key]?.cancel()
            prepTasks[result.key] = Task {
                await prepareCustomLanguageModel(
                    key: result.key,
                    localeIdentifier: result.localeIdentifier,
                    hotwords: result.hotwords,
                    phrases: result.phrases
                )
            }
        }
    }

    func updateWindow(phrases: [String], locale: String? = nil) {
        bucketStore.updateWindow(phrases: phrases, locale: locale)
    }

    func contextualStrings(for locale: String = "zh-TW") -> [String] {
        bucketStore.contextualStrings(for: locale)
    }

    @available(iOS 17.0, *)
    private func prepareCustomLanguageModel(
        key: String,
        localeIdentifier: String,
        hotwords: [String],
        phrases: [String]
    ) async {
        let locale = Locale(identifier: localeIdentifier)
        guard SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true else { return }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { return }
        guard !hotwords.isEmpty || !phrases.isEmpty else { return }

        let oldDir = modelDirectories[key]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("e2s-lm-\(key)-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = SFCustomLanguageModelData(
                locale: locale,
                identifier: "org.audreyt.easy2see.speechbias.\(key)",
                version: directory.lastPathComponent
            )
            for hw in hotwords {
                data.insert(phraseCount: .init(phrase: hw, count: 4))
            }
            for phrase in phrases {
                data.insert(phraseCount: .init(phrase: phrase, count: 1))
            }
            let input = directory.appendingPathComponent("phrases")
            try await data.export(to: input)
            try Task.checkCancellation()
            let config = SFSpeechLanguageModel.Configuration(languageModel: directory.appendingPathComponent("model"))
            try await SFSpeechLanguageModel.prepareCustomLanguageModel(
                for: input,
                clientIdentifier: "org.audreyt.easy2see.speechbias.\(key)",
                configuration: config
            )
            try Task.checkCancellation()
            languageModels[key] = config
            modelDirectories[key] = directory
            if let oldDir { try? FileManager.default.removeItem(at: oldDir) }
            Bridge.log("SpeechBiasStore: prepared \(localeIdentifier) custom LM (\(hotwords.count) hotwords, \(phrases.count) phrases)")
        } catch {
            try? FileManager.default.removeItem(at: directory)
            if !Task.isCancelled {
                Bridge.log("SpeechBiasStore: \(localeIdentifier) custom LM unavailable (\(error.localizedDescription)); using contextualStrings")
            }
        }
    }
}
#endif
