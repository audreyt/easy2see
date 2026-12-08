import Foundation
import Network
#if os(iOS) && !targetEnvironment(macCatalyst)
import Security
#endif

// MARK: - Runtime Gemini API Key Store

protocol GeminiApiKeyBackingStore: AnyObject {
    func readKey() -> String?
    @discardableResult func writeKey(_ key: String) -> Bool
    @discardableResult func deleteKey() -> Bool
}

final class InMemoryGeminiApiKeyBackingStore: GeminiApiKeyBackingStore {
    private let lock = NSLock()
    private var stored: String?

    init(initialKey: String? = nil) {
        self.stored = initialKey
    }

    func readKey() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    @discardableResult
    func writeKey(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        stored = key
        return true
    }

    @discardableResult
    func deleteKey() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        stored = nil
        return true
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
final class KeychainGeminiApiKeyBackingStore: GeminiApiKeyBackingStore {
    static let service = "org.audreyt.easy2see.gemini"
    static let account = "api_key"

    func readKey() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    func writeKey(_ key: String) -> Bool {
        _ = deleteKey()
        guard let data = key.data(using: .utf8) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        if status != errSecSuccess {
            Bridge.log("GeminiApiKeyStore: Keychain write failed status=\(status)")
        }
        return status == errSecSuccess
    }

    @discardableResult
    func deleteKey() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
#endif

/// Runtime-only credentials. Status calls never expose key bytes to JavaScript.
final class GeminiApiKeyStore {
    enum KeySource: String, Equatable {
        case keychain = "keychain"
        case none = "none"
    }

    struct Status: Equatable {
        let configured: Bool
        let source: KeySource

        var dictionary: [String: Any] {
            [
                "configured": configured,
                "source": source.rawValue,
            ]
        }
    }

    static let shared = GeminiApiKeyStore()

    private let lock = NSLock()
    private let backing: GeminiApiKeyBackingStore

    init(backing: GeminiApiKeyBackingStore? = nil) {
        if let backing {
            self.backing = backing
        } else {
            #if os(iOS) && !targetEnvironment(macCatalyst)
            self.backing = KeychainGeminiApiKeyBackingStore()
            #else
            self.backing = InMemoryGeminiApiKeyBackingStore()
            #endif
        }
    }

    /// Resolves the active API key (`keychain > nil`). Never logs key bytes.
    func resolveKey() -> String? {
        resolveWithSource().key
    }

    /// Returns non-secret status (`configured` + `source`). Never exposes key bytes.
    func status() -> Status {
        let resolved = resolveWithSource()
        return Status(configured: resolved.key != nil, source: resolved.source)
    }

    /// Saves a trimmed key to Keychain, or deletes the Keychain entry if blank/placeholder.
    /// Returns the resulting non-secret status (`keychain` / `none`).
    @discardableResult
    func setKey(_ raw: String) -> Status {
        lock.lock()
        if let clean = GeminiTranslationConfig.sanitizedApiKey(raw) {
            _ = backing.writeKey(clean)
        } else {
            _ = backing.deleteKey()
        }
        lock.unlock()
        return status()
    }

    private func resolveWithSource() -> (key: String?, source: KeySource) {
        lock.lock()
        defer { lock.unlock() }
        if let kcKey = GeminiTranslationConfig.sanitizedApiKey(backing.readKey()) {
            return (kcKey, .keychain)
        }
        return (nil, .none)
    }
}

/// Lightweight shared `NWPathMonitor` snapshot so `probeLocalTranslation` can immediately
/// report `"gemini-offline"` for `tibetan_in` / `bo-IN` when the device is offline.
final class GeminiNetworkReachability {
    static let shared = GeminiNetworkReachability()

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.mentra.gemini-reachability")
    private var monitor: NWPathMonitor?
    private var satisfied = true

    var isOnline: Bool {
        ensureStarted()
        lock.lock()
        defer { lock.unlock() }
        return satisfied
    }

    private func ensureStarted() {
        lock.lock()
        guard monitor == nil else {
            lock.unlock()
            return
        }
        let m = NWPathMonitor()
        monitor = m
        lock.unlock()

        m.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.lock()
            self.satisfied = (path.status == .satisfied)
            self.lock.unlock()
        }
        m.start(queue: queue)
    }
}

// MARK: - Engine Mode, Language Normalization & API Key Resolution

/// Translation engine selection passed from the miniapp / engine bridge:
/// - `auto`: Gemini 4 Live Translate WS (`models/gemini-4-live-translate`) with automatic
///   in-Swift offline fallback to Apple `LocalTranslationPipeline` for Apple-supported targets.
/// - `tibetan_in`: Energy-based VAD phrase chunker + `models/gemini-4-hydrogen` REST
///   `generateContent` for spoken Tibetan (`bo -> zh-TW / en / *`), since Gemini Live
///   speech input LID does not include `bo`.
/// - `local`: Strictly on-device Apple Speech + Translation (`LocalTranslationPipeline`).
enum TranslationEngineMode: String, Equatable {
    case auto = "auto"
    case tibetanIn = "tibetan_in"
    case local = "local"

    static let capabilities = ["translationEngineSelection": true]

    init(wireValue: String?) {
        let normalized = (wireValue ?? "local")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        self = TranslationEngineMode(rawValue: normalized) ?? .local
    }
}

enum GeminiTranslationConfig {
    static let liveModel = "models/gemini-4-live-translate"
    static let tibetanRestModel = "models/gemini-4-hydrogen"
    static let liveEndpointHost = "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
    static let restEndpointBase = "https://generativelanguage.googleapis.com/v1beta"

    static func authorizedRequest(url: URL, apiKey: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        return request
    }

    /// Resolves the active Gemini API key (`Keychain > nil`).
    /// Never logs key bytes.
    static func resolvedApiKey() -> String? {
        GeminiApiKeyStore.shared.resolveKey()
    }

    static func sanitizedApiKey(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("$("), !trimmed.contains("$(") else {
            return nil
        }
        return trimmed
    }

    /// Maps subscribed BCP-47 wire tag (`"bo-IN"`, `"zh-TW"`, `"en-US"`, etc.) to the
    /// `translationConfig.targetLanguageCode` expected by Gemini 4 Live Translate.
    static func normalizeApiTargetLanguage(_ wireTag: String) -> String {
        let trimmed = wireTag
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
        guard !trimmed.isEmpty else { return "en-US" }
        let primary = trimmed.split(separator: "-").first.map { String($0).lowercased() } ?? ""
        if primary == "bo" {
            return "bo"
        }
        if let script = LocalTranslationLocales.chineseScript(trimmed) {
            return script == "hant" ? "zh-TW" : "zh-CN"
        }
        return trimmed
    }

