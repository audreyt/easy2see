@testable import MentraBluetoothSDK
import XCTest

private final class InferLog {
    var inputs: [String] = []
}

private struct InferFailure: Error {}

final class TranslationLexiconTests: XCTestCase {
    private var seedGlossary: TranslationLexicon {
        get throws {
            try TranslationLexicon.parse("# English => 臺灣華文\nTenzin => 丹增\nTenzin Yangtso => 丹增央措\n")
        }
    }

    private func tempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("TranslationLexiconTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Parsing

    func testSeedParsesTwoEntries() throws {
        let glossary = try seedGlossary
        XCTAssertEqual(glossary.entries, [
            TranslationLexicon.Entry(source: "Tenzin", translation: "丹增"),
            TranslationLexicon.Entry(source: "Tenzin Yangtso", translation: "丹增央措"),
        ])
    }

    func testParsesBOMCRLFCommentsBlanksAndTrims() throws {
        let text = "\u{FEFF}# comment\r\n\r\n  Tenzin   Yangtso  =>  丹增央措 \r\nTenzin=>丹增\n"
        let glossary = try TranslationLexicon.parse(text)
        XCTAssertEqual(glossary.entries, [
            TranslationLexicon.Entry(source: "Tenzin Yangtso", translation: "丹增央措"),
            TranslationLexicon.Entry(source: "Tenzin", translation: "丹增"),
        ])
    }

    func testRejectsMissingDelimiter() {
        XCTAssertThrowsError(try TranslationLexicon.parse("Tenzin 丹增")) { error in
            XCTAssertEqual(error as? TranslationLexiconError, .missingDelimiter(line: 1))
        }
    }

    func testRejectsExtraDelimiter() {
        XCTAssertThrowsError(try TranslationLexicon.parse("Tenzin => 丹增 => x")) { error in
            XCTAssertEqual(error as? TranslationLexiconError, .extraDelimiter(line: 1))
        }
    }

    func testRejectsEmptyFields() {
        XCTAssertThrowsError(try TranslationLexicon.parse("=> 丹增")) { error in
            XCTAssertEqual(error as? TranslationLexiconError, .emptySource(line: 1))
        }
        XCTAssertThrowsError(try TranslationLexicon.parse("Tenzin => ")) { error in
            XCTAssertEqual(error as? TranslationLexiconError, .emptyTranslation(line: 1))
        }
    }

    func testRejectsDuplicateSourceIgnoringCaseAndSpacing() {
        XCTAssertThrowsError(try TranslationLexicon.parse("Tenzin Yangtso => 丹增央措\ntenzin   YANGTSO => x")) { error in
            XCTAssertEqual(error as? TranslationLexiconError, .duplicateSource(line: 2))
        }
    }

    func testRejectsNULAndOversizeAndInvalidUTF8() {
        XCTAssertThrowsError(try TranslationLexicon.parse("Tenzin => 丹\u{0}增")) { error in
            XCTAssertEqual(error as? TranslationLexiconError, .containsNUL)
        }
        let oversize = String(repeating: "a", count: TranslationLexicon.maxUTF8Bytes + 1)
        XCTAssertThrowsError(try TranslationLexicon.parse(oversize)) { error in
            XCTAssertEqual(error as? TranslationLexiconError, .tooLarge)
        }
        XCTAssertThrowsError(try TranslationLexicon.parse(data: Data([0xFF, 0xFE, 0x41]))) { error in
            XCTAssertEqual(error as? TranslationLexiconError, .invalidUTF8)
        }
    }

    func testRejectsCanonicalOutputOver64KiB() {
        let rawAtLimit = "A=>" + String(repeating: "b", count: 65533)
        XCTAssertEqual(Data(rawAtLimit.utf8).count, TranslationLexicon.maxUTF8Bytes)
        XCTAssertThrowsError(try TranslationLexicon.parse(rawAtLimit)) { error in
            XCTAssertEqual(error as? TranslationLexiconError, .tooLarge)
        }
    }

    func testAcceptsCanonicalOutputAtExact64KiBBoundary() throws {
        let canonicalAtLimit = "A=>" + String(repeating: "b", count: 65530)
        let lexicon = try TranslationLexicon.parse(canonicalAtLimit)
        let formatted = lexicon.formattedText()
        XCTAssertEqual(Data(formatted.utf8).count, TranslationLexicon.maxUTF8Bytes)
        let reparsed = try TranslationLexicon.parse(formatted)
        XCTAssertEqual(reparsed, lexicon)
    }

    func testBlankAndCommentOnlyParsesAsEmpty() throws {
        XCTAssertEqual(try TranslationLexicon.parse("").entries, [])
        XCTAssertEqual(try TranslationLexicon.parse("# only a comment\n\n  \n").entries, [])
    }

    // MARK: - Matching and masking

    func testLongestWholeNameInSentence() async throws {
        let log = InferLog()
        let result = try await seedGlossary.protectedTranslation(of: "Tenzin Yangtso met Tenzin.") { input in
            log.inputs.append(input)
            return input
        }
        XCTAssertEqual(result, "丹增央措 met 丹增.")
        XCTAssertEqual(log.inputs, ["[NAME_0] met [NAME_1]."])
    }

    func testRepeatedNameGetsUniquePlaceholders() async throws {
        let log = InferLog()
        let result = try await seedGlossary.protectedTranslation(of: "Tenzin met Tenzin") { input in
            log.inputs.append(input)
            return input
        }
        XCTAssertEqual(result, "丹增 met 丹增")
        XCTAssertEqual(log.inputs, ["[NAME_0] met [NAME_1]"])
    }

    func testWholeNameBoundaries() async throws {
        let log = InferLog()
        let result = try await seedGlossary.protectedTranslation(of: "Tenzing met myTenzin and Tenzin,") { input in
            log.inputs.append(input)
            return input
        }
        XCTAssertEqual(result, "Tenzing met myTenzin and 丹增,")
        XCTAssertEqual(log.inputs, ["Tenzing met myTenzin and [NAME_0],"])
    }

    func testCaseAndWhitespaceFlexibility() async throws {
        let result = try await seedGlossary.protectedTranslation(of: "TENZIN   YANGTSO said hi") { input in
            input
        }
        XCTAssertEqual(result, "丹增央措 said hi")
    }

    func testStandaloneNameSkipsTranslator() async throws {
        let log = InferLog()
        let infer: (String) async throws -> String = { input in
            log.inputs.append(input)
            return input
        }
        let full = try await seedGlossary.protectedTranslation(of: "Tenzin Yangtso", infer: infer)
        let padded = try await seedGlossary.protectedTranslation(of: "  Tenzin  ", infer: infer)
        XCTAssertEqual(full, "丹增央措")
        XCTAssertEqual(padded, "丹增")
        XCTAssertEqual(log.inputs, [])
    }

    func testShortRevisionCorrectsToFullName() async throws {
        let infer: (String) async throws -> String = { input in input }
        let shortAlone = try await seedGlossary.protectedTranslation(of: "Tenzin", infer: infer)
        let fullAlone = try await seedGlossary.protectedTranslation(of: "Tenzin Yangtso", infer: infer)
        let shortInSentence = try await seedGlossary.protectedTranslation(of: "My name is Tenzin", infer: infer)
        let fullInSentence = try await seedGlossary.protectedTranslation(of: "My name is Tenzin Yangtso", infer: infer)
        XCTAssertEqual(shortAlone, "丹增")
        XCTAssertEqual(fullAlone, "丹增央措")
        XCTAssertEqual(shortInSentence, "My name is 丹增")
        XCTAssertEqual(fullInSentence, "My name is 丹增央措")
    }

    func testPlaceholderReorderIsPreserved() async throws {
        let result = try await seedGlossary.protectedTranslation(of: "Tenzin met Tenzin Yangtso") { _ in
            "[NAME_1] met [NAME_0]"
        }
        XCTAssertEqual(result, "丹增央措 met 丹增")
    }

    func testLostPlaceholderFallsBackToSegments() async throws {
        let log = InferLog()
        let result = try await seedGlossary.protectedTranslation(of: "Tenzin met Tenzin Yangtso") { input in
            log.inputs.append(input)
            return input.contains("[NAME_") ? "已翻譯[NAME_0]" : "譯(\(input))"
        }
        XCTAssertEqual(result, "丹增譯(met)丹增央措")
        XCTAssertEqual(log.inputs, ["[NAME_0] met [NAME_1]", "met"])
        XCTAssertFalse(result?.contains("[NAME_") ?? true)
    }

    func testDuplicatedPlaceholderFallsBackToSegments() async throws {
        let result = try await seedGlossary.protectedTranslation(of: "Tenzin met Tenzin Yangtso") { input in
            input.contains("[NAME_") ? "[NAME_0] [NAME_0]" : "譯(\(input))"
        }
        XCTAssertEqual(result, "丹增譯(met)丹增央措")
    }

    func testPreexistingPlaceholderTokenUsesSegments() async throws {
        let log = InferLog()
        let result = try await seedGlossary.protectedTranslation(of: "Say [NAME_0] Tenzin") { input in
            log.inputs.append(input)
            return "譯(\(input))"
        }
        XCTAssertEqual(result, "譯(Say [NAME_0])丹增")
        XCTAssertEqual(log.inputs, ["Say [NAME_0]"])
    }

    func testEmptySegmentResultReturnsNil() async throws {
        let result = try await seedGlossary.protectedTranslation(of: "Tenzin met Tenzin Yangtso") { input in
            input.contains("[NAME_") ? "no placeholders here" : ""
        }
        XCTAssertNil(result)
    }

    func testInferThrowPropagates() async {
        do {
            _ = try await seedGlossary.protectedTranslation(of: "Tenzin met someone") { _ in
                throw InferFailure()
            }
            XCTFail("expected infer failure to propagate")
        } catch is InferFailure {
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testNoMatchPassesThroughOnce() async throws {
        let log = InferLog()
        let result = try await seedGlossary.protectedTranslation(of: "Hello world") { input in
            log.inputs.append(input)
            return "你好"
        }
        XCTAssertEqual(result, "你好")
        XCTAssertEqual(log.inputs, ["Hello world"])
    }

    // MARK: - Gating

    func testGateOnlyEnglishToTraditionalChinese() {
        XCTAssertTrue(TranslationLexiconGate.shouldProtect(sourceSpeechID: "en-US", targetSpeechID: "zh-TW"))
        XCTAssertTrue(TranslationLexiconGate.shouldProtect(sourceSpeechID: "en-GB", targetSpeechID: "zh-TW"))
        XCTAssertFalse(TranslationLexiconGate.shouldProtect(sourceSpeechID: "zh-TW", targetSpeechID: "zh-TW"))
        XCTAssertFalse(TranslationLexiconGate.shouldProtect(sourceSpeechID: "en-US", targetSpeechID: "zh-CN"))
        XCTAssertFalse(TranslationLexiconGate.shouldProtect(sourceSpeechID: "en-US", targetSpeechID: "en-US"))
        XCTAssertFalse(TranslationLexiconGate.shouldProtect(sourceSpeechID: "de-DE", targetSpeechID: "zh-TW"))
        XCTAssertFalse(TranslationLexiconGate.shouldProtect(sourceSpeechID: "ja-JP", targetSpeechID: "zh-TW"))
    }

    // MARK: - Persistence

    func testStoreSeedFallbackAndExactRoundTrip() throws {
        let directory = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let seed = "# English => 臺灣華文\nTenzin => 丹增\nTenzin Yangtso => 丹增央措\n"
        let store = TranslationLexiconStore(directory: directory, seedText: seed)
        XCTAssertEqual(store.text(), seed)
        XCTAssertEqual(store.glossary().entries.count, 2)

        let edited = "\u{FEFF}# mine\r\nTenzin Yangtso => 丹增央措\r\n"
        try store.setText(edited)
        XCTAssertEqual(store.text(), edited)

        let reloaded = TranslationLexiconStore(directory: directory, seedText: seed)
        XCTAssertEqual(reloaded.text(), edited)
        XCTAssertEqual(reloaded.glossary().entries, [
            TranslationLexicon.Entry(source: "Tenzin Yangtso", translation: "丹增央措"),
        ])
    }

    func testStoreRejectKeepsLastValid() throws {
        let directory = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TranslationLexiconStore(directory: directory, seedText: "Tenzin => 丹增\n")
        try store.setText("Tenzin Yangtso => 丹增央措\n")
        XCTAssertThrowsError(try store.setText("Tenzin => 丹增\nTENZIN => 丹增\n"))
        XCTAssertEqual(store.text(), "Tenzin Yangtso => 丹增央措\n")
        XCTAssertEqual(store.glossary().entries, [
            TranslationLexicon.Entry(source: "Tenzin Yangtso", translation: "丹增央措"),
        ])
    }

    func testStoreBlankEditDisablesAllTerms() throws {
        let directory = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TranslationLexiconStore(directory: directory, seedText: "Tenzin => 丹增\n")
        try store.setText("# disabled\n")
        XCTAssertEqual(store.text(), "# disabled\n")
        XCTAssertEqual(store.glossary().entries, [])
    }

    func testStoreCorruptOverrideFallsBackToSeed() throws {
        let directory = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("not a lexicon line".utf8)
            .write(to: directory.appendingPathComponent(TranslationLexiconStore.fileName))
        let seed = "Tenzin => 丹增\n"
        let store = TranslationLexiconStore(directory: directory, seedText: seed)
        XCTAssertEqual(store.text(), seed)
        XCTAssertEqual(store.glossary().entries, [
            TranslationLexicon.Entry(source: "Tenzin", translation: "丹增"),
        ])
    }

    func testStoreWithoutSeedOrOverrideIsEmpty() throws {
        let directory = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TranslationLexiconStore(directory: directory, seedText: nil)
        XCTAssertEqual(store.text(), "")
        XCTAssertEqual(store.glossary().entries, [])
    }
}
