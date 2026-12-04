import Foundation

enum DuoStudioFormatting {
    /// Split a sentence at `spokenChars` (UTF-16 code unit offset from JS `.length`, clamped cleanly).
    static func splitSpoken(_ sentence: String, spokenChars: Int) -> (spoken: String, unsaid: String) {
        let utf16 = sentence.utf16
        let clamped = max(0, min(spokenChars, utf16.count))
        guard clamped > 0 else { return ("", sentence) }
        guard clamped < utf16.count else { return (sentence, "") }
        let idx16 = utf16.index(utf16.startIndex, offsetBy: clamped)
        if let charIdx = idx16.samePosition(in: sentence) {
            return (String(sentence[..<charIdx]), String(sentence[charIdx...]))
        }
        let prev16 = utf16.index(before: idx16)
        let charIdx = prev16.samePosition(in: sentence) ?? sentence.startIndex
        return (String(sentence[..<charIdx]), String(sentence[charIdx...]))
    }

    /// Canonicalize a BCP-47 speech locale for SpeechBiasStore bucket lookup
    /// (`nil`/`""` -> `zh-TW`, `"en"`/`"en_US"` -> `"en-US"`, etc.).
    static func canonicalSpeechLocale(_ raw: String?) -> (key: String, identifier: String) {
        let trimmed = (raw ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
        let base = trimmed.isEmpty ? "zh-TW" : trimmed
        let resolved = LocalTranslationLocales.speechLocaleIdentifier(for: base)
        return (resolved.lowercased(), resolved)
    }

}

struct SpeechBiasLocaleBucketStore {
    struct Bucket {
        var localeIdentifier: String
        var hotwords: [String] = []
        var activePhrases: [String] = []
        var lastSignature: String = ""
    }

    struct ConfigureResult: Equatable {
        let changed: Bool
        let key: String
        let localeIdentifier: String
        let hotwords: [String]
        let phrases: [String]
    }

    private var buckets: [String: Bucket] = [:]

    mutating func configure(hotwords: [String], phrases: [String], locale: String? = nil) -> ConfigureResult {
        let canonical = DuoStudioFormatting.canonicalSpeechLocale(locale)
        let cleanHotwords = Self.dedupeNonEmpty(hotwords)
        let cleanPhrases = Self.dedupeNonEmpty(phrases)
        var bucket = buckets[canonical.key] ?? Bucket(localeIdentifier: canonical.identifier)
        bucket.localeIdentifier = canonical.identifier
        bucket.hotwords = cleanHotwords
        // Reset active window when switching speeches within the same locale so stale
        // phrases from a prior English speech don't linger in contextualStrings.
        bucket.activePhrases = Array(cleanPhrases.prefix(6))
        let signature = "\(canonical.key):\(cleanHotwords.count):\(cleanPhrases.count):\(cleanHotwords.prefix(4).joined(separator: "|")):\(cleanPhrases.first ?? ""):\(cleanPhrases.last ?? "")"
        let changed = signature != bucket.lastSignature
        if changed {
            bucket.lastSignature = signature
        }
        buckets[canonical.key] = bucket
        return ConfigureResult(
            changed: changed,
            key: canonical.key,
            localeIdentifier: canonical.identifier,
            hotwords: cleanHotwords,
            phrases: cleanPhrases
        )
    }

    mutating func updateWindow(phrases: [String], locale: String? = nil) {
        let canonical = DuoStudioFormatting.canonicalSpeechLocale(locale)
        var bucket = buckets[canonical.key] ?? Bucket(localeIdentifier: canonical.identifier)
        bucket.activePhrases = Array(Self.dedupeNonEmpty(phrases).prefix(8))
        buckets[canonical.key] = bucket
    }

    func contextualStrings(for locale: String? = nil) -> [String] {
        let canonical = DuoStudioFormatting.canonicalSpeechLocale(locale)
        guard let bucket = buckets[canonical.key] else { return [] }
        // Upcoming sentences first for highest relevance, followed by speech hotwords.
        return Array(Self.dedupeNonEmpty(bucket.activePhrases + bucket.hotwords).prefix(60))
    }

    func hotwords(for locale: String? = nil) -> [String] {
        let canonical = DuoStudioFormatting.canonicalSpeechLocale(locale)
        return buckets[canonical.key]?.hotwords ?? []
    }

    func activePhrases(for locale: String? = nil) -> [String] {
        let canonical = DuoStudioFormatting.canonicalSpeechLocale(locale)
        return buckets[canonical.key]?.activePhrases ?? []
    }

    static func dedupeNonEmpty(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in items {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                out.append(trimmed)
            }
        }
        return out
    }
}
