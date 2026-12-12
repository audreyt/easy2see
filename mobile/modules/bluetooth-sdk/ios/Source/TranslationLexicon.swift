import Foundation

/**
 * User-editable name glossary for offline English → Traditional Chinese
 * translation (`translation-lexicon.txt`, shared with Android).
 *
 * One `source => translation` entry per line. Blank lines, CRLF, one initial
 * BOM and whole-line `#` comments are ignored. Both sides are trimmed and
 * the source's whitespace is normalized to single spaces. Missing or extra
 * `=>` delimiters, empty fields, NUL bytes, duplicate sources (ignoring case
 * and spacing) and inputs over 64 KiB of UTF-8 are rejected. A blank or
 * comment-only lexicon is valid and disables every term; on any other error
 * the last valid glossary stays in effect.
 *
 * Matching is longest-first and whole-name, case-insensitive, with flexible
 * whitespace between name words, and every source revision is matched from
 * scratch — so a partial "Tenzin" later corrected by ASR to
 * "Tenzin Yangtso" promotes to the longer entry. Names in a sentence are
 * masked as `[NAME_0]`, `[NAME_1]`, ... for the translator and restored
 * only when every placeholder survives exactly once; otherwise only the
 * intervening segments are translated and the exact translations are
 * spliced in. A standalone name is its exact translation, with no
 * translator call. Lexicon text is user content: it is never logged.
 */
enum TranslationLexiconError: Error, Equatable, LocalizedError {
    case tooLarge
    case invalidUTF8
    case containsNUL
    case missingDelimiter(line: Int)
    case extraDelimiter(line: Int)
    case emptySource(line: Int)
    case emptyTranslation(line: Int)
    case duplicateSource(line: Int)

    var errorDescription: String? {
        switch self {
        case .tooLarge:
            "Translation lexicon exceeds 64 KiB"
        case .invalidUTF8:
            "Translation lexicon is not valid UTF-8"
        case .containsNUL:
            "Translation lexicon contains a NUL byte"
        case let .missingDelimiter(line):
            "Translation lexicon line \(line): missing \"=>\""
        case let .extraDelimiter(line):
            "Translation lexicon line \(line): multiple \"=>\""
        case let .emptySource(line):
            "Translation lexicon line \(line): empty source"
        case let .emptyTranslation(line):
            "Translation lexicon line \(line): empty translation"
        case let .duplicateSource(line):
            "Translation lexicon line \(line): duplicate source"
        }
    }
}

struct TranslationLexicon: Equatable {
    struct Entry: Equatable {
        /// Whitespace-normalized (single spaces), original case preserved.
        let source: String
        let translation: String
    }

    let entries: [Entry]
    private let preparedEntries: [PreparedEntry]

    static let maxUTF8Bytes = 64 * 1024

    init(entries: [Entry] = []) {
        self.entries = entries
        preparedEntries = entries
            .map { entry in
                PreparedEntry(
                    translation: entry.translation,
                    words: entry.source.split(separator: " ").map { word in
                        word.map { $0.lowercased() }
                    },
                    characterCount: entry.source.count
                )
            }
            .sorted { lhs, rhs in
                if lhs.characterCount != rhs.characterCount {
                    return lhs.characterCount > rhs.characterCount
                }
                return lhs.translation < rhs.translation
            }
    }

    static func == (lhs: TranslationLexicon, rhs: TranslationLexicon) -> Bool {
        lhs.entries == rhs.entries
    }

    func formattedText() -> String {
        guard !entries.isEmpty else { return "" }
        return entries.map { "\($0.source) => \($0.translation)" }.joined(separator: "\n") + "\n"
    }

    // MARK: - Parsing

    static func parse(_ text: String) throws -> TranslationLexicon {
        try parse(data: Data(text.utf8))
    }

    static func parse(data: Data) throws -> TranslationLexicon {
        guard data.count <= maxUTF8Bytes else { throw TranslationLexiconError.tooLarge }
        guard !data.contains(0) else { throw TranslationLexiconError.containsNUL }
        guard var text = String(data: data, encoding: .utf8) else {
            throw TranslationLexiconError.invalidUTF8
        }
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }

        var entries: [Entry] = []
        var seen = Set<String>()
        for (offset, rawLine) in splitLines(text).enumerated() {
            let line = offset + 1
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }

