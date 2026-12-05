import Foundation

// MARK: - Cross-Platform DuoStage Deck Models & Bridge Helpers (Testable on macOS + iOS)

enum DuoStageDeckMode: String, Equatable {
    case kami
    case studio

    static func resolve(modeRaw: String?, studioScriptJson: String?, htmlUrl: URL?) -> DuoStageDeckMode {
        let trimmed = (modeRaw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed == "studio" { return .studio }
        if trimmed == "kami" { return .kami }
        if let s = studioScriptJson?.trimmingCharacters(in: .whitespacesAndNewlines),
           !s.isEmpty, s != "null" {
            return .studio
        }
        if let name = htmlUrl?.lastPathComponent.lowercased(), !name.isEmpty, name != "index.html" {
            return .studio
        }
        return .kami
    }
}

struct DuoStageStudioScript: Decodable, Equatable {
    struct SlideSentenceItem: Equatable, Identifiable {
        let globalIdx: Int
        let localIdx: Int
        let text: String
        var id: Int { globalIdx }
    }

    let deck: String?
    let speechId: String?
    let locale: String?
    let slideTitles: [String]?
    let sentences: [String]?
    let sentenceSlideIndices: [Int]?

    var deckId: String {
        let trimmed = (deck ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "presentation" : trimmed
    }

    var resolvedLocale: String {
        let trimmed = (locale ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "en-US" : trimmed
    }

    var allSentences: [String] { sentences ?? [] }
    var allSlideTitles: [String] { slideTitles ?? [] }
    var allSlideIndices: [Int] { sentenceSlideIndices ?? [] }

    var slideCount: Int {
        let fromTitles = allSlideTitles.count
        let fromIndices = (allSlideIndices.max() ?? -1) + 1
        return max(fromTitles, fromIndices, 0)
    }

    /// 0-based slide index for a global sentence index, falling back to `fallbackSlide`.
    func slideIndex(forGlobalSentence globalIdx: Int, fallbackSlide: Int? = nil) -> Int {
        if allSlideIndices.indices.contains(globalIdx) {
            return max(0, allSlideIndices[globalIdx])
        }
        return max(0, fallbackSlide ?? 0)
    }

    /// All sentences belonging to `slideIdx` with both global and slide-local 0-based indices.
    func sentences(forSlide slideIdx: Int) -> [SlideSentenceItem] {
        let sents = allSentences
        guard !sents.isEmpty else { return [] }
        let indices = allSlideIndices
        if indices.count == sents.count {
            var items: [SlideSentenceItem] = []
            var local = 0
            for g in sents.indices where indices[g] == slideIdx {
                items.append(SlideSentenceItem(globalIdx: g, localIdx: local, text: sents[g]))
                local += 1
            }
            return items
        }
        return sents.enumerated().map {
            SlideSentenceItem(globalIdx: $0.offset, localIdx: $0.offset, text: $0.element)
        }
    }

    /// First global 0-based sentence index for `slideIdx` (used for slide jump & Prev/Next Slide).
    func firstGlobalSentence(forSlide slideIdx: Int) -> Int? {
        let indices = allSlideIndices
        guard !allSentences.isEmpty, indices.count == allSentences.count else { return nil }
        if let exact = indices.firstIndex(of: slideIdx) {
            return exact
        }
        if let after = indices.firstIndex(where: { $0 > slideIdx }) {
            return after
        }
        return allSentences.indices.last
    }

    /// Slide-local 0-based sentence index for `globalIdx` within `slideIdx`.
    func slideLocalSentenceIndex(forGlobalSentence globalIdx: Int, inSlide slideIdx: Int) -> Int {
        let items = sentences(forSlide: slideIdx)
        if let hit = items.first(where: { $0.globalIdx == globalIdx }) {
            return hit.localIdx
        }
        return 0
    }

    func slideTitle(forSlide slideIdx: Int) -> String {
        if allSlideTitles.indices.contains(slideIdx) {
            let t = allSlideTitles[slideIdx].trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        return "Slide \(slideIdx + 1)"
    }

    func openingSentence(forSlide slideIdx: Int) -> String {
        sentences(forSlide: slideIdx).first?.text ?? ""
    }
}

struct DuoStageStudioDeckState: Decodable, Equatable {
    let slideIdx: Int?
    let slideCount: Int?
    let sentenceIdx: Int?
    let sentenceCount: Int?
    let spokenChars: Int?
    let currentSentence: String?
    let upcomingSentences: [String]?
    let asrState: String?
    let asrStatusDetail: String?
    let glassesConnected: Bool?
    let resyncToken: Int?
    let revision: Int?
    let title: String?
    let locale: String?
}

struct DuoStageStudioSyncTarget: Equatable {
    let deckId: String
    let slideIdx: Int
    let slideLocalSentenceIdx: Int
    let revision: Int

    /// Deduplication key so word-by-word `spokenChars` updates never spam HDMI `evaluateJavaScript`.
    var dedupeKey: String {
        "\(deckId):\(slideIdx):\(slideLocalSentenceIdx)"
    }
}

enum DuoStageDeckBridgeHelper {
    /// Injected into Studio HDMI WKWebView at document end so corner triggers, touch overlays,
    /// script drawer, QR modal, and remote root never flash on the 16:9 projector.
    static let studioProjectionUserScript: String = """
    (function(){
      try {
        var st = document.createElement('style');
        st.textContent = '.e2s-corner,.tap,.sd-wrap,.qr-modal,.rm-root{display:none!important;}';
        (document.head || document.documentElement).appendChild(st);
        if (document.body) {
          document.body.classList.remove('e2s-top','sd-open','qr-open','remote-mode');
        }
      } catch(_) {}
    })();
    """

    static let studioSetupJs: String =
        "if(document.body){document.body.classList.remove('e2s-top','sd-open','qr-open','remote-mode');}true;"

    static let kamiSetupJs: String =
        "if(window.__easy2seeDeck){window.__easy2seeDeck.setHostDriven(true);window.__easy2seeDeck.setExternalMode(true);}true;"

    /// Parse Studio state JSON + optional script into the concrete external-projector sync target.
    static func resolveStudioSyncTarget(
        stateJson: String?,
        script: DuoStageStudioScript?
    ) -> DuoStageStudioSyncTarget? {
        guard let stateJson,
              let data = stateJson.data(using: .utf8),
              let state = try? JSONDecoder().decode(DuoStageStudioDeckState.self, from: data) else {
            return nil
        }
        let globalIdx = max(0, state.sentenceIdx ?? 0)
        let slideIdx: Int
        if let explicitSlide = state.slideIdx {
            slideIdx = max(0, explicitSlide)
        } else if let script {
            slideIdx = script.slideIndex(forGlobalSentence: globalIdx)
        } else {
            slideIdx = 0
        }
        let localIdx = script?.slideLocalSentenceIndex(forGlobalSentence: globalIdx, inSlide: slideIdx) ?? 0
        let deckId = script?.deckId ?? "presentation"
        let revision = max(0, state.revision ?? 0)
        return DuoStageStudioSyncTarget(
            deckId: deckId,
            slideIdx: slideIdx,
            slideLocalSentenceIdx: localIdx,
            revision: revision
        )
    }

    /// Build the exact JS snippet evaluated in `DuoDeckWebView` for Studio HTML decks:
    /// drives `window.__e2sSync.apply(...)` cleanly with `#01..#15` hash fallback.
    static func buildStudioApplyJs(_ target: DuoStageStudioSyncTarget) -> String {
        let encodedDeck = (try? JSONEncoder().encode(target.deckId))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "\"presentation\""
        let slide1Based = max(1, target.slideIdx + 1)
        let hash = String(format: "#%02d", slide1Based)
        return """
        (function(){
          if(document.body){document.body.classList.remove('e2s-top','sd-open','qr-open','remote-mode');}
          var p={v:1,type:'state',deck:\(encodedDeck),slide:\(target.slideIdx),sentenceIdx:\(target.slideLocalSentenceIdx),seq:\(target.revision),source:'manual'};
          if(window.__e2sSync&&typeof window.__e2sSync.apply==='function'){
            window.__e2sSync.apply(p);
          }else if(location.hash!=='\(hash)'){
            location.hash='\(hash)';
          }
        })();true;
        """
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
import AVFoundation
import Speech
import SwiftUI
import UIKit
import WebKit

/// Only the miniapp controller advances. Every surface below observes its last acknowledgement.
@available(iOS 27.1, *)
@MainActor final class DuoStage: ObservableObject {
    struct Pack: Decodable {
        struct Cue: Decodable { let zh, en: String; let slide, word: Int }
        struct Slide: Decodable { let image: String }
        let title: String
        let cues: [Cue]
        let slides: [Slide]
    }
    private struct DeckStateSummary: Decodable {
        let slideIdx: Int?
        let lockedClause: Int?
        let asrState: String?
        let zh: String?
        let biasWindowPhrases: [String]?
    }
    enum Failure: LocalizedError {
        case invalidPack, noWindow
        var errorDescription: String? {
            switch self {
            case .invalidPack: "This talk pack cannot be shown."
            case .noWindow: "Open the presentation on the phone first."
            }
        }
    }
    static var active: DuoStage?
    let pack: Pack
    let deckHtmlUrl: URL?
    let deckMode: DuoStageDeckMode
    let studioScript: DuoStageStudioScript?
    let command: (String, Int) -> Void
    @Published private(set) var index: Int?
    @Published private(set) var state = "idle"
    @Published private(set) var still: UIImage?
    @Published private(set) var deckStateJson: String?
    @Published private(set) var deckSpokenZh: String = ""
    @Published private(set) var deckUpcomingZh: String = ""
    @Published private(set) var studioSlideIdx: Int = 0
    @Published private(set) var studioSlideCount: Int = 0
    @Published private(set) var studioGlobalSentenceIdx: Int = 0
    @Published private(set) var studioSentenceCount: Int = 0
    @Published private(set) var studioSpokenChars: Int = 0
    @Published private(set) var studioCurrentSentence: String = ""
    @Published private(set) var studioUpcomingSentences: [String] = []
    @Published private(set) var studioAsrStatusDetail: String = ""
    @Published private(set) var studioGlassesConnected: Bool = false
    @Published private(set) var studioResyncPulseToken: Int = 0
    @Published private(set) var studioSyncTarget: DuoStageStudioSyncTarget?
    @Published var cleared = false
    @Published var projector = false
    @Published var speech = "Checking local Mandarin…"
    @Published private(set) var prepared = false
    private(set) var canListen = false
    private var slide: Int?
    private var preparation: Task<Void, Never>?
    private var modelDirectory: URL?
    private(set) var languageModel: SFSpeechLanguageModel.Configuration?
    weak var controller: UIViewController?
    private var priorIdle = false

    init(
        pack: Pack,
        deckHtmlUrl: URL? = nil,
        deckMode: DuoStageDeckMode = .kami,
        studioScript: DuoStageStudioScript? = nil,
        initialStateJson: String? = nil,
        command: @escaping (String, Int) -> Void
    ) {
        self.pack = pack
        self.deckHtmlUrl = deckHtmlUrl
        self.deckMode = deckMode
        self.studioScript = studioScript
        self.deckStateJson = initialStateJson
        self.command = command
        if deckMode == .studio {
            self.prepared = true
            self.canListen = true
            self.studioSlideCount = studioScript?.slideCount ?? 0
            self.studioSentenceCount = studioScript?.allSentences.count ?? 0
            self.speech = "On-device \(studioScript?.resolvedLocale ?? "en-US") · Tap any line to resync"
        }
    }

    static func open(_ json: String, from presenter: UIViewController, command: @escaping (String, Int) -> Void) throws {
        guard active == nil, json.utf8.count < 32_000_000 else { throw Failure.invalidPack }
        let pack = try JSONDecoder().decode(Pack.self, from: Data(json.utf8))
        guard !pack.cues.isEmpty, pack.cues.count <= 4000, pack.slides.count <= 512,
              pack.cues.allSatisfy({ pack.slides.indices.contains($0.slide) && $0.word >= 0 }) else { throw Failure.invalidPack }
        let stage = DuoStage(pack: pack, command: command)
        presentStage(stage, from: presenter)
    }

    static func openDeck(
        htmlUrl: String,
        title: String,
        cuesJson: String,
        initialStateJson: String,
        deckMode: String? = nil,
        studioScriptJson: String? = nil,
        from presenter: UIViewController,
        command: @escaping (String, Int) -> Void
    ) throws {
        guard active == nil else { throw Failure.invalidPack }
        let resource = try DuoDeckResource.resolve(htmlUrl)
        let url = resource.htmlURL
        let resolvedMode = DuoStageDeckMode.resolve(
            modeRaw: deckMode,
            studioScriptJson: studioScriptJson,
            htmlUrl: url
        )
        let cues = (try? JSONDecoder().decode([Pack.Cue].self, from: Data(cuesJson.utf8))) ?? []
        let decodedStudioScript: DuoStageStudioScript? = {
            guard resolvedMode == .studio,
                  let studioScriptJson,
                  let data = studioScriptJson.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(DuoStageStudioScript.self, from: data)
        }()
        let pack = Pack(title: title, cues: cues, slides: [])
        let stage = DuoStage(
            pack: pack,
            deckHtmlUrl: url,
            deckMode: resolvedMode,
            studioScript: decodedStudioScript,
            initialStateJson: initialStateJson,
            command: command
        )
        stage.acceptDeckState(initialStateJson)
        presentStage(stage, from: presenter)
    }

    private static func presentStage(_ stage: DuoStage, from presenter: UIViewController) {
        let host = UIHostingController(rootView: DuoConsole(stage: stage))
        host.modalPresentationStyle = .fullScreen
        host.isModalInPresentation = true
        active = stage
        stage.controller = host
        stage.priorIdle = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        presenter.present(host, animated: false)
        if stage.deckMode == .kami {
            stage.preparation = Task { await stage.prepareSpeech() }
        }
    }

    func accept(index: Int, state: String) {
        let next = pack.cues.indices.contains(index) ? index : nil
        let nextSlide = next.map { pack.cues[$0].slide }
        if slide != nextSlide {
            slide = nextSlide
            still = nextSlide.flatMap { i in
                guard pack.slides.indices.contains(i) else { return nil }
                let uri = pack.slides[i].image
                guard uri.hasPrefix("data:image/"), let comma = uri.firstIndex(of: ","),
                      let data = Data(base64Encoded: String(uri[uri.index(after: comma)...])) else { return nil }
                return UIImage(data: data)
            }
        }
        self.index = next
        self.state = state
    }

    func acceptDeckState(_ stateJson: String) {
        self.deckStateJson = stateJson
        if deckMode == .studio {
            acceptStudioDeckState(stateJson)
            return
        }
        guard let summary = try? JSONDecoder().decode(DeckStateSummary.self, from: Data(stateJson.utf8)) else { return }
        if let asr = summary.asrState {
            self.state = (asr == "listening" || asr == "starting" || asr == "restarting") ? "playing" : "paused"
        }
        if let zh = summary.zh, !zh.isEmpty {
            self.deckSpokenZh = zh
        } else if let firstBias = summary.biasWindowPhrases?.first {
            self.deckSpokenZh = firstBias
        }
        if let bias = summary.biasWindowPhrases, bias.count > 1 {
            self.deckUpcomingZh = bias[1]
        } else {
            self.deckUpcomingZh = ""
        }
        if let sIdx = summary.slideIdx, let cIdx = summary.lockedClause {
            self.slide = sIdx
            self.index = cIdx >= 0 ? cIdx : nil
        }
    }

    private func acceptStudioDeckState(_ stateJson: String) {
        guard let summary = try? JSONDecoder().decode(DuoStageStudioDeckState.self, from: Data(stateJson.utf8)) else {
            if studioSyncTarget == nil {
                studioSyncTarget = DuoStageStudioSyncTarget(
                    deckId: studioScript?.deckId ?? "presentation",
                    slideIdx: studioSlideIdx,
                    slideLocalSentenceIdx: 0,
                    revision: 0
                )
            }
            return
        }
        if let asr = summary.asrState {
            self.state = (asr == "listening" || asr == "starting" || asr == "restarting") ? "playing" : "paused"
        }
        let totalSents = max(summary.sentenceCount ?? 0, studioScript?.allSentences.count ?? 0)
        if totalSents > 0 {
            self.studioSentenceCount = totalSents
        }
        let gIdx = max(0, summary.sentenceIdx ?? self.studioGlobalSentenceIdx)
        self.studioGlobalSentenceIdx = totalSents > 0 ? min(totalSents - 1, gIdx) : gIdx

        let derivedSlide: Int
        if let explicitSlide = summary.slideIdx {
            derivedSlide = max(0, explicitSlide)
        } else if let script = studioScript {
            derivedSlide = script.slideIndex(forGlobalSentence: self.studioGlobalSentenceIdx, fallbackSlide: self.studioSlideIdx)
        } else {
            derivedSlide = self.studioSlideIdx
        }
        let totalSlides = max(summary.slideCount ?? 0, studioScript?.slideCount ?? 0)
        if totalSlides > 0 {
            self.studioSlideCount = totalSlides
            self.studioSlideIdx = min(totalSlides - 1, derivedSlide)
        } else {
            self.studioSlideIdx = derivedSlide
        }
        self.slide = self.studioSlideIdx
        self.index = self.studioGlobalSentenceIdx

        let sentenceText: String
        if let cur = summary.currentSentence, !cur.isEmpty {
            sentenceText = cur
        } else if let script = studioScript, script.allSentences.indices.contains(self.studioGlobalSentenceIdx) {
            sentenceText = script.allSentences[self.studioGlobalSentenceIdx]
        } else {
            sentenceText = self.studioCurrentSentence
        }
        self.studioCurrentSentence = sentenceText
        self.studioSpokenChars = max(0, summary.spokenChars ?? 0)
        if let up = summary.upcomingSentences {
            self.studioUpcomingSentences = up
        }
        self.deckSpokenZh = sentenceText
        self.deckUpcomingZh = self.studioUpcomingSentences.first ?? ""

        if let connected = summary.glassesConnected {
            self.studioGlassesConnected = connected
        }
        if let detail = summary.asrStatusDetail, !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.studioAsrStatusDetail = detail
            self.speech = detail
        } else {
            let loc = summary.locale ?? studioScript?.resolvedLocale ?? "en-US"
            self.speech = "On-device \(loc) · \(self.state == "playing" ? "Listening" : "Paused")"
        }
        if let tok = summary.resyncToken, tok > self.studioResyncPulseToken {
            self.studioResyncPulseToken = tok
        }

        if let target = DuoStageDeckBridgeHelper.resolveStudioSyncTarget(stateJson: stateJson, script: studioScript) {
            self.studioSyncTarget = target
        }
    }

    func close() {
        guard Self.active === self else { return }
        cleared = true
        preparation?.cancel()
        languageModel = nil
        command("exit", 0)
        Self.active = nil
        controller?.dismiss(animated: false)
        UIApplication.shared.isIdleTimerDisabled = priorIdle
        if let modelDirectory { try? FileManager.default.removeItem(at: modelDirectory) }
    }

    private func prepareSpeech() async {
        defer { prepared = true }
        let locale = Locale(identifier: "zh-TW")
        guard SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true else {
            speech = "Local Mandarin unavailable · use cue controls"
            return
        }
        var auth = SFSpeechRecognizer.authorizationStatus()
        if auth == .notDetermined {
            auth = await withCheckedContinuation { resume in
                SFSpeechRecognizer.requestAuthorization { resume.resume(returning: $0) }
            }
        }
        guard auth == .authorized else { speech = "Speech permission off · use cue controls"; return }
        guard !Task.isCancelled else { return }
        canListen = true
        // Reuse SpeechBiasStore LM if already prepared for the deck.
        if let sharedLM = SpeechBiasStore.shared.languageModelConfig {
            languageModel = sharedLM
            speech = "Talk vocabulary ready · on-device Mandarin"
            return
        }
        guard !pack.cues.isEmpty else {
            speech = "On-device Mandarin ready"
            return
        }
        speech = "Preparing this talk’s Mandarin vocabulary…"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        modelDirectory = directory
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = SFCustomLanguageModelData(locale: locale, identifier: "org.audreyt.easy2see.stage", version: directory.lastPathComponent)
            for cue in pack.cues { data.insert(phraseCount: .init(phrase: cue.zh, count: 1)) }
            let input = directory.appendingPathComponent("phrases")
            try await data.export(to: input)
            try Task.checkCancellation()
            let config = SFSpeechLanguageModel.Configuration(languageModel: directory.appendingPathComponent("model"))
            try await SFSpeechLanguageModel.prepareCustomLanguageModel(
                for: input,
                clientIdentifier: "org.audreyt.easy2see.stage",
                configuration: config
            )
            try Task.checkCancellation()
            languageModel = config
            speech = "Talk vocabulary ready · on-device Mandarin"
        } catch {
            speech = "Standard on-device Mandarin · talk vocabulary unavailable"
            try? FileManager.default.removeItem(at: directory)
        }
    }

    var isDeckMode: Bool { deckHtmlUrl != nil }
    var isStudioDeckMode: Bool { deckHtmlUrl != nil && deckMode == .studio }

    var studioCurrentSlideTitle: String {
        studioScript?.slideTitle(forSlide: studioSlideIdx) ?? "Slide \(studioSlideIdx + 1)"
    }

    var studioCurrentSlideSentences: [DuoStageStudioScript.SlideSentenceItem] {
        studioScript?.sentences(forSlide: studioSlideIdx) ?? []
    }

    var studioNextSlidePreview: (slideIdx: Int, title: String, opening: String)? {
        let nextSlide = studioSlideIdx + 1
        let total = max(studioSlideCount, studioScript?.slideCount ?? 0)
        guard nextSlide < total else { return nil }
        let title = studioScript?.slideTitle(forSlide: nextSlide) ?? "Slide \(nextSlide + 1)"
        let opening = studioScript?.openingSentence(forSlide: nextSlide) ?? ""
        return (nextSlide, title, opening)
    }

    var spoken: Pack.Cue? {
        guard !isDeckMode else { return nil }
        return index.map { pack.cues[$0] }
    }
    var displayCurrentZh: String {
        if isStudioDeckMode { return studioCurrentSentence }
        if isDeckMode { return deckSpokenZh }
        return spoken?.zh ?? upcoming?.zh ?? ""
    }
    var displayNextZh: String {
        if isStudioDeckMode { return studioUpcomingSentences.first ?? "" }
        if isDeckMode { return deckUpcomingZh }
        return (index != nil ? upcoming?.zh : nil) ?? ""
    }

    func studioJumpToSentence(_ globalIdx: Int) {
        let maxIdx = max(0, max(studioSentenceCount, studioScript?.allSentences.count ?? 1) - 1)
        let clamped = max(0, min(maxIdx, globalIdx))
        studioResyncPulseToken += 1
        command("studioResyncSentence", clamped)
    }

    func studioJumpToSlide(_ targetSlide: Int) {
        let total = max(studioSlideCount, studioScript?.slideCount ?? 0)
        let clampedSlide = total > 0 ? max(0, min(total - 1, targetSlide)) : max(0, targetSlide)
        if let firstGlobal = studioScript?.firstGlobalSentence(forSlide: clampedSlide) {
            studioJumpToSentence(firstGlobal)
        } else {
            command("studioStepSlide", clampedSlide - studioSlideIdx)
        }
    }

    func studioStepSlide(by delta: Int) {
        guard delta != 0 else { return }
        let total = max(studioSlideCount, studioScript?.slideCount ?? 0)
        if total > 0 {
            let targetSlide = max(0, min(total - 1, studioSlideIdx + delta))
            guard targetSlide != studioSlideIdx else { return }
            if let firstGlobal = studioScript?.firstGlobalSentence(forSlide: targetSlide) {
                studioJumpToSentence(firstGlobal)
                return
            }
        }
        command("studioStepSlide", delta)
    }

    func studioStepSentence(by delta: Int) {
        guard delta != 0 else { return }
        let total = max(studioSentenceCount, studioScript?.allSentences.count ?? 0)
        if total > 0 {
            let target = max(0, min(total - 1, studioGlobalSentenceIdx + delta))
            studioJumpToSentence(target)
        } else {
            command("studioStepSentence", delta)
        }
    }

    func studioToggleListen() {
        command("studioToggleListen", 0)
    }

    func stepCue(by offset: Int) {
        if isStudioDeckMode {
            studioStepSlide(by: offset)
            return
        }
        if isDeckMode {
            command("deckStep", offset)
            return
        }
        let target = (index ?? 0) + offset
        guard pack.cues.indices.contains(target) else { return }
        command("seekHere", target)
    }
    var upcoming: Pack.Cue? {
        guard !isDeckMode else { return nil }
        let i = (index ?? -1) + 1
        return pack.cues.indices.contains(i) ? pack.cues[i] : nil
    }
}

/// Renders either the bundled packaged presentation/index.html (`kami` mode, via `window.__easy2seeDeck`)
/// or a Studio HTML deck such as presentation.html (`studio` mode, via `window.__e2sSync.apply`
/// with `#01..#15` hash fallback) inside an isolated WKWebView for external HDMI projectors.
@available(iOS 27.1, *)
private struct DuoDeckWebView: UIViewRepresentable {
    let htmlUrl: URL
    let deckMode: DuoStageDeckMode
    let stateJson: String?
    let studioSyncTarget: DuoStageStudioSyncTarget?

    final class Coordinator: NSObject, WKNavigationDelegate {
        var deckMode: DuoStageDeckMode = .kami
        var loaded = false
        var loadedUrl: URL?
        var pendingStateJson: String?
        var lastAppliedJson: String?
        var pendingStudioTarget: DuoStageStudioSyncTarget?
        var lastAppliedStudioKey: String?

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url,
                  let root = loadedUrl?.deletingLastPathComponent(),
                  DuoDeckResource.contains(url, in: root)
            else {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func applyState(to webView: WKWebView, json: String?, studioTarget: DuoStageStudioSyncTarget?) {
            pendingStateJson = json
            pendingStudioTarget = studioTarget
            guard loaded else { return }

            if deckMode == .studio {
                guard let target = studioTarget else { return }
                let key = target.dedupeKey
                guard key != lastAppliedStudioKey else { return }
                lastAppliedStudioKey = key
                let js = DuoStageDeckBridgeHelper.buildStudioApplyJs(target)
                webView.evaluateJavaScript(js, completionHandler: nil)
                return
            }

            guard let json, json != lastAppliedJson else { return }
            lastAppliedJson = json
            let js = "if(window.__easy2seeDeck){window.__easy2seeDeck.applyState(\(json));}true;"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            let setupJs = (deckMode == .studio)
                ? DuoStageDeckBridgeHelper.studioSetupJs
                : DuoStageDeckBridgeHelper.kamiSetupJs
            webView.evaluateJavaScript(setupJs) { [weak self, weak webView] _, _ in
                guard let self, let webView else { return }
                self.lastAppliedJson = nil
                self.lastAppliedStudioKey = nil
                self.applyState(
                    to: webView,
                    json: self.pendingStateJson,
                    studioTarget: self.pendingStudioTarget
                )
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        if deckMode == .studio {
            let userScript = WKUserScript(
                source: DuoStageDeckBridgeHelper.studioProjectionUserScript,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
            config.userContentController.addUserScript(userScript)
        }
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = true
        webView.backgroundColor = (deckMode == .studio)
            ? UIColor(red: 12.0 / 255.0, green: 10.0 / 255.0, blue: 9.0 / 255.0, alpha: 1.0)
            : .black
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isUserInteractionEnabled = false
        context.coordinator.deckMode = deckMode
        context.coordinator.loadedUrl = htmlUrl
        context.coordinator.pendingStateJson = stateJson
        context.coordinator.pendingStudioTarget = studioSyncTarget
        webView.loadFileURL(htmlUrl, allowingReadAccessTo: htmlUrl.deletingLastPathComponent())
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.deckMode = deckMode
        if context.coordinator.loadedUrl != htmlUrl {
            context.coordinator.loaded = false
            context.coordinator.loadedUrl = htmlUrl
            context.coordinator.lastAppliedJson = nil
            context.coordinator.lastAppliedStudioKey = nil
            context.coordinator.pendingStateJson = stateJson
            context.coordinator.pendingStudioTarget = studioSyncTarget
            webView.loadFileURL(htmlUrl, allowingReadAccessTo: htmlUrl.deletingLastPathComponent())
            return
        }
        context.coordinator.applyState(
            to: webView,
            json: stateJson,
            studioTarget: studioSyncTarget
        )
    }
}

@available(iOS 27.1, *)
struct DuoAudience: View {
    @ObservedObject var stage: DuoStage
    var body: some View {
        GeometryReader { g in
            let w = min(g.size.width, g.size.height * 16 / 9)
            let h = w * 9 / 16
            ZStack(alignment: .top) {
                Color.black
                if let url = stage.deckHtmlUrl {
                    DuoDeckWebView(
                        htmlUrl: url,
                        deckMode: stage.deckMode,
                        stateJson: stage.deckStateJson,
                        studioSyncTarget: stage.studioSyncTarget
                    )
                    .frame(width: w, height: h)
                    if stage.cleared {
                        Color.black.frame(width: w, height: h)
                    }
                } else if !stage.cleared, let cue = stage.spoken, let image = stage.still {
                    Image(uiImage: image).resizable().frame(width: w, height: h).accessibilityHidden(true)
                    Text(cue.en).font(.system(size: w * 0.032, weight: .semibold))
                        .multilineTextAlignment(.center).minimumScaleFactor(0.45)
                        .padding(.horizontal, w * 0.035).frame(width: w, height: h / 4)
                        .foregroundStyle(.white)
                        .background(.black.opacity(0.62))
                }
            }.frame(width: w, height: h).position(x: g.size.width / 2, y: g.size.height / 2)
        }.background(.black)
    }
}

@available(iOS 27.1, *)
struct DuoSpeaker: View {
    @ObservedObject var stage: DuoStage
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(stage.displayCurrentZh)
                .font(.system(size: 44, weight: .semibold)).minimumScaleFactor(0.55).foregroundStyle(.white)
            if !stage.displayNextZh.isEmpty {
                Text(stage.displayNextZh).font(.title2).foregroundStyle(.white.opacity(0.72))
            }
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(.black).preferredColorScheme(.dark)
    }
}

@available(iOS 27.1, *)
private struct DuoStudioStageConsole: View {
    @ObservedObject var stage: DuoStage
    @State private var showSlidePicker = false
    @State private var showCamera = false
    @State private var showCompactPreview = true
    @State private var resyncPillVisible = false
    @State private var resyncHideTask: Task<Void, Never>?

    private static let bgCanvas = Color(red: 12.0 / 255.0, green: 10.0 / 255.0, blue: 9.0 / 255.0)
    private static let bgCard = Color(red: 22.0 / 255.0, green: 19.0 / 255.0, blue: 17.0 / 255.0)
    private static let accentAmber = Color(red: 246.0 / 255.0, green: 194.0 / 255.0, blue: 94.0 / 255.0)
    private static let accentTeal = Color(red: 143.0 / 255.0, green: 208.0 / 255.0, blue: 196.0 / 255.0)
    private static let inkPrimary = Color(red: 246.0 / 255.0, green: 236.0 / 255.0, blue: 214.0 / 255.0)

    private var slideTotal: Int {
        max(1, max(stage.studioSlideCount, stage.studioScript?.slideCount ?? 1))
    }

    private func twoToneSentence(_ text: String, spokenChars: Int) -> AttributedString {
        let split = DuoStudioFormatting.splitSpoken(text, spokenChars: spokenChars)
        var out = AttributedString()
        if !split.spoken.isEmpty {
            var s = AttributedString(split.spoken)
            s.foregroundColor = Self.accentAmber
            s.font = .system(size: 19, weight: .bold)
            out.append(s)
        }
        if !split.unsaid.isEmpty {
            var u = AttributedString(split.unsaid)
            u.foregroundColor = .white
            u.font = .system(size: 19, weight: .semibold)
            out.append(u)
        }
        return out
    }

    private func triggerResyncFlash() {
        resyncHideTask?.cancel()
        resyncPillVisible = true
        resyncHideTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1100))
            guard !Task.isCancelled else { return }
            resyncPillVisible = false
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                headerStrip
                Divider().overlay(Self.accentAmber.opacity(0.22))
                GeometryReader { g in
                    let isWide = g.size.width >= 640
                    if isWide {
                        HStack(alignment: .top, spacing: 18) {
                            scriptColumn
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            previewColumn(showToggle: false)
                                .frame(width: min(360, max(260, g.size.width * 0.38)))
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                    } else {
                        VStack(spacing: 10) {
                            previewColumn(showToggle: true)
                                .padding(.horizontal, 14)
                                .padding(.top, 10)
                            scriptColumn
                                .padding(.horizontal, 14)
                        }
                    }
                }
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture(minimumDistance: 28).onEnded { swipe in
                    let delta = swipe.translation
                    guard abs(delta.width) >= 56, abs(delta.width) > 1.6 * abs(delta.height) else { return }
                    stage.studioStepSlide(by: delta.width < 0 ? 1 : -1)
                })
            }
            .background(Self.bgCanvas.ignoresSafeArea())
            .navigationTitle(stage.pack.title.isEmpty ? "HDMI Stage" : stage.pack.title)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                bottomControls
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { stage.close() }
                        .fontWeight(.semibold)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if slideTotal > 1 {
                        Button("Slides") { showSlidePicker = true }
                    }
                    Menu {
                        Button("Camera rehearsal") { showCamera = true }
                        Button("End HDMI stage", role: .destructive) { stage.close() }
                    } label: {
                        Label("Stage options", systemImage: "ellipsis.circle")
                    }
                }
            }
            .sheet(isPresented: $showSlidePicker) {
                slidePickerSheet
            }
            .fullScreenCover(isPresented: $showCamera) {
                DuoCamera(stage: stage)
            }
            .onChange(of: stage.studioResyncPulseToken) { _, _ in
                triggerResyncFlash()
            }
            .onDisappear {
                resyncHideTask?.cancel()
            }
        }
        .preferredColorScheme(.dark)
    }