    /// True if a wire tag targets Tibetan (`bo`, `bo-IN`, `bo-CN`).
    static func isTibetanLanguage(_ wireTag: String) -> Bool {
        let primary = wireTag
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .split(separator: "-")
            .first
            .map { String($0).lowercased() } ?? ""
        return primary == "bo"
    }

    /// Normalizes Gemini's `inputTranscription.languageCode` into a BCP-47 wire tag
    /// compatible with `TranslationController`'s `isSameLanguagePassthrough`.
    static func normalizeDetectedSourceLanguage(_ rawCode: String?) -> String {
        guard let rawCode else { return "auto" }
        let trimmed = rawCode
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
        guard !trimmed.isEmpty else { return "auto" }
        if let script = LocalTranslationLocales.chineseScript(trimmed) {
            return script == "hant" ? "zh-TW" : "zh-CN"
        }
        if isTibetanLanguage(trimmed) {
            return "bo-IN"
        }
        return LocalTranslationLocales.speechLocaleIdentifier(for: trimmed)
    }

    /// Natural-language target description for `tibetan_in` REST translation prompt.
    static func targetPromptDescription(for wireTag: String) -> String {
        let trimmed = wireTag
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
        if let script = LocalTranslationLocales.chineseScript(trimmed) {
            return script == "hant"
                ? "natural Taiwan Traditional Chinese (繁體中文, zh-TW)"
                : "natural Simplified Chinese (简体中文, zh-CN)"
        }
        let primary = trimmed.split(separator: "-").first.map { String($0).lowercased() } ?? ""
        switch primary {
        case "en": return "natural English"
        case "ja": return "natural Japanese"
        case "ko": return "natural Korean"
        case "fr": return "natural French"
        case "de": return "natural German"
        case "es": return "natural Spanish"
        case "hi": return "natural Hindi"
        case "bo": return "Tibetan (bo)"
        default: return "natural language (\(trimmed))"
        }
    }
}

// MARK: - Tibetan Cross-Script BPE Glitch Sanitizer

/// Removes rare stray cross-script BPE token glitches emitted by `g4lt` inside Tibetan
/// output (e.g. Ol Chiki `ᱤ`, Devanagari `श`, Armenian `բայց`, Cyrillic `нг`/`шту`,
/// or 1–2 char lowercase ASCII syllables embedded directly between Tibetan scalars like
/// `འཕriད་` / `མཐunཔའི་`), while preserving all Tibetan Unicode (`U+0F00..U+0FFF`), CJK,
/// digits, punctuation, and legitimate Latin proper nouns/acronyms (`"Example Name"`, `"AI"`).
enum GeminiTibetanSanitizer {
    static func sanitize(_ text: String, targetLanguage: String) -> String {
        guard GeminiTranslationConfig.isTibetanLanguage(targetLanguage) else {
            return text
        }
        guard !text.isEmpty else { return text }

        let scalars = Array(text.unicodeScalars)
        var kept: [UnicodeScalar] = []
        kept.reserveCapacity(scalars.count)

        var i = 0
        while i < scalars.count {
            let s = scalars[i]
            if isTibetan(s) || isCJKOrCommonPunctuationOrDigitOrSpace(s) {
                kept.append(s)
                i += 1
                continue
            }

            if isAsciiLetter(s) {
                // Collect contiguous ASCII letter run.
                let runStart = i
                while i < scalars.count && isAsciiLetter(scalars[i]) {
                    i += 1
                }
                let run = scalars[runStart ..< i]
                let prevIsTibetan = runStart > 0 && isTibetan(scalars[runStart - 1])
                let nextIsTibetan = i < scalars.count && isTibetan(scalars[i])
                let allLower = run.allSatisfy { $0.value >= 0x61 && $0.value <= 0x7A }
                // Drop 1–3 char lowercase ASCII BPE subword glitches sandwiched directly
                // inside a Tibetan syllable (e.g. `འཕriད་`, `མཐunཔའི་`).
                if prevIsTibetan && nextIsTibetan && allLower && run.count <= 3 {
                    continue
                }
                kept.append(contentsOf: run)
                continue
            }

            // Drop stray foreign-script scalars (Ol Chiki, Armenian, Cyrillic, Devanagari,
            // Arabic, etc.) that do not belong in Tibetan/CJK/Latin text.
            i += 1
        }

        // Collapse multiple spaces caused by stripped tokens without touching Tibetan tshegs.
        var out = ""
        out.reserveCapacity(kept.count)
        var lastWasSpace = false
        for s in kept {
            if s == " " {
                if !lastWasSpace {
                    out.unicodeScalars.append(s)
                    lastWasSpace = true
                }
            } else {
                out.unicodeScalars.append(s)
                lastWasSpace = false
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isTibetan(_ s: UnicodeScalar) -> Bool {
        s.value >= 0x0F00 && s.value <= 0x0FFF
    }

    private static func isAsciiLetter(_ s: UnicodeScalar) -> Bool {
        (s.value >= 0x41 && s.value <= 0x5A) || (s.value >= 0x61 && s.value <= 0x7A)
    }

    private static func isCJKOrCommonPunctuationOrDigitOrSpace(_ s: UnicodeScalar) -> Bool {
        let v = s.value
        // Whitespace / ASCII digits / ASCII punctuation
        if v == 0x20 || v == 0x0A || v == 0x09 { return true }
        if v >= 0x30 && v <= 0x39 { return true }
        if (v >= 0x21 && v <= 0x2F) || (v >= 0x3A && v <= 0x40) ||
            (v >= 0x5B && v <= 0x60) || (v >= 0x7B && v <= 0x7E) {
            return true
        }
        // General punctuation (smart quotes, em-dash, ellipsis)
        if v >= 0x2000 && v <= 0x206F { return true }
        // CJK symbols, punctuation, unified ideographs, fullwidth forms
        if (v >= 0x3000 && v <= 0x303F) ||
            (v >= 0x4E00 && v <= 0x9FFF) ||
            (v >= 0x3400 && v <= 0x4DBF) ||
            (v >= 0xFF00 && v <= 0xFFEF) {
            return true
        }
        return false
    }
}

// MARK: - Per-Turn Cumulative Accumulator (CaptionsFormatter Contract)

/// Accumulates token deltas from Gemini Live `inputTranscription` / `outputTranscription`
/// into cumulative per-utterance payloads compatible with `TranslationController` and
/// `CaptionsFormatter` (which replaces interim text on `isFinal: false` and appends
/// permanently on `isFinal: true`).
struct GeminiTurnAccumulator {
    struct Emission: Equatable {
        let utteranceId: String
        let text: String
        let originalText: String
        let isFinal: Bool
        let sourceLanguage: String
        let targetLanguage: String
        let provider: String

        func toEventDictionary() -> [String: Any] {
            [
                "text": text,
                "originalText": originalText,
                "isFinal": isFinal,
                "sourceLanguage": sourceLanguage,
                "targetLanguage": targetLanguage,
                "utteranceId": utteranceId,
                "provider": provider,
            ]
        }
    }

    static let maxTurnChars = 180
    private static let minSplitChars = 110
    private static let boundaryChars: Set<Character> = Set(["།", "༎", "。", ".", "?", "!", "？", "！"])

    let subscribedTarget: String
    let provider: String
    private(set) var currentUtteranceId: String
    private(set) var accOriginal: String = ""
    private(set) var accTranslation: String = ""
    private(set) var detectedSourceLanguage: String = "auto"

    private var turnSeq: Int = 0
    private let idPrefix: String

    init(subscribedTarget: String, provider: String = "gemini-live", idPrefix: String = "gl") {
        self.subscribedTarget = subscribedTarget
        self.provider = provider
        self.idPrefix = idPrefix
        self.currentUtteranceId = "\(idPrefix)-\(UUID().uuidString.prefix(8))-0"
    }

    private mutating func mintNextUtteranceId() {
        turnSeq += 1
        currentUtteranceId = "\(idPrefix)-\(UUID().uuidString.prefix(8))-\(turnSeq)"
    }

    mutating func appendInput(_ delta: String, languageCode: String? = nil) -> Emission? {
        if let languageCode, !languageCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            detectedSourceLanguage = GeminiTranslationConfig.normalizeDetectedSourceLanguage(languageCode)
        }
        guard !delta.isEmpty else { return nil }
        accOriginal += delta
        let cleanOriginal = accOriginal.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTranslation = GeminiTibetanSanitizer.sanitize(accTranslation, targetLanguage: subscribedTarget)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanOriginal.isEmpty || !cleanTranslation.isEmpty else { return nil }
        return Emission(
            utteranceId: currentUtteranceId,
            text: cleanTranslation,
            originalText: cleanOriginal,
            isFinal: false,
            sourceLanguage: detectedSourceLanguage,
            targetLanguage: subscribedTarget,
            provider: provider
        )
    }

    mutating func appendOutput(_ delta: String) -> [Emission] {
        guard !delta.isEmpty else { return [] }
        accTranslation += delta
        let cleanOriginal = accOriginal.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTranslation = GeminiTibetanSanitizer.sanitize(accTranslation, targetLanguage: subscribedTarget)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTranslation.isEmpty || !cleanOriginal.isEmpty else { return [] }

        // Safety flush: if a speaker talks continuously without a server turnComplete,
        // commit at a clean sentence boundary once past maxTurnChars (UTF-16 code units,
        // matching JS String.length across CJK, Latin, and stacked Tibetan clusters).
        if cleanTranslation.utf16.count >= Self.maxTurnChars,
           let splitIdx = findSentenceBoundary(in: cleanTranslation) {
            let committedText = String(cleanTranslation[...splitIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            let remainderText = String(cleanTranslation[cleanTranslation.index(after: splitIdx)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)

            var emissions: [Emission] = []
            if !committedText.isEmpty {
                emissions.append(Emission(
                    utteranceId: currentUtteranceId,
                    text: committedText,
                    originalText: cleanOriginal,
                    isFinal: true,
                    sourceLanguage: detectedSourceLanguage,
                    targetLanguage: subscribedTarget,
                    provider: provider
                ))
                accOriginal = ""
                accTranslation = remainderText
                mintNextUtteranceId()
                if !remainderText.isEmpty {
                    emissions.append(Emission(
                        utteranceId: currentUtteranceId,
                        text: remainderText,
                        originalText: "",
                        isFinal: false,
                        sourceLanguage: detectedSourceLanguage,
                        targetLanguage: subscribedTarget,
                        provider: provider
                    ))
                }
                return emissions
            }
        }

        return [Emission(
            utteranceId: currentUtteranceId,
            text: cleanTranslation,
            originalText: cleanOriginal,
            isFinal: false,
            sourceLanguage: detectedSourceLanguage,
            targetLanguage: subscribedTarget,
            provider: provider
        )]
    }

    mutating func completeTurn() -> Emission? {
        let cleanOriginal = accOriginal.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTranslation = GeminiTibetanSanitizer.sanitize(accTranslation, targetLanguage: subscribedTarget)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let uid = currentUtteranceId
        let srcLang = detectedSourceLanguage

        accOriginal = ""
        accTranslation = ""
        detectedSourceLanguage = "auto"
        mintNextUtteranceId()

        guard !cleanTranslation.isEmpty || !cleanOriginal.isEmpty else {
            return nil
        }
        return Emission(
            utteranceId: uid,
            text: cleanTranslation,
            originalText: cleanOriginal,
            isFinal: true,
            sourceLanguage: srcLang,
            targetLanguage: subscribedTarget,
            provider: provider
        )
    }

    private func findSentenceBoundary(in text: String) -> String.Index? {
        var lastBoundary: String.Index?
        var utf16Count = 0
        for idx in text.indices {
            let ch = text[idx]
            utf16Count += ch.utf16.count
            if utf16Count >= Self.minSplitChars && Self.boundaryChars.contains(ch) {
                lastBoundary = idx
            }
        }
        return lastBoundary
    }
}

// MARK: - Energy-Based VAD Phrase Chunker & WAV Encoder (for `tibetan_in`)

/// Slices a continuous 16 kHz mono Int16 LE PCM stream into voiced phrases suitable for
/// REST `generateContent` translation:
/// - 100 ms frames (`3,200` bytes).
/// - 200 ms pre-roll so leading Tibetan syllables are never clipped.
/// - ~500 ms trailing silence flush for snappy phrase turnaround.
/// - Minimum 0.5 s voiced speech so room clicks/coughs never trigger REST requests.
/// - Hard 4.5 s ceiling with 300 ms overlap into the next chunk for responsive continuous speech.
struct TibetanAudioVadChunker {
    static let sampleRate = 16_000
    static let frameSamples = 1_600 // 100 ms
    static let frameBytes = frameSamples * 2 // 3,200 bytes

    let onsetRmsThreshold: Double
    let preRollFrames: Int
    let trailingSilenceFrames: Int
    let minVoicedFrames: Int
    let maxChunkFrames: Int
    let overlapFrames: Int

    private var pendingBytes = Data()
    private var preRollRing: [Data] = []
    private var inSpeech = false
    private var chunkFrames: [Data] = []
    private var voicedCount = 0
    private var silentTail = 0

    init(
        onsetRmsThreshold: Double = 380.0,
        preRollFrames: Int = 2,
        trailingSilenceFrames: Int = 5,
        minVoicedFrames: Int = 5,
        maxChunkFrames: Int = 45,
        overlapFrames: Int = 3
    ) {
        self.onsetRmsThreshold = onsetRmsThreshold
        self.preRollFrames = max(0, preRollFrames)
        self.trailingSilenceFrames = max(1, trailingSilenceFrames)
        self.minVoicedFrames = max(1, minVoicedFrames)
        self.maxChunkFrames = max(minVoicedFrames + 1, maxChunkFrames)
        self.overlapFrames = max(0, min(overlapFrames, maxChunkFrames / 2))
    }

    mutating func append(pcm16le data: Data) -> [Data] {
        guard !data.isEmpty else { return [] }
        pendingBytes.append(data)
        var emitted: [Data] = []

        while pendingBytes.count >= Self.frameBytes {
            let frame = Data(pendingBytes.prefix(Self.frameBytes))
            pendingBytes.removeFirst(Self.frameBytes)
            if let chunk = processFrame(frame) {
                emitted.append(chunk)
            }
        }
        return emitted
    }

    mutating func flush() -> Data? {
        defer { resetState() }
        guard inSpeech, voicedCount >= minVoicedFrames, !chunkFrames.isEmpty else {
            return nil
        }
        return joinFrames(chunkFrames)
    }

    mutating func resetState() {
        pendingBytes.removeAll(keepingCapacity: true)
        preRollRing.removeAll(keepingCapacity: true)
        inSpeech = false
        chunkFrames.removeAll(keepingCapacity: true)
        voicedCount = 0
        silentTail = 0
    }

    private mutating func processFrame(_ frame: Data) -> Data? {
        let rms = Self.computeRms(frame)
        let isVoiced = rms >= onsetRmsThreshold

        if !inSpeech {
            if isVoiced {
                inSpeech = true
                chunkFrames = preRollRing
                chunkFrames.append(frame)
                preRollRing.removeAll(keepingCapacity: true)
                voicedCount = 1
                silentTail = 0
            } else if preRollFrames > 0 {
                preRollRing.append(frame)
                if preRollRing.count > preRollFrames {
                    preRollRing.removeFirst(preRollRing.count - preRollFrames)
                }
            }
            return nil
        }

        chunkFrames.append(frame)
        if isVoiced {
            voicedCount += 1
            silentTail = 0
        } else {
            silentTail += 1
        }

        if silentTail >= trailingSilenceFrames {
            let result: Data? = voicedCount >= minVoicedFrames ? joinFrames(chunkFrames) : nil
            inSpeech = false
            chunkFrames.removeAll(keepingCapacity: true)
            voicedCount = 0
            silentTail = 0
            return result
        }

        if chunkFrames.count >= maxChunkFrames {
            let result: Data? = voicedCount >= minVoicedFrames ? joinFrames(chunkFrames) : nil
            if overlapFrames > 0 && chunkFrames.count >= overlapFrames {
                let tail = Array(chunkFrames.suffix(overlapFrames))
                chunkFrames = tail
                voicedCount = tail.reduce(0) { $0 + (Self.computeRms($1) >= onsetRmsThreshold ? 1 : 0) }
                silentTail = 0
            } else {
                chunkFrames.removeAll(keepingCapacity: true)
                voicedCount = 0
                silentTail = 0
            }
            return result
        }

        return nil
    }

    private func joinFrames(_ frames: [Data]) -> Data {
        var out = Data(capacity: frames.count * Self.frameBytes)
        for f in frames { out.append(f) }
        return out
    }

    static func computeRms(_ pcm16le: Data) -> Double {
        let sampleCount = pcm16le.count / 2
        guard sampleCount > 0 else { return 0 }
        var sumSq: Double = 0
        pcm16le.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: Int16.self)
            for i in 0 ..< sampleCount {
                let s = Double(Int16(littleEndian: ptr[i]))
                sumSq += s * s
            }
        }
        return sqrt(sumSq / Double(sampleCount))
    }
}

enum WavEncoder {
    /// Wraps 16 kHz mono signed 16-bit LE PCM in a canonical 44-byte RIFF/WAVE header.
    static func encodePcm16Mono16k(_ pcm: Data, sampleRate: UInt32 = 16_000) -> Data {
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate: UInt32 = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign: UInt16 = channels * (bitsPerSample / 8)
        let dataSize = UInt32(pcm.count)
        let riffChunkSize = 36 &+ dataSize

        var wav = Data(capacity: 44 + pcm.count)
        wav.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendLE(&wav, riffChunkSize)
        wav.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        wav.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendLE(&wav, UInt32(16)) // PCM subchunk size
        appendLE(&wav, UInt16(1)) // AudioFormat = PCM
        appendLE(&wav, channels)
        appendLE(&wav, sampleRate)
        appendLE(&wav, byteRate)
        appendLE(&wav, blockAlign)
        appendLE(&wav, bitsPerSample)
        wav.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendLE(&wav, dataSize)
        wav.append(pcm)
        return wav
    }

    private static func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}

/// Ensures async REST responses for sequential VAD chunks are emitted strictly in speech order,
/// while letting failed/empty chunks advance the cursor without head-of-line stalling.
struct OrderedResultBuffer<Value> {
    private var nextSeq: Int = 1
    private var pending: [Int: Value?] = [:]

    mutating func reset() {
        nextSeq = 1
        pending.removeAll()
    }

    mutating func complete(seq: Int, value: Value?) -> [Value] {
        guard seq >= nextSeq else { return [] }
        pending[seq] = value
        var ready: [Value] = []
        while let entry = pending.removeValue(forKey: nextSeq) {
            if let v = entry {
                ready.append(v)
            }
            nextSeq += 1
        }
        return ready
    }
}

// MARK: - Live Gemini Translate Client (WS `auto` + REST `tibetan_in` + Offline Fallback)

@MainActor
final class GeminiLiveTranslateClient {
    struct TibetanRestResponse: Decodable {
        let bo: String?
        let translation: String?
    }

    private static let wsChunkBytes = 3_200 // 100 ms @ 16 kHz mono Int16
    private static let maxReconnectBackoffSec: TimeInterval = 10.0
    private static let maxInFlightRestRequests = 3

    var onEvent: (([String: Any]) -> Void)?
    /// Fired in `.auto` mode when offline / WS unavailable state flips so DeviceManager
    /// can seamlessly activate or deactivate Apple on-device `LocalTranslationPipeline`.
    var onFallbackStateChanged: ((Bool) -> Void)?

    /// Optional hook fired when `goAway` triggers proactive make-before-break resumption
    /// (passes `(timeLeft, resumeHandle)` for diagnostics & deterministic tests).
    var onProactiveGoAwayReconnect: ((String?, String?) -> Void)?

    private(set) var isActive = false
    private(set) var isUsingAppleFallback = false
    var isWebSocketReady: Bool { wsSetupComplete }
    var storedResumeHandle: String? { resumeHandle }
    var isProactiveRotationInFlight: Bool { pendingWsTask != nil }
    private(set) var activeEngine: TranslationEngineMode = .auto
    private(set) var subscribedTarget: String = "en-US"

    private var apiKey: String = ""
    private var sessionGeneration = 0

    // WS `auto` state (supports make-before-break proactive `goAway` rotation)
    private let urlSession: URLSession
    private var wsTask: URLSessionWebSocketTask?
    private var wsSetupComplete = false
    private var wsReceiveTask: Task<Void, Never>?
    private var pendingWsTask: URLSessionWebSocketTask?
    private var pendingWsReceiveTask: Task<Void, Never>?
    private var wsReconnectTask: Task<Void, Never>?
    private var wsFallbackDelayTask: Task<Void, Never>?
    private var wsReconnectAttempt = 0
    private var resumeHandle: String?
    private var wsPcmBuffer = Data()
    private var accumulator = GeminiTurnAccumulator(subscribedTarget: "en-US")

    // Network reachability (`NWPathMonitor`)
    private let pathMonitorQueue = DispatchQueue(label: "com.mentra.gemini-translate.network")
    private var pathMonitor: NWPathMonitor?
    private var networkSatisfied = true

    // REST `tibetan_in` state
    private var vadChunker = TibetanAudioVadChunker()
    private var restSeq = 0
    private var restOrdered = OrderedResultBuffer<[String: Any]>()
    private var restInFlight = 0
    private var restTasks: [Int: Task<Void, Never>] = [:]

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        config.waitsForConnectivity = false
        self.urlSession = URLSession(configuration: config)
    }

    /// Configure and start Gemini translation (`auto` WS or `tibetan_in` REST).
    /// Returns `true` if started; `false` if no valid API key or target was provided.
    @discardableResult
    func configure(
        engine: TranslationEngineMode,
        pairs: [[String: String]],
        apiKeyOverride: String? = nil
    ) -> Bool {
        shutdown()

        guard let key = GeminiTranslationConfig.sanitizedApiKey(apiKeyOverride)
            ?? GeminiTranslationConfig.resolvedApiKey()
        else {
            Bridge.log("GeminiTranslate: missing Easy2SeeGeminiApiKey; cannot start \(engine.rawValue)")
            return false
        }
        guard let firstTarget = pairs.compactMap({ $0["target"] }).first(where: { !$0.isEmpty }) else {
            Bridge.log("GeminiTranslate: empty pairs; cannot start")
            return false
        }

        sessionGeneration += 1
        apiKey = key
        activeEngine = engine
        subscribedTarget = firstTarget
        isActive = true
        wsReconnectAttempt = 0
        resumeHandle = nil
        wsPcmBuffer.removeAll(keepingCapacity: true)
        accumulator = GeminiTurnAccumulator(subscribedTarget: firstTarget, provider: "gemini-live")
        vadChunker.resetState()
        restSeq = 0
        restOrdered.reset()
        restInFlight = 0

        startNetworkMonitor(generation: sessionGeneration)

        switch engine {
        case .auto:
            Bridge.log("GeminiTranslate: starting live WS mode target=\(firstTarget) apiTarget=\(GeminiTranslationConfig.normalizeApiTargetLanguage(firstTarget))")
            connectWebSocket(generation: sessionGeneration)
        case .tibetanIn:
            Bridge.log("GeminiTranslate: starting tibetan_in REST mode model=\(GeminiTranslationConfig.tibetanRestModel) target=\(firstTarget)")
        case .local:
            shutdown()
            return false
        }
        return true
    }

    func acceptAudio(pcm16le data: Data) {
        guard isActive, !data.isEmpty else { return }
        switch activeEngine {
        case .auto:
            guard wsSetupComplete, let wsTask else { return }
            wsPcmBuffer.append(data)
            while wsPcmBuffer.count >= Self.wsChunkBytes {
                let chunk = Data(wsPcmBuffer.prefix(Self.wsChunkBytes))
                wsPcmBuffer.removeFirst(Self.wsChunkBytes)
                sendAudioChunkOverWS(chunk, task: wsTask, generation: sessionGeneration)
            }
        case .tibetanIn:
            let chunks = vadChunker.append(pcm16le: data)
            for chunk in chunks {
                enqueueTibetanRestChunk(chunk, generation: sessionGeneration)
            }
        case .local:
            break
        }
    }

    /// Flush any pending audio on stream end (primarily useful for deterministic CLI/tests
    /// and graceful shutdown).
    func flushPendingAudio() {
        guard isActive else { return }
        let gen = sessionGeneration
        switch activeEngine {
        case .auto:
            if wsSetupComplete, let wsTask {
                if !wsPcmBuffer.isEmpty {
                    let tail = wsPcmBuffer
                    wsPcmBuffer.removeAll(keepingCapacity: true)
                    sendAudioChunkOverWS(tail, task: wsTask, generation: gen)
                }
                let payload: [String: Any] = ["realtimeInput": ["audioStreamEnd": true]]
                if let jsonData = try? JSONSerialization.data(withJSONObject: payload),
                   let str = String(data: jsonData, encoding: .utf8) {
                    wsTask.send(.string(str)) { _ in }
                }
            }
        case .tibetanIn:
            if let chunk = vadChunker.flush() {
                enqueueTibetanRestChunk(chunk, generation: gen)
            }
        case .local:
            break
        }
    }

    func shutdown() {
        sessionGeneration += 1
        isActive = false
        stopNetworkMonitor()
        wsReconnectTask?.cancel()
        wsReconnectTask = nil
        wsFallbackDelayTask?.cancel()
        wsFallbackDelayTask = nil
        wsReceiveTask?.cancel()
        wsReceiveTask = nil
        wsTask?.cancel(with: .normalClosure, reason: nil)
        wsTask = nil
        pendingWsReceiveTask?.cancel()
        pendingWsReceiveTask = nil
        pendingWsTask?.cancel(with: .normalClosure, reason: nil)
        pendingWsTask = nil
        wsSetupComplete = false
        wsPcmBuffer.removeAll(keepingCapacity: false)
        resumeHandle = nil

        for (_, task) in restTasks { task.cancel() }
        restTasks.removeAll()
        restInFlight = 0
        vadChunker.resetState()
        restOrdered.reset()

        if isUsingAppleFallback {
            isUsingAppleFallback = false
            onFallbackStateChanged?(false)
        }
    }

    // MARK: - Network Monitoring & Automatic Offline Fallback

    private func startNetworkMonitor(generation: Int) {
        stopNetworkMonitor()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = (path.status == .satisfied)
            Task { @MainActor [weak self] in
                guard let self, self.isActive, self.sessionGeneration == generation else { return }
                let wasSatisfied = self.networkSatisfied
                self.networkSatisfied = satisfied
                if !satisfied {
                    Bridge.log("GeminiTranslate: network offline; enabling fallback if supported")
                    self.setAppleFallback(true)
                } else if !wasSatisfied && satisfied && self.activeEngine == .auto {
                    Bridge.log("GeminiTranslate: network restored; reconnecting live WS")
                    self.wsReconnectAttempt = 0
                    self.wsReconnectTask?.cancel()
                    self.wsReconnectTask = nil
                    if !self.wsSetupComplete {
                        self.connectWebSocket(generation: generation)
                    }
                }
            }
        }
        monitor.start(queue: pathMonitorQueue)
        pathMonitor = monitor
    }

    private func stopNetworkMonitor() {
        pathMonitor?.cancel()
        pathMonitor = nil
    }

    private func setAppleFallback(_ enabled: Bool) {
        guard activeEngine == .auto else { return }
        // Apple Translation does not support Tibetan targets.
        if enabled && GeminiTranslationConfig.isTibetanLanguage(subscribedTarget) {
            return
        }
        guard isUsingAppleFallback != enabled else { return }
        isUsingAppleFallback = enabled
        Bridge.log("GeminiTranslate: Apple offline fallback active=\(enabled)")
        onFallbackStateChanged?(enabled)
    }

    // MARK: - WebSocket Live Translate (`auto`)

    private func connectWebSocket(generation: Int) {
        guard isActive, sessionGeneration == generation, activeEngine == .auto else { return }
        wsReceiveTask?.cancel()
        wsReceiveTask = nil
        wsTask?.cancel(with: .normalClosure, reason: nil)
        wsTask = nil
        pendingWsReceiveTask?.cancel()
        pendingWsReceiveTask = nil
        pendingWsTask?.cancel(with: .normalClosure, reason: nil)
        pendingWsTask = nil
        wsSetupComplete = false

        guard let url = URL(string: GeminiTranslationConfig.liveEndpointHost) else {
            Bridge.log("GeminiTranslate: failed to construct WS endpoint URL")
            setAppleFallback(true)
            return
        }

        let request = GeminiTranslationConfig.authorizedRequest(url: url, apiKey: apiKey)
        let task = urlSession.webSocketTask(with: request)
        wsTask = task
        task.resume()

        // If WS setup hasn't completed within 3s, enable Apple offline fallback seamlessly
        // while continuing to reconnect in the background.
        wsFallbackDelayTask?.cancel()
        wsFallbackDelayTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, !Task.isCancelled, self.isActive, self.sessionGeneration == generation else { return }
            if !self.wsSetupComplete {
                self.setAppleFallback(true)
            }
        }

        sendSetupMessage(on: task, generation: generation)
        wsReceiveTask = startReceiveLoop(on: task, generation: generation)
    }