            let parts = trimmed.components(separatedBy: "=>")
            guard parts.count == 2 else {
                throw parts.count == 1
                    ? TranslationLexiconError.missingDelimiter(line: line)
                    : TranslationLexiconError.extraDelimiter(line: line)
            }
            let source = normalizeWhitespace(parts[0])
            guard !source.isEmpty else { throw TranslationLexiconError.emptySource(line: line) }
            let translation = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !translation.isEmpty else {
                throw TranslationLexiconError.emptyTranslation(line: line)
            }
            guard seen.insert(source.lowercased()).inserted else {
                throw TranslationLexiconError.duplicateSource(line: line)
            }
            entries.append(Entry(source: source, translation: translation))
        }
        let lexicon = TranslationLexicon(entries: entries)
        guard Data(lexicon.formattedText().utf8).count <= maxUTF8Bytes else {
            throw TranslationLexiconError.tooLarge
        }
        return lexicon
    }

    /// Splits on CRLF, LF or CR. Scalar-based because `"\r\n"` is a single
    /// grapheme cluster and never equals `"\r"` as a `Character`. A trailing
    /// terminator yields a final empty line, skipped as blank.
    private static func splitLines(_ text: String) -> [String] {
        var lines: [String] = []
        var current = ""
        var previousWasCR = false
        for scalar in text.unicodeScalars {
            if scalar == "\r" {
                lines.append(current)
                current = ""
                previousWasCR = true
            } else if scalar == "\n" {
                if !previousWasCR {
                    lines.append(current)
                    current = ""
                }
                previousWasCR = false
            } else {
                previousWasCR = false
                current.unicodeScalars.append(scalar)
            }
        }
        lines.append(current)
        return lines
    }

    static func normalizeWhitespace(_ value: String) -> String {
        value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    // MARK: - Matching

    private struct PreparedEntry {
        let translation: String
        /// Lowercased characters per source word.
        let words: [[String]]
        let characterCount: Int
    }

    private struct NameMatch {
        let start: Int
        let end: Int
        let translation: String
    }

    private func findMatches(in text: String) -> [NameMatch] {
        let chars = Array(text)
        func blocksBoundary(_ ch: Character) -> Bool {
            ch.isLetter || ch.isNumber || ch == "_"
        }
        func matchEnd(of entry: PreparedEntry, at start: Int) -> Int? {
            var pos = start
            for (wordIndex, word) in entry.words.enumerated() {
                if wordIndex > 0 {
                    guard pos < chars.count, chars[pos].isWhitespace else { return nil }
                    while pos < chars.count, chars[pos].isWhitespace { pos += 1 }
                }
                for expected in word {
                    guard pos < chars.count, chars[pos].lowercased() == expected else { return nil }
                    pos += 1
                }
            }
            return pos
        }

        var matches: [NameMatch] = []
        var i = 0
        while i < chars.count {
            if i > 0, blocksBoundary(chars[i - 1]) {
                i += 1
                continue
            }
            var matched: NameMatch?
            for entry in preparedEntries {
                guard let end = matchEnd(of: entry, at: i) else { continue }
                if end < chars.count, blocksBoundary(chars[end]) { continue }
                matched = NameMatch(start: i, end: end, translation: entry.translation)
                break
            }
            if let matched {
                matches.append(matched)
                i = matched.end
            } else {
                i += 1
            }
        }
        return matches
    }

    // MARK: - Protected translation

    /**
     * Translates `text` through `infer` with every glossary name protected.
     * `infer` throws on transport failure (the caller surfaces that); a
     * lost, duplicated or invented `[NAME_n]` placeholder falls back to
     * translating only the intervening segments. Returns nil when a segment
     * translates to nothing — never the source text.
     */
    func protectedTranslation(
        of text: String,
        infer: (String) async throws -> String
    ) async throws -> String? {
        let chars = Array(text)
        let matches = findMatches(in: text)
        guard !matches.isEmpty else {
            return try await infer(text)
        }

        if matches.count == 1, let only = matches.first,
           text.trimmingCharacters(in: .whitespacesAndNewlines) == String(chars[only.start ..< only.end])
        {
            return only.translation
        }

        if !containsPlaceholderToken(chars) {
            let masked = maskedText(chars: chars, matches: matches)
            let result = try await infer(masked)
            if let restored = restorePlaceholders(in: result, translations: matches.map(\.translation)) {
                return restored
            }
        }

        var output = ""
        var cursor = 0
        for match in matches {
            let before = String(chars[cursor ..< match.start])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !before.isEmpty {
                let segment = try await infer(before)
                guard !segment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return nil
                }
                output += segment
            }
            output += match.translation
            cursor = match.end
        }
        let tail = String(chars[cursor...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            let segment = try await infer(tail)
            guard !segment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            output += segment
        }
        return output
    }

    private func maskedText(chars: [Character], matches: [NameMatch]) -> String {
        var masked = ""
        var cursor = 0
        for (index, match) in matches.enumerated() {
            masked += String(chars[cursor ..< match.start])
            masked += "[NAME_\(index)]"
            cursor = match.end
        }
        masked += String(chars[cursor...])
        return masked
    }

    /// Placeholder tokens (`[NAME_<digits>]`) with their character ranges.
    private static func placeholderTokens(in chars: [Character]) -> [(range: Range<Int>, id: Int)] {
        var tokens: [(range: Range<Int>, id: Int)] = []
        var i = 0
        while i < chars.count {
            if chars[i] == "[", i + 6 < chars.count,
               String(chars[i + 1 ..< i + 6]) == "NAME_"
            {
                var j = i + 6
                var digits = ""
                while j < chars.count, chars[j].isNumber {
                    digits.append(chars[j])
                    j += 1
                }
                if !digits.isEmpty, j < chars.count, chars[j] == "]", let id = Int(digits) {
                    tokens.append((range: i ..< (j + 1), id: id))
                    i = j + 1
                    continue
                }
            }
            i += 1
        }
        return tokens
    }

    private func containsPlaceholderToken(_ chars: [Character]) -> Bool {
        !Self.placeholderTokens(in: chars).isEmpty
    }

    /// Restores placeholders only when each expected id survives exactly
    /// once (none lost, duplicated or invented); otherwise nil.
    private func restorePlaceholders(in result: String, translations: [String]) -> String? {
        let chars = Array(result)
        let tokens = Self.placeholderTokens(in: chars)
        let ids = tokens.map(\.id)
        guard ids.count == translations.count, Set(ids) == Set(translations.indices) else {
            return nil
        }
        var restored = ""
        var cursor = 0
        for token in tokens {
            restored += String(chars[cursor ..< token.range.lowerBound])
            restored += translations[token.id]
            cursor = token.range.upperBound
        }
        restored += String(chars[cursor...])
        return restored
    }
}