    private var headerStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(String(format: "SLIDE %02d / %02d", stage.studioSlideIdx + 1, slideTotal))
                    .font(.system(size: 12, weight: .heavy, design: .monospaced))
                    .foregroundStyle(Self.accentAmber)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if resyncPillVisible {
                    Text("RESYNCED")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .foregroundStyle(Self.accentTeal)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color(red: 21.0 / 255.0, green: 70.0 / 255.0, blue: 69.0 / 255.0), in: Capsule())
                }
                hdmiStatusBadge
                glassesStatusBadge
            }
            Text(stage.studioCurrentSlideTitle)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Self.inkPrimary)
                .lineLimit(1)
            if slideTotal > 1 {
                ScrollViewReader { stripProxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(0..<slideTotal, id: \.self) { idx in
                                let active = idx == stage.studioSlideIdx
                                Button {
                                    stage.studioJumpToSlide(idx)
                                } label: {
                                    Text(String(format: "%02d", idx + 1))
                                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                                        .foregroundStyle(active ? Color.white : Self.inkPrimary.opacity(0.75))
                                        .frame(minWidth: 34, minHeight: 28)
                                        .background(
                                            active ? Self.accentAmber.opacity(0.28) : Color.white.opacity(0.06),
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .stroke(active ? Self.accentAmber : Self.accentAmber.opacity(0.2), lineWidth: 1)
                                        )
                                }
                                .buttonStyle(.plain)
                                .id(idx)
                            }
                        }
                    }
                    .onChange(of: stage.studioSlideIdx) { _, nextSlide in
                        withAnimation(.easeInOut(duration: 0.2)) {
                            stripProxy.scrollTo(nextSlide, anchor: .center)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Self.bgCard)
    }

    private var hdmiStatusBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(stage.projector ? Color.green : Self.accentAmber)
                .frame(width: 7, height: 7)
            Text(stage.projector ? "HDMI LIVE" : "HDMI PREVIEW")
                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                .foregroundStyle(stage.projector ? Color.green : Self.accentAmber)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.07), in: Capsule())
    }

    private var glassesStatusBadge: some View {
        Text(stage.studioGlassesConnected ? "G2" : "PHONE")
            .font(.system(size: 10, weight: .heavy, design: .monospaced))
            .foregroundStyle(stage.studioGlassesConnected ? Self.accentTeal : Self.inkPrimary.opacity(0.62))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.07), in: Capsule())
    }

    private var scriptColumn: some View {
        let items = stage.studioCurrentSlideSentences
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if items.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(stage.studioCurrentSentence.isEmpty ? "Ready" : stage.studioCurrentSentence)
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.white)
                            if let nextLine = stage.studioUpcomingSentences.first, !nextLine.isEmpty {
                                Text(nextLine)
                                    .font(.body)
                                    .foregroundStyle(Self.inkPrimary.opacity(0.75))
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Self.bgCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else {
                        ForEach(items) { item in
                            let isCur = item.globalIdx == stage.studioGlobalSentenceIdx
                            let isPast = item.globalIdx < stage.studioGlobalSentenceIdx
                            Button {
                                stage.studioJumpToSentence(item.globalIdx)
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    Text(String(format: "%02d", item.localIdx + 1))
                                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                                        .foregroundStyle(isCur ? Self.accentAmber : Self.accentAmber.opacity(0.65))
                                        .padding(.top, 3)
                                        .frame(width: 22, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 4) {
                                        if isCur {
                                            Text(twoToneSentence(item.text, spokenChars: stage.studioSpokenChars))
                                                .multilineTextAlignment(.leading)
                                                .fixedSize(horizontal: false, vertical: true)
                                            Text("NOW · TAP TO RESYNC")
                                                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                                                .foregroundStyle(Self.accentTeal)
                                        } else {
                                            Text(item.text)
                                                .font(.system(size: 18, weight: .medium))
                                                .foregroundStyle(isPast ? Self.inkPrimary.opacity(0.45) : Self.inkPrimary.opacity(0.92))
                                                .multilineTextAlignment(.leading)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 11)
                                .background(
                                    isCur ? Self.accentAmber.opacity(0.16) : Color.white.opacity(isPast ? 0.025 : 0.05),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(
                                            isCur ? Self.accentAmber.opacity(0.88) : Self.accentAmber.opacity(isPast ? 0.08 : 0.16),
                                            lineWidth: isCur ? 1.5 : 1
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                            .id(item.globalIdx)
                        }
                    }

                    if let next = stage.studioNextSlidePreview {
                        Button {
                            stage.studioJumpToSlide(next.slideIdx)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(String(format: "NEXT SLIDE · %02d — %@", next.slideIdx + 1, next.title))
                                    .font(.system(size: 11, weight: .heavy, design: .monospaced))
                                    .foregroundStyle(Self.accentAmber)
                                if !next.opening.isEmpty {
                                    Text(next.opening)
                                        .font(.subheadline)
                                        .foregroundStyle(Self.inkPrimary.opacity(0.72))
                                        .lineLimit(2)
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Self.accentAmber.opacity(0.32), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, 18)
            }
            .onChange(of: stage.studioGlobalSentenceIdx) { _, nextIdx in
                withAnimation(.easeInOut(duration: 0.22)) {
                    proxy.scrollTo(nextIdx, anchor: .center)
                }
            }
        }
    }

    private func previewColumn(showToggle: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(stage.projector ? "External HDMI Output (16:9)" : "Audience Slide Preview (16:9)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Self.inkPrimary.opacity(0.78))
                Spacer()
                if showToggle {
                    Button(showCompactPreview ? "Hide Slide" : "Show Slide") {
                        showCompactPreview.toggle()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Self.accentAmber)
                }
            }
            if !showToggle || showCompactPreview {
                DuoAudience(stage: stage)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: showToggle ? 150 : nil)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Self.accentAmber.opacity(0.3), lineWidth: 1)
                    )
            }
            HStack(spacing: 8) {
                Text(stage.speech)
                    .font(.caption)
                    .foregroundStyle(Self.inkPrimary.opacity(0.68))
                    .lineLimit(2)
                Spacer()
                if stage.studioSentenceCount > 0 {
                    Text("\(stage.studioGlobalSentenceIdx + 1) / \(stage.studioSentenceCount)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Self.inkPrimary.opacity(0.62))
                }
            }
        }
    }

    private var bottomControls: some View {
        HStack(spacing: 6) {
            Button {
                stage.studioStepSlide(by: -1)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                    Text("Prev")
                }
                .font(.subheadline.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(stage.studioSlideIdx <= 0)

            Button {
                stage.studioToggleListen()
            } label: {
                Text(stage.state == "playing" ? "● LIVE" : "PAUSED")
                    .font(.subheadline.weight(.heavy))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(stage.state == "playing" ? Color(red: 21.0 / 255.0, green: 112.0 / 255.0, blue: 92.0 / 255.0) : Color.gray)

            Button {
                stage.studioJumpToSentence(stage.studioGlobalSentenceIdx)
            } label: {
                Text("↺ Resync")
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(Self.accentTeal)

            Button {
                stage.studioStepSlide(by: 1)
            } label: {
                HStack(spacing: 3) {
                    Text("Next")
                    Image(systemName: "chevron.right")
                }
                .font(.subheadline.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(stage.studioSlideIdx + 1 >= slideTotal)

            Button {
                stage.cleared.toggle()
            } label: {
                Text(stage.cleared ? "Show" : "Clear")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .buttonStyle(.bordered)
        }
        .controlSize(.regular)
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .background(Self.bgCard.opacity(0.96))
        .overlay(alignment: .top) {
            Divider().overlay(Self.accentAmber.opacity(0.22))
        }
    }

    private var slidePickerSheet: some View {
        NavigationStack {
            List(0..<slideTotal, id: \.self) { idx in
                Button {
                    stage.studioJumpToSlide(idx)
                    showSlidePicker = false
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(String(format: "SLIDE %02d", idx + 1))
                                .font(.caption.weight(.heavy))
                                .foregroundStyle(Self.accentAmber)
                            Text(stage.studioScript?.slideTitle(forSlide: idx) ?? "Slide \(idx + 1)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            if idx == stage.studioSlideIdx {
                                Spacer()
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Self.accentTeal)
                            }
                        }
                        let opening = stage.studioScript?.openingSentence(forSlide: idx) ?? ""
                        if !opening.isEmpty {
                            Text(opening)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .navigationTitle("Jump to Slide")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel") { showSlidePicker = false }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

@available(iOS 27.1, *)
struct DuoConsole: View {
    @ObservedObject var stage: DuoStage
    @State private var picker = false
    @State private var camera = false
    @Environment(\.isSceneCaptured) private var captured
    var body: some View {
        Group {
            if captured {
                DuoAudience(stage: stage)
            } else if stage.isStudioDeckMode {
                DuoStudioStageConsole(stage: stage)
            } else {
                NavigationStack {
                    GeometryReader { g in
                        ScrollView {
                            let layout = g.size.width >= 640 ? AnyLayout(HStackLayout(alignment: .top, spacing: 28)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
                            layout {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text(stage.index.map { "Cue \($0 + 1)\(stage.pack.cues.isEmpty ? "" : " of \(stage.pack.cues.count)")" } ?? "Opening line")
                                        .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                                        .accessibilityAction(named: "Next cue") { stage.stepCue(by: 1) }
                                        .accessibilityAction(named: "Previous cue") { stage.stepCue(by: -1) }
                                    Text(stage.displayCurrentZh).font(.title.weight(.semibold))
                                    if !stage.displayNextZh.isEmpty {
                                        Text("Next").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                        Text(stage.displayNextZh).font(.title3)
                                    }
                                    Text("Swipe left for next cue, right for previous")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(stage.projector ? "Audience display available" : "Audience preview")
                                        .font(.subheadline.weight(.semibold))
                                    DuoAudience(stage: stage).aspectRatio(16/9, contentMode: .fit)
                                    Text(stage.speech).font(.footnote).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.padding()
                        }
                        .contentShape(Rectangle())
                        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { swipe in
                            let delta = swipe.translation
                            guard abs(delta.width) >= 48, abs(delta.width) > 1.5 * abs(delta.height) else { return }
                            stage.stepCue(by: delta.width < 0 ? 1 : -1)
                        })
                    }
                    .navigationTitle("Stage").navigationBarTitleDisplayMode(.inline)
                    .safeAreaInset(edge: .bottom) {
                        HStack {
                            Button(stage.state == "playing" ? "Hold" : (stage.state == "idle" ? "Start" : "Resume")) {
                                if stage.isDeckMode {
                                    stage.command("deckToggleListen", 0)
                                } else {
                                    stage.command(stage.state == "playing" ? "hold" : (stage.canListen ? "play" : "playManual"), 0)
                                }
                            }.buttonStyle(.borderedProminent).disabled(!stage.prepared || stage.state == "finished")
                            if !stage.pack.cues.isEmpty {
                                Button("Cues") { picker = true }.buttonStyle(.bordered)
                            }
                            Button(stage.cleared ? "Show" : "Clear") { stage.cleared.toggle() }.buttonStyle(.bordered)
                        }.controlSize(.large).padding(8).frame(maxWidth: .infinity)
                    }
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Menu {
                                Button("Camera rehearsal") { camera = true }
                                Button("End presentation", role: .destructive) { stage.close() }
                            } label: { Label("Stage options", systemImage: "ellipsis.circle") }
                        }
                    }
                    .sheet(isPresented: $picker) {
                        NavigationStack {
                            List(stage.pack.cues.indices, id: \.self) { i in
                                Button {
                                    if stage.isDeckMode {
                                        stage.command("deckSetSlide", stage.pack.cues[i].slide)
                                    } else {
                                        stage.command(stage.canListen && stage.prepared ? "resumeHere" : "resumeHereManual", i)
                                    }
                                    picker = false
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text("Resume at cue \(i + 1)").font(.caption).foregroundStyle(.secondary)
                                        Text(stage.pack.cues[i].zh).foregroundStyle(.primary)
                                    }
                                }
                            }.navigationTitle("Choose a cue")
                                .toolbar { Button("Cancel") { picker = false } }
                        }
                    }
                    .fullScreenCover(isPresented: $camera) { DuoCamera(stage: stage) }
                }
            }
        }.duoExternalAudience(stage: stage)
    }
}

@available(iOS 27.1, *)
private struct DuoCamera: View {
    @ObservedObject var stage: DuoStage
    @Environment(\.dismiss) private var dismiss
    @State private var camera = StageCapture()
    @State private var message = "Opening camera…"
    @State private var outer = false
    var body: some View {
        VStack(spacing: 12) {
            DuoCameraPreview(session: camera.session)
                .duoCameraPrompt(stage: stage, outer: $outer)
            Text(message.isEmpty ? (outer ? "Outer speaker prompt available" : "Outer speaker prompt unavailable") : message)
            Button("End camera rehearsal") { dismiss() }.buttonStyle(.borderedProminent)
        }.padding().task {
            guard await AVCaptureDevice.requestAccess(for: .video), !Task.isCancelled,
                  let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: device), camera.configure(input) else {
                message = "Camera unavailable"; return
            }
            message = ""
            camera.start()
        }.onDisappear {
            camera.stop()
        }
    }
}

/// Configure before starting; serialize every session mutation with the same queue
/// even when SwiftUI recreates the view during capture or dismissal.
private final class StageCapture: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "easy2see.stage.camera")
    func configure(_ input: AVCaptureDeviceInput) -> Bool {
        queue.sync {
            guard session.canAddInput(input) else { return false }
            session.automaticallyConfiguresApplicationAudioSession = false
            session.addInput(input)
            return true
        }
    }
    func start() { queue.async { self.session.startRunning() } }
    func stop() { queue.async { if self.session.isRunning { self.session.stopRunning() } } }
}

private struct DuoCameraPreview: UIViewRepresentable {
    final class Preview: UIView { override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self } }
    let session: AVCaptureSession
    func makeUIView(context: Context) -> Preview {
        let view = Preview()
        if let layer = view.layer as? AVCaptureVideoPreviewLayer { layer.session = session; layer.videoGravity = .resizeAspect }
        return view
    }
    func updateUIView(_ uiView: Preview, context: Context) {}
}

/// The external-display and camera-prompt accessories ship in the iOS 27 SDK.
/// Xcode 27 is the first Xcode with that SDK and the first with Swift 6.4, so
/// the compiler version stands in for the SDK version: app builds keep both
/// accessories, and package CI on an older Xcode (iOS 26 SDK, no
/// `sceneAccessory`) compiles the pass-through instead.
@available(iOS 27.1, *)
private extension View {
    @ViewBuilder
    func duoExternalAudience(stage: DuoStage) -> some View {
        #if compiler(>=6.4)
        self.sceneAccessory {
            ExternalNonInteractiveAccessory {
                DuoAudience(stage: stage).ignoresSafeArea()
            }
            .onAvailabilityChange { stage.projector = $0 }
        }
        #else
        let _ = stage
        self
        #endif
    }

    @ViewBuilder
    func duoCameraPrompt(stage: DuoStage, outer: Binding<Bool>) -> some View {
        #if compiler(>=6.4)
        self.sceneAccessory {
            CameraCaptureAccessory {
                DuoSpeaker(stage: stage)
            }
            .onAvailabilityChange { outer.wrappedValue = $0 }
        }
        #else
        let _ = (stage, outer)
        self
        #endif
    }
}
#endif