    /// Make-before-break proactive session rotation triggered by server `goAway`:
    /// opens a fresh resumed WebSocket while the active socket stays live, then swaps
    /// atomically as soon as the standby socket receives `setupComplete`.
    private func startProactiveRotation(generation: Int) {
        guard isActive, sessionGeneration == generation, activeEngine == .auto else { return }
        guard pendingWsTask == nil else { return }
        guard let url = URL(string: GeminiTranslationConfig.liveEndpointHost) else {
            return
        }

        let request = GeminiTranslationConfig.authorizedRequest(url: url, apiKey: apiKey)
        let standbyTask = urlSession.webSocketTask(with: request)
        pendingWsTask = standbyTask
        standbyTask.resume()
        sendSetupMessage(on: standbyTask, generation: generation)
        pendingWsReceiveTask = startReceiveLoop(on: standbyTask, generation: generation)
    }

    nonisolated static func setupMessage(targetWireTag: String, resumeHandle: String?) -> [String: Any] {
        let apiTarget = GeminiTranslationConfig.normalizeApiTargetLanguage(targetWireTag)
        var resumption: [String: Any] = [:]
        if let resumeHandle, !resumeHandle.isEmpty {
            resumption["handle"] = resumeHandle
        }
        return [
            "setup": [
                "model": GeminiTranslationConfig.liveModel,
                // models/gemini-4-live-translate accepts AUDIO only; outputAudioTranscription
                // delivers the text and raw modelTurn audio frames are ignored.
                "generationConfig": [
                    "responseModalities": ["AUDIO"],
                    "translationConfig": [
                        "targetLanguageCode": apiTarget,
                        "echoTargetLanguage": true,
                    ],
                ],
                "inputAudioTranscription": [String: Any](),
                "outputAudioTranscription": [String: Any](),
                "sessionResumption": resumption,
            ],
        ]
    }