/// The lexicon applies only to offline English → Traditional Chinese.
/// Both identifiers are speech-locale ids (post `speechLocaleIdentifier`
/// mapping), so every Traditional-Chinese wire tag reads as `zh-TW`.
enum TranslationLexiconGate {
    static func shouldProtect(sourceSpeechID: String, targetSpeechID: String) -> Bool {
        targetSpeechID == "zh-TW"
            && sourceSpeechID.split(separator: "-").first == "en"
    }
}

/**
 * File-backed lexicon: a user override in app storage wins over the bundled
 * seed (`translation-lexicon.txt`); a corrupt override falls back to the
 * seed, and a rejected edit keeps the last valid glossary. Writes are
 * atomic (`Data.write` with `.atomic`). Thread-safe; never logs entries.
 */
final class TranslationLexiconStore {
    static let fileName = "translation-lexicon.txt"

    private let overrideURL: URL
    private let seedText: String?
    private let lock = NSLock()
    private var overrideText: String?
    private var currentGlossary: TranslationLexicon

    init(directory: URL, seedText: String?) {
        overrideURL = directory.appendingPathComponent(Self.fileName)
        self.seedText = seedText
        if let data = try? Data(contentsOf: overrideURL),
           let parsed = try? TranslationLexicon.parse(data: data)
        {
            currentGlossary = parsed
            overrideText = String(decoding: data, as: UTF8.self)
        } else if let seedText, let parsed = try? TranslationLexicon.parse(seedText) {
            currentGlossary = parsed
        } else {
            currentGlossary = TranslationLexicon()
        }
    }

    func glossary() -> TranslationLexicon {
        lock.lock()
        defer { lock.unlock() }
        return currentGlossary
    }

    /// Exact stored text: the user override when present, else the seed.
    func text() -> String {
        lock.lock()
        defer { lock.unlock() }
        return overrideText ?? seedText ?? ""
    }

    /// Validates first, then writes atomically and swaps the in-memory
    /// glossary. A parse or write failure leaves both untouched, so the
    /// last valid glossary keeps serving.
    func setText(_ text: String) throws {
        let parsed = try TranslationLexicon.parse(text)
        let data = Data(text.utf8)
        lock.lock()
        defer { lock.unlock() }
        try FileManager.default.createDirectory(
            at: overrideURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: overrideURL, options: [.atomic])
        overrideText = text
        currentGlossary = parsed
    }

    static let shared = TranslationLexiconStore(
        directory: defaultDirectory(),
        seedText: loadSeedText()
    )

    private static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("MentraBluetoothSDK", isDirectory: true)
    }

    private static func loadSeedText() -> String? {
        let candidates: [Bundle]
        #if SWIFT_PACKAGE
            candidates = [Bundle.module]
        #else
            candidates = [Bundle(for: TranslationLexiconStore.self), Bundle.main]
        #endif
        for bundle in candidates {
            let resolved = bundle
                .url(forResource: "MentraTranslationLexicon", withExtension: "bundle")
                .flatMap(Bundle.init(url:)) ?? bundle
            if let url = resolved.url(forResource: "translation-lexicon", withExtension: "txt"),
               let data = try? Data(contentsOf: url)
            {
                return String(decoding: data, as: UTF8.self)
            }
        }
        return nil
    }
}