    private func sendSetupMessage(on task: URLSessionWebSocketTask, generation: Int) {
        let setup = Self.setupMessage(targetWireTag: subscribedTarget, resumeHandle: resumeHandle)
        guard let jsonData = try? JSONSerialization.data(withJSONObject: setup),
              let jsonText = String(data: jsonData, encoding: .utf8)
        else { return }

        task.send(.string(jsonText)) { [weak self] error in
            if let error {
                Task { @MainActor [weak self] in
                    guard let self, self.isActive, self.sessionGeneration == generation else { return }
                    Bridge.log("GeminiTranslate: WS setup send error: (details withheld)")
                    self.handleSocketFailure(task: task, generation: generation)
                }
            }
        }
    }

    private func sendAudioChunkOverWS(_ chunk: Data, task: URLSessionWebSocketTask, generation: Int) {
        let payload: [String: Any] = [
            "realtimeInput": [
                "audio": [
                    "mimeType": "audio/pcm;rate=16000",
                    "data": chunk.base64EncodedString(),
                ],
            ],
        ]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload),
              let jsonText = String(data: jsonData, encoding: .utf8)
        else { return }

        task.send(.string(jsonText)) { [weak self] error in
            if let error {
                Task { @MainActor [weak self] in
                    guard let self, self.isActive, self.sessionGeneration == generation, self.wsTask === task else { return }
                    Bridge.log("GeminiTranslate: WS audio send error: (details withheld)")
                    self.handleSocketFailure(task: task, generation: generation)
                }
            }
        }
    }

    private func startReceiveLoop(on task: URLSessionWebSocketTask, generation: Int) -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.isActive, self.sessionGeneration == generation,
                      (self.wsTask === task || self.pendingWsTask === task)
                else {
                    return
                }
                do {
                    let message = try await task.receive()
                    guard self.isActive, self.sessionGeneration == generation,
                          (self.wsTask === task || self.pendingWsTask === task)
                    else {
                        return
                    }
                    switch message {
                    case .string(let text):
                        if let data = text.data(using: .utf8) {
                            self.handleWebSocketMessageData(data, fromStandby: self.pendingWsTask === task, generation: generation)
                        }
                    case .data(let data):
                        self.handleWebSocketMessageData(data, fromStandby: self.pendingWsTask === task, generation: generation)
                    @unknown default:
                        break
                    }
                } catch {
                    guard !Task.isCancelled, self.isActive, self.sessionGeneration == generation,
                          (self.wsTask === task || self.pendingWsTask === task)
                    else {
                        return
                    }
                    let closeCode = task.closeCode.rawValue
                    let closeReason = self.sanitizedCloseReason(task.closeReason)
                    Bridge.log("GeminiTranslate: WS receive closed/error closeCode=\(closeCode) reason=\(closeReason)")
                    // Drop any stored resumption handle after a server policy/inactivity close (1007/1008)
                    // so the reconnect starts a fresh session cleanly.
                    if closeCode == 1007 || closeCode == 1008 {
                        self.resumeHandle = nil
                    }
                    self.handleSocketFailure(task: task, generation: generation)
                    return
                }
            }
        }
    }

    /// Keep server close diagnostics single-line, bounded, and guaranteed free of API key bytes.
    private func sanitizedCloseReason(_ data: Data?) -> String {
        guard let data, var text = String(data: data, encoding: .utf8) else { return "" }
        if !apiKey.isEmpty {
            text = text.replacingOccurrences(of: apiKey, with: "[redacted]")
        }
        let collapsed = text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return String(collapsed.prefix(400))
    }

    /// Exposed internally for unit testing server messages (`sessionResumptionUpdate`,
    /// `goAway` make-before-break rotation, `setupComplete`, `serverContent`) deterministically.
    func injectServerMessageForTesting(_ jsonObject: [String: Any], fromStandby: Bool = false) {
        guard let data = try? JSONSerialization.data(withJSONObject: jsonObject) else { return }
        handleWebSocketMessageData(data, fromStandby: fromStandby, generation: sessionGeneration)
    }

    private func handleWebSocketMessageData(_ data: Data, fromStandby: Bool, generation: Int) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

        if obj["setupComplete"] != nil {
            if fromStandby, let standby = pendingWsTask {
                // Atomic make-before-break swap: promote standby to active before closing old socket!
                let oldReceive = wsReceiveTask
                let oldTask = wsTask
                wsTask = standby
                wsReceiveTask = pendingWsReceiveTask
                pendingWsTask = nil
                pendingWsReceiveTask = nil
                wsSetupComplete = true
                wsReconnectAttempt = 0
                wsFallbackDelayTask?.cancel()
                wsFallbackDelayTask = nil
                setAppleFallback(false)
                oldReceive?.cancel()
                oldTask?.cancel(with: .normalClosure, reason: nil)
                Bridge.log("GeminiTranslate: proactive goAway session swap complete target=\(subscribedTarget)")
                return
            }

            wsSetupComplete = true
            wsReconnectAttempt = 0
            wsFallbackDelayTask?.cancel()
            wsFallbackDelayTask = nil
            setAppleFallback(false)
            Bridge.log("GeminiTranslate: WS setupComplete target=\(subscribedTarget)")
            return
        }

        if let resumption = obj["sessionResumptionUpdate"] as? [String: Any],
           let resumable = resumption["resumable"] as? Bool, resumable,
           let newHandle = resumption["newHandle"] as? String, !newHandle.isEmpty {
            resumeHandle = newHandle
        }

        if let goAway = obj["goAway"] {
            // Ignore duplicate goAway on a standby socket.
            guard !fromStandby else { return }
            let timeLeft = (goAway as? [String: Any])?["timeLeft"] as? String
            Bridge.log("GeminiTranslate: WS goAway received (timeLeft=\(timeLeft ?? "unknown"), hasHandle=\(resumeHandle != nil)); opening resumed WS proactively")
            if let finalEmission = accumulator.completeTurn() {
                onEvent?(finalEmission.toEventDictionary())
            }
            onProactiveGoAwayReconnect?(timeLeft, resumeHandle)
            if networkSatisfied {
                startProactiveRotation(generation: generation)
            } else {
                handleWebSocketDisconnect(generation: generation, immediate: true)
            }
            return
        }

        // Only process transcription content from the active socket.
        guard !fromStandby, let sc = obj["serverContent"] as? [String: Any] else { return }

        if let inputTx = sc["inputTranscription"] as? [String: Any] {
            let delta = inputTx["text"] as? String ?? ""
            let lang = inputTx["languageCode"] as? String
            if let emission = accumulator.appendInput(delta, languageCode: lang) {
                onEvent?(emission.toEventDictionary())
            }
        }

        if let outputTx = sc["outputTranscription"] as? [String: Any],
           let delta = outputTx["text"] as? String, !delta.isEmpty {
            for emission in accumulator.appendOutput(delta) {
                onEvent?(emission.toEventDictionary())
            }
        }

        let turnComplete = (sc["turnComplete"] as? Bool) == true
        let interrupted = (sc["interrupted"] as? Bool) == true
        if turnComplete || interrupted {
            if let finalEmission = accumulator.completeTurn() {
                onEvent?(finalEmission.toEventDictionary())
            }
        }
    }

    private func handleSocketFailure(task: URLSessionWebSocketTask, generation: Int) {
        guard isActive, sessionGeneration == generation, activeEngine == .auto else { return }
        if pendingWsTask === task {
            // Standby proactive handshake failed; clear standby and let active socket keep running
            // (or trigger backoff reconnect if active socket already closed).
            pendingWsReceiveTask?.cancel()
            pendingWsReceiveTask = nil
            pendingWsTask?.cancel(with: .goingAway, reason: nil)
            pendingWsTask = nil
            if wsTask == nil {
                handleWebSocketDisconnect(generation: generation)
            }
            return
        }
        if wsTask === task {
            if pendingWsTask != nil {
                // Active socket closed while standby proactive handshake is already in flight:
                // tear down only the old socket and let standby take over on setupComplete.
                wsSetupComplete = false
                wsReceiveTask?.cancel()
                wsReceiveTask = nil
                wsTask?.cancel(with: .goingAway, reason: nil)
                wsTask = nil
                if let finalEmission = accumulator.completeTurn() {
                    onEvent?(finalEmission.toEventDictionary())
                }
                return
            }
            handleWebSocketDisconnect(generation: generation)
        }
    }

    private func handleWebSocketDisconnect(generation: Int, immediate: Bool = false) {
        guard isActive, sessionGeneration == generation, activeEngine == .auto else { return }
        wsSetupComplete = false
        wsTask?.cancel(with: .goingAway, reason: nil)
        wsTask = nil
        wsReceiveTask?.cancel()
        wsReceiveTask = nil

        if let finalEmission = accumulator.completeTurn() {
            onEvent?(finalEmission.toEventDictionary())
        }

        wsReconnectAttempt += 1
        if !networkSatisfied || wsReconnectAttempt >= 2 {
            setAppleFallback(true)
        }

        wsReconnectTask?.cancel()
        let delay: TimeInterval = immediate
            ? 0.1
            : min(0.5 * pow(2.0, Double(max(0, wsReconnectAttempt - 1))), Self.maxReconnectBackoffSec)
        Bridge.log("GeminiTranslate: scheduling WS reconnect attempt=\(wsReconnectAttempt) in \(String(format: "%.1f", delay))s")
        wsReconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled, self.isActive, self.sessionGeneration == generation else { return }
            self.wsReconnectTask = nil
            if self.networkSatisfied {
                self.connectWebSocket(generation: generation)
            }
        }
    }

    // MARK: - REST Tibetan Input (`tibetan_in` -> `models/gemini-4-hydrogen`)

    private func enqueueTibetanRestChunk(_ pcm: Data, generation: Int) {
        guard isActive, sessionGeneration == generation, activeEngine == .tibetanIn else { return }
        if restInFlight >= Self.maxInFlightRestRequests {
            Bridge.log("GeminiTranslate: tibetan_in backpressure (\(restInFlight) in-flight); dropping stale chunk")
            return
        }

        restSeq += 1
        let seq = restSeq
        let target = subscribedTarget
        let key = apiKey
        let wavData = WavEncoder.encodePcm16Mono16k(pcm)
        restInFlight += 1

        let task = Task { @MainActor [weak self] in
            let eventDict = await Self.performTibetanRestRequest(
                wavData: wavData,
                targetWireTag: target,
                apiKey: key,
                seq: seq,
                session: self?.urlSession ?? .shared
            )
            guard let self, !Task.isCancelled, self.isActive, self.sessionGeneration == generation else { return }
            self.restTasks.removeValue(forKey: seq)
            self.restInFlight = max(0, self.restInFlight - 1)
            for readyEvent in self.restOrdered.complete(seq: seq, value: eventDict) {
                self.onEvent?(readyEvent)
            }
        }
        restTasks[seq] = task
    }

    /// Exposed internally so tests can await completion of all in-flight REST requests cleanly.
    func waitForInFlightRestRequests() async {
        while !restTasks.isEmpty {
            let current = Array(restTasks.values)
            for t in current {
                await t.value
            }
        }
    }

    private static func performTibetanRestRequest(
        wavData: Data,
        targetWireTag: String,
        apiKey: String,
        seq: Int,
        session: URLSession
    ) async -> [String: Any]? {
        guard let url = URL(
            string: "\(GeminiTranslationConfig.restEndpointBase)/\(GeminiTranslationConfig.tibetanRestModel):generateContent"
        ) else {
            return nil
        }

        let targetDesc = GeminiTranslationConfig.targetPromptDescription(for: targetWireTag)
        let prompt = """
        Transcribe this spoken Tibetan (bo) audio accurately into Tibetan Unicode script and translate it into \(targetDesc). If the audio contains only silence or non-speech background noise, return empty strings for both fields. Return strictly valid JSON with keys "bo" and "translation".
        """

        let body: [String: Any] = [
            "contents": [
                [
                    "parts": [
                        ["text": prompt],
                        [
                            "inline_data": [
                                "mime_type": "audio/wav",
                                "data": wavData.base64EncodedString(),
                            ],
                        ],
                    ],
                ],
            ],
            "generationConfig": [
                "temperature": 0,
                "responseMimeType": "application/json",
                "responseSchema": [
                    "type": "OBJECT",
                    "properties": [
                        "bo": ["type": "STRING"],
                        "translation": ["type": "STRING"],
                    ],
                    "required": ["bo", "translation"],
                ],
                "thinkingConfig": [
                    "thinkingBudget": 0,
                ],
            ],
        ]

        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var req = GeminiTranslationConfig.authorizedRequest(url: url, apiKey: apiKey)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = bodyData
        req.timeoutInterval = 18

        do {
            let (data, response) = try await session.data(for: req)
            if let http = response as? HTTPURLResponse, !(200 ... 299).contains(http.statusCode) {
                Bridge.log("GeminiTranslate: tibetan_in HTTP status=\(http.statusCode) seq=\(seq)")
                return nil
            }
            guard let parsed = parseTibetanRestResponse(data) else {
                return nil
            }
            let bo = parsed.bo.trimmingCharacters(in: .whitespacesAndNewlines)
            let translation = parsed.translation.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bo.isEmpty || !translation.isEmpty else { return nil }
            let finalText = translation.isEmpty ? bo : translation
            return [
                "text": finalText,
                "originalText": bo,
                "isFinal": true,
                "sourceLanguage": "bo",
                "targetLanguage": targetWireTag,
                "utteranceId": "gt-\(seq)-\(UUID().uuidString.prefix(8))",
                "provider": "gemini-tibetan-in",
            ]
        } catch {
            Bridge.log("GeminiTranslate: tibetan_in request error seq=\(seq): (details withheld)")
            return nil
        }
    }

    nonisolated static func parseTibetanRestResponse(_ data: Data) -> (bo: String, translation: String)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              let text = parts.first?["text"] as? String
        else { return nil }

        // Strip markdown code fences if a model ever wraps JSON.
        var jsonStr = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if jsonStr.hasPrefix("```") {
            if let firstNewline = jsonStr.firstIndex(of: "\n") {
                jsonStr = String(jsonStr[jsonStr.index(after: firstNewline)...])
            }
            if jsonStr.hasSuffix("```") {
                jsonStr = String(jsonStr.dropLast(3))
            }
            jsonStr = jsonStr.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let innerData = jsonStr.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(TibetanRestResponse.self, from: innerData)
        else { return nil }
        return (decoded.bo ?? "", decoded.translation ?? "")
    }
}
