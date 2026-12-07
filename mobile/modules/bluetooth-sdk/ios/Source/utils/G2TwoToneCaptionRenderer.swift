import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pure CoreGraphics + CoreText two-brightness 4-bit grayscale renderer for Even Realities G2.
///
/// Renders Traditional Chinese (and mixed English) teleprompter captions into a 400×200 (2×2 tiles
/// of 200×100) 4-bit grayscale framebuffer centered on the G2's 576×288 micro-LED waveguide:
///   - Spoken prefix `[0 ..< spokenChars)` of `text`: max brightness (4-bit level 15/15).
///   - Unsaid tail `[spokenChars ..< text.utf16.count)` and `upcoming`: dimmer (default 7/15).
///   - Rows are packed strictly inside the top (`0..<100`) and bottom (`100..<200`) 100px tile
///     bands so no glyph ever straddles the horizontal tile seam at `y = 100`.
///
/// Platform-portable across iOS 15.1+ and macOS 13+ so SwiftPM tests can verify typography,
/// kinsoku wrapping, window scrolling, 4-bit quantization, and PNG previews directly on macOS.
enum G2TwoToneCaptionRenderer {
    static let canvasWidth: Int = 576
    static let canvasHeight: Int = 288
    static let defaultBoxX: Int32 = 88
    static let defaultBoxY: Int32 = 44
    static let defaultBoxWidth: Int = 400
    static let defaultBoxHeight: Int = 200
    static let tileWidth: Int = 200
    static let tileHeight: Int = 100
    static let maxBrightnessLevel: UInt8 = 15
    static let defaultDimLevel: UInt8 = 7
    static let defaultFontSize: CGFloat = 24
    static let splitHairlineYOffsetFromSeam: Int = 2

    enum LayoutMode: String, Equatable {
        case inline = "inline"
        case splitBilingual = "split_bilingual"
    }

    struct Input: Equatable {
        let current: String
        let spokenChars: Int
        let upcoming: String
        let secondary: String
        let layout: LayoutMode
        let width: Int
        let height: Int
        let dimLevel: UInt8
        let fontSize: CGFloat

        init(
            current: String,
            spokenChars: Int,
            upcoming: String = "",
            secondary: String = "",
            layout: LayoutMode = .inline,
            width: Int = G2TwoToneCaptionRenderer.defaultBoxWidth,
            height: Int = G2TwoToneCaptionRenderer.defaultBoxHeight,
            dimLevel: UInt8 = G2TwoToneCaptionRenderer.defaultDimLevel,
            fontSize: CGFloat = G2TwoToneCaptionRenderer.defaultFontSize
        ) {
            self.current = current
            self.spokenChars = max(0, min(current.utf16.count, spokenChars))
            self.upcoming = upcoming
            self.secondary = secondary
            self.layout = layout
            self.width = max(20, min(G2TwoToneCaptionRenderer.defaultBoxWidth, width))
            self.height = max(20, min(G2TwoToneCaptionRenderer.defaultBoxHeight, height))
            self.dimLevel = max(1, min(14, dimLevel))
            self.fontSize = max(12, min(40, fontSize))
        }
    }

    struct WrappedLine: Equatable {
        let text: String
        let isCurrent: Bool
        /// UTF-16 code units from the start of `text` that are already spoken (bright).
        let spokenUTF16: Int
        /// True on the first line of `upcoming` so the layout inserts a clean vertical paragraph gap.
        let startsUpcomingSection: Bool
        /// True on subsequent `\n`-separated clauses inside `upcoming`.
        let startsUpcomingClause: Bool
    }

    struct PlacedLine: Equatable {
        let line: WrappedLine
        /// Top edge of the row in top-down canvas coordinates (`0 ..< height`).
        let topY: CGFloat
        /// Baseline in top-down canvas coordinates.
        let baselineY: CGFloat
        /// Tile row band (`0` = top 100px tile band, `1` = bottom 100px tile band).
        let band: Int
    }

    struct RenderOutput {
        let width: Int
        let height: Int
        /// 8-bit grayscale pixels (`width * height`), where every byte is `nibble * 17` (`0..255`),
        /// preserving exact 4-bit levels `0..15` losslessly through `G2.build4BitBmp` (`byte >> 4`).
        let grayscalePixels: Data
        /// Exact 4-bit nibble values `0..15` (`width * height`).
        let nibbles: [UInt8]
        let allLines: [WrappedLine]
        let visibleLines: [PlacedLine]
        let windowStart: Int
    }

    // Characters forbidden at the start of a wrapped line (kinsoku shori, including Tibetan shad/tsheg).
    private static let noStartChars: Set<Character> = Set([
        "，", "。", "、", "；", "：", "！", "？", "）", "」", "』", "》", "】", "〕", "〉",
        "…", "—", "·", ".", ",", "!", "?", ";", ":", ")", "]", "}",
        "།", "༎", "་",
    ])

    // Characters forbidden at the end of a wrapped line (kinsoku shori).
    private static let noEndChars: Set<Character> = Set([
        "（", "「", "『", "《", "【", "〔", "〈", "(", "[", "{",
    ])

    private static let horizontalPadding: CGFloat = 4

    private static let monlamTibetanFont: CTFont? = {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundleName = "MentraBluetoothSDKFonts"
        guard let url = Bundle(for: G2.self).url(forResource: bundleName, withExtension: "bundle")
            ?? Bundle.main.url(forResource: bundleName, withExtension: "bundle"),
            let bundle = Bundle(url: url)
        else { return nil }
        #endif
        guard let url = bundle.url(forResource: "MonlamTBslim-bitmap-1bit-16-24-32px", withExtension: "ttf"),
              let descriptor = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])?.first
        else { return nil }

        // At 24 px even ordinary stacked syllables exceed the 30 px row budget.
        // Use the 16 px strike to keep three Tibetan rows per 100 px tile band.
        let font = CTFontCreateWithFontDescriptor(descriptor, 16, nil)
        return fontSupportsTibetan(font) ? font : nil
    }()

    /// True if `text` contains any Tibetan Unicode scalar (`U+0F00..U+0FFF`).
    static func containsTibetan(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value >= 0x0F00 && $0.value <= 0x0FFF }
    }

    /// Verifies that `font` actually maps core Tibetan Unicode codepoints (`བ ཀ ་ །`) to non-zero
    /// glyphs so CoreText can never silently fall back to a Latin/CJK-only font that renders `?`/boxes.
    static func fontSupportsTibetan(_ font: CTFont) -> Bool {
        var sample: [UniChar] = [0x0F56, 0x0F40, 0x0F0B, 0x0F0D]
        var glyphs = [CGGlyph](repeating: 0, count: sample.count)
        return CTFontGetGlyphsForCharacters(font, &sample, &glyphs, sample.count)
            && glyphs.allSatisfy { $0 != 0 }
    }

    /// Prefer the bundled bitmap font, with the system Tibetan cascade if it cannot be loaded.
    static func resolveTibetanFont(size: CGFloat) -> CTFont {
        if let monlamTibetanFont {
            return monlamTibetanFont
        }
        let clampedSize = min(22, max(12, size))
        let candidates = [
            "Kailasa-Bold",
            "Kailasa",
            "NotoSansTibetan-Bold",
            "NotoSansTibetan",
            "NotoSerifTibetan-Bold",
            "NotoSerifTibetan",
        ]
        for name in candidates {
            let desc = CTFontDescriptorCreateWithNameAndSize(name as CFString, clampedSize)
            if let matched = CTFontDescriptorCreateMatchingFontDescriptor(desc, nil) {
                let candidate = CTFontCreateWithFontDescriptor(matched, clampedSize, nil)
                if fontSupportsTibetan(candidate) {
                    return candidate
                }
            }
            let direct = CTFontCreateWithName(name as CFString, clampedSize, nil)
            if fontSupportsTibetan(direct) {
                return direct
            }
        }
        let base = resolveFont(size: clampedSize)
        let probe = "བཀྲ་ཤིས་བདེ་ལེགས།" as CFString
        let cascade = CTFontCreateForString(base, probe, CFRange(location: 0, length: CFStringGetLength(probe)))
        if fontSupportsTibetan(cascade) {
            return cascade
        }
        return base
    }

    /// Resolve the best band font for `text`: Monlam for Tibetan bands,
    /// `PingFangTC-Semibold` for CJK/Latin bands.
    static func resolveFont(size: CGFloat, forText text: String) -> CTFont {
        containsTibetan(text) ? resolveTibetanFont(size: size) : resolveFont(size: size)
    }

    /// Resolve a crisp Traditional Chinese semibold font available offline on both iOS and macOS.
    static func resolveFont(size: CGFloat) -> CTFont {
        let candidates = [
            "PingFangTC-Semibold",
            "PingFangTC-Medium",
            "STHeitiTC-Medium",
            "HiraginoSans-W6",
            ".PingFangTC-Semibold",
        ]
        for name in candidates {
            let desc = CTFontDescriptorCreateWithNameAndSize(name as CFString, size)
            if let matched = CTFontDescriptorCreateMatchingFontDescriptor(desc, nil) {
                return CTFontCreateWithFontDescriptor(matched, size, nil)
            }
        }
        return CTFontCreateUIFontForLanguage(.system, size, "zh-Hant" as CFString)
            ?? CTFontCreateWithName("HelveticaNeue-Medium" as CFString, size, nil)
    }

    /// Gamma-compensated 8-bit coverage (`0..255`) → 4-bit waveguide level (`0..targetLevel`).
    /// Eliminates low-alpha halo (`< 36`) for a spotless black waveguide background while lifting
    /// thin Traditional Chinese strokes so complex glyphs stay crisp even when dimmed to 7/15.
    static func makeCoverageLUT(targetLevel: UInt8) -> [UInt8] {
        let target = Double(max(1, min(15, targetLevel)))
        let minActive: UInt8 = targetLevel >= 6 ? 2 : 1
        return (0 ..< 256).map { alpha in
            if alpha < 36 { return 0 }
            let norm = Double(alpha) / 255.0
            let lifted = pow(norm, 0.72)
            let quantized = Int((lifted * target).rounded())
            return UInt8(min(Int(targetLevel), max(Int(minActive), quantized)))
        }
    }

    /// Wrap one paragraph into lines fitting `maxWidth` with CoreText and CJK kinsoku rules.
    static func wrapParagraph(
        _ text: String,
        font: CTFont,
        maxWidth: CGFloat,
        isCurrent: Bool,
        spokenChars: Int,
        startsUpcomingSection: Bool,
        startsUpcomingClause: Bool
    ) -> [WrappedLine] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let ns = text as NSString
        let totalUTF16 = ns.length
        let isTibetan = containsTibetan(text)
        var attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
        ]
        // Omit kCTLigatureAttributeName=0 on Tibetan so OpenType vertical conjunct shaping stays intact.
        if !isTibetan {
            attrs[NSAttributedString.Key(kCTLigatureAttributeName as String)] = 0
        }
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let typesetter = CTTypesetterCreateWithAttributedString(attrStr)

        var lines: [WrappedLine] = []
        var start = 0
        let hangSlack: CGFloat = 6

        while start < totalUTF16 {
            // Skip leading ASCII spaces on wrapped continuation lines (preserve offset accuracy on line 0).
            if start > 0 {
                while start < totalUTF16 {
                    let ch = ns.character(at: start)
                    if ch == 0x20 { start += 1 } else { break }
                }
                if start >= totalUTF16 { break }
            }

            let rawCount = CTTypesetterSuggestLineBreak(typesetter, start, Double(maxWidth))
            var end = min(totalUTF16, start + max(1, rawCount))

            // Adjust break point for kinsoku rules when not at paragraph end.
            if end < totalUTF16 {
                let nextRange = ns.rangeOfComposedCharacterSequence(at: end)
                let nextStr = ns.substring(with: nextRange)
                if let nextChar = nextStr.first, noStartChars.contains(nextChar) {
                    // Prefer hanging 1 punctuation glyph if it fits within tiny slack.
                    let extendedEnd = nextRange.location + nextRange.length
                    let testLine = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: extendedEnd - start))
                    let testWidth = CTLineGetTypographicBounds(testLine, nil, nil, nil)
                    if CGFloat(testWidth) <= maxWidth + hangSlack {
                        end = extendedEnd
                    } else if end > start {
                        // Pull back one composed character onto the next line with its punctuation.
                        let prevRange = ns.rangeOfComposedCharacterSequence(at: end - 1)
                        if prevRange.location > start {
                            let prevStr = ns.substring(with: prevRange)
                            if let prevChar = prevStr.first, !noEndChars.contains(prevChar) {
                                end = prevRange.location
                            }
                        }
                    }
                }
            }

            if end < totalUTF16 && end > start {
                let lastRange = ns.rangeOfComposedCharacterSequence(at: end - 1)
                let lastStr = ns.substring(with: lastRange)
                if let lastChar = lastStr.first, noEndChars.contains(lastChar), lastRange.location > start {
                    end = lastRange.location
                }
            }

            // Guarantee forward progress even on pathological single-glyph narrow widths.
            if end <= start {
                let firstRange = ns.rangeOfComposedCharacterSequence(at: start)
                end = firstRange.location + firstRange.length
            }

            let lineLen = end - start
            let lineStr = ns.substring(with: NSRange(location: start, length: lineLen))
            let lineSpoken: Int
            if isCurrent {
                lineSpoken = max(0, min(lineLen, spokenChars - start))
            } else {
                lineSpoken = 0
            }

            let isFirst = lines.isEmpty
            lines.append(WrappedLine(
                text: lineStr,
                isCurrent: isCurrent,
                spokenUTF16: lineSpoken,
                startsUpcomingSection: isFirst && startsUpcomingSection,
                startsUpcomingClause: isFirst && startsUpcomingClause
            ))
            start = end
        }

        return lines
    }

    static func secondaryFontSize(for primarySize: CGFloat) -> CGFloat {
        max(12, min(22, (primarySize * 0.92).rounded()))
    }

    /// Compute visible window and per-row Y coordinates strictly inside each 100px tile band.
    static func layout(_ input: Input, font: CTFont) -> (allLines: [WrappedLine], visible: [PlacedLine], windowStart: Int) {
        if input.layout == .splitBilingual {
            let priFont = containsTibetan(input.current) ? resolveTibetanFont(size: input.fontSize) : font
            let secFont = resolveFont(size: secondaryFontSize(for: input.fontSize), forText: input.secondary)
            return layoutSplitBilingual(input, primaryFont: priFont, secondaryFont: secFont)
        }
        let inlineFont = containsTibetan(input.current) || containsTibetan(input.upcoming)
            ? resolveTibetanFont(size: input.fontSize)
            : font
        return layoutInline(input, font: inlineFont)
    }

    /// Fixed top/bottom two-band bilingual layout on G2's 400×200 (2×2 tile) canvas:
    /// - Band 0 (`y = 0..99`, Tiles 0–1): dim `secondary` (heard original), compact font, tail-anchored
    ///   (last 3 lines, bottom-aligned above the `y = 98` hairline so heard & translated text meet cleanly).
    /// - Band 1 (`y = 100..199`, Tiles 2–3): bright `current` (target translation), primary font,
    ///   tail-anchored (last 3 lines, placed strictly inside `y = 104..198`, zero `y = 100` seam crossing).
    private static func layoutSplitBilingual(
        _ input: Input,
        primaryFont: CTFont,
        secondaryFont: CTFont
    ) -> (allLines: [WrappedLine], visible: [PlacedLine], windowStart: Int) {
        let contentWidth = max(16, CGFloat(input.width) - horizontalPadding * 2)

        func wrapMultiline(_ text: String, font: CTFont, isCurrent: Bool) -> [WrappedLine] {
            let paragraphs = text
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            var out: [WrappedLine] = []
            for para in paragraphs {
                let len = (para as NSString).length
                let wrapped = wrapParagraph(
                    para,
                    font: font,
                    maxWidth: contentWidth,
                    isCurrent: isCurrent,
                    spokenChars: isCurrent ? len : 0,
                    startsUpcomingSection: false,
                    startsUpcomingClause: false
                )
                out.append(contentsOf: wrapped)
            }
            return out
        }

        let secondaryLines = wrapMultiline(input.secondary, font: secondaryFont, isCurrent: false)
        let primaryLines = wrapMultiline(input.current, font: primaryFont, isCurrent: true)
        let allLines = secondaryLines + primaryLines
        guard !allLines.isEmpty else { return ([], [], 0) }

        let hasTwoTileBands = input.height > tileHeight
        let band0Top: CGFloat = 0
        let band0H: CGFloat = hasTwoTileBands ? CGFloat(tileHeight) : floor(CGFloat(input.height) / 2)
        let band1Top: CGFloat = hasTwoTileBands ? CGFloat(tileHeight) : band0H
        let band1H: CGFloat = CGFloat(input.height) - band1Top

        var placed: [PlacedLine] = []

        // Band 0: dim secondary text (tail-anchored, last up to 3 lines, bottom-aligned above y = 98 hairline).
        if !secondaryLines.isEmpty && band0H >= 20 {
            let secIsTibetan = containsTibetan(input.secondary)
            let secSize = CTFontGetSize(secondaryFont)
            let secAscent = CTFontGetAscent(secondaryFont)
            let secDescent = CTFontGetDescent(secondaryFont)
            let secInkH = secIsTibetan
                ? min(29, ceil(secAscent + secDescent))
                : min(ceil(secAscent + secDescent), ceil(secSize * 1.16))
            let secMinStep = secIsTibetan ? 30 : ceil(secSize * 1.25)
            // Keep y = 97..99 strictly clear of top-band text (hairline sits at y = 98, seam at y = 100).
            let hairlineClearance: CGFloat = hasTwoTileBands ? 3 : 2
            let topInset: CGFloat = hasTwoTileBands ? (secIsTibetan ? 2 : 4) : 1
            let bottomMargin: CGFloat = hasTwoTileBands ? (secIsTibetan ? 3 : 4) : 1
            let regionH = max(16, band0H - hairlineClearance - topInset - bottomMargin)
            let cap = min(3, max(1, Int(floor((band0H - hairlineClearance) / max(16, secMinStep)))))
            let visibleSec = Array(secondaryLines.suffix(cap))
            let count = visibleSec.count
            let lineInkH = min(secInkH, floor(regionH / CGFloat(max(1, count))))
            let maxGap: CGFloat = secIsTibetan ? 2 : 5
            let gap: CGFloat = count > 1
                ? min(maxGap, max(secIsTibetan ? 1 : 2, floor((regionH - CGFloat(count) * lineInkH) / CGFloat(count - 1))))
                : 0
            let totalH = CGFloat(count) * lineInkH + CGFloat(max(0, count - 1)) * gap
            let regionBottom = band0Top + band0H - hairlineClearance - bottomMargin
            let startY = max(band0Top + topInset, regionBottom - totalH)
            let baselineOffset = secIsTibetan
                ? min(ceil(secAscent), max(1, lineInkH - ceil(secDescent * 0.72)))
                : min(ceil(secSize * 0.92), max(1, lineInkH - max(4, floor(secDescent * 0.8))))

            var y = startY
            let maxBaseline = secIsTibetan
                ? (band0Top + band0H - hairlineClearance - ceil(secDescent * 0.72))
                : regionBottom
            for line in visibleSec {
                let baselineY = min(maxBaseline, y + baselineOffset)
                placed.append(PlacedLine(line: line, topY: y, baselineY: baselineY, band: 0))
                y += lineInkH + gap
            }
        }

        // Band 1: bright primary translation text (tail-anchored, last up to 3 lines, strictly inside y = 104..198).
        if !primaryLines.isEmpty && band1H >= 20 {
            let priIsTibetan = containsTibetan(input.current)
            let priSize = priIsTibetan ? CTFontGetSize(primaryFont) : input.fontSize
            let priAscent = CTFontGetAscent(primaryFont)
            let priDescent = CTFontGetDescent(primaryFont)
            let priInkH = priIsTibetan
                ? min(29, ceil(priAscent + priDescent))
                : min(ceil(priAscent + priDescent), ceil(priSize * 1.16))
            let priMinStep = priIsTibetan ? 30 : ceil(priSize * 1.25)
            let topInset: CGFloat = hasTwoTileBands ? 4 : 2
            let bottomInset: CGFloat = 2
            let regionH = max(16, band1H - topInset - bottomInset)
            let cap = min(3, max(1, Int(floor(band1H / max(16, priMinStep)))))
            let visiblePri = Array(primaryLines.suffix(cap))
            let count = visiblePri.count
            let lineInkH = min(priInkH, floor(regionH / CGFloat(max(1, count))))
            let gap: CGFloat = count > 1
                ? min(priIsTibetan ? 2 : 4, max(priIsTibetan ? 1 : 2, floor((regionH - CGFloat(count) * lineInkH) / CGFloat(count - 1))))
                : 0
            let baselineOffset = priIsTibetan
                ? min(ceil(priAscent), max(1, lineInkH - ceil(priDescent * 0.72)))
                : min(ceil(priSize * 0.92), max(1, lineInkH - max(4, floor(priDescent * 0.8))))

            var y = band1Top + topInset
            let maxBaseline = band1Top + band1H - (priIsTibetan ? ceil(priDescent * 0.72) : max(4, floor(priDescent * 0.8)))
            for line in visiblePri {
                let baselineY = min(maxBaseline, y + baselineOffset)
                placed.append(PlacedLine(line: line, topY: y, baselineY: baselineY, band: 1))
                y += lineInkH + gap
            }
        }

        return (allLines, placed, 0)
    }

    private static func layoutInline(_ input: Input, font: CTFont) -> (allLines: [WrappedLine], visible: [PlacedLine], windowStart: Int) {
        let contentWidth = max(16, CGFloat(input.width) - horizontalPadding * 2)
        let isTibetan = containsTibetan(input.current) || containsTibetan(input.upcoming)

        var currentLines: [WrappedLine] = []
        if !input.current.isEmpty {
            // Split `input.current` on explicit newlines while preserving exact UTF-16 `spokenChars`
            // offsets across every paragraph so rolling multi-line captions (e.g. CaptionsFormatter
            // output) never pass raw `\n` scalars into `CTLineDraw`.
            let nsCurrent = input.current as NSString
            let totalLen = nsCurrent.length
            var paraStart = 0
            while paraStart < totalLen {
                let searchRange = NSRange(location: paraStart, length: totalLen - paraStart)
                let nlRange = nsCurrent.rangeOfCharacter(from: .newlines, options: [], range: searchRange)
                let paraEnd = nlRange.location == NSNotFound ? totalLen : nlRange.location
                if paraEnd > paraStart {
                    let rawPara = nsCurrent.substring(with: NSRange(location: paraStart, length: paraEnd - paraStart))
                    let paraSpoken = max(0, min(paraEnd - paraStart, input.spokenChars - paraStart))
                    let wrapped = wrapParagraph(
                        rawPara,
                        font: font,
                        maxWidth: contentWidth,
                        isCurrent: true,
                        spokenChars: paraSpoken,
                        startsUpcomingSection: false,
                        startsUpcomingClause: false
                    )
                    currentLines.append(contentsOf: wrapped)
                }
                if nlRange.location == NSNotFound {
                    break
                }
                paraStart = nlRange.location + nlRange.length
            }
        }

        var upcomingLines: [WrappedLine] = []
        let rawUpcomingClauses = input.upcoming
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        for (idx, clause) in rawUpcomingClauses.enumerated() {
            let wrapped = wrapParagraph(
                clause,
                font: font,
                maxWidth: contentWidth,
                isCurrent: false,
                spokenChars: 0,
                startsUpcomingSection: idx == 0 && !currentLines.isEmpty,
                startsUpcomingClause: idx > 0
            )
            upcomingLines.append(contentsOf: wrapped)
        }

        let allLines = currentLines + upcomingLines
        guard !allLines.isEmpty else { return ([], [], 0) }

        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        // Tibetan stacked conjuncts need up to 29px ink height and a 30px row
        // step -> 3 crisp rows inside each 100px tile band (6 full lines across 400x200).
        // PingFang TC's nominal ascent+descent (~1.32x fontSize) has ~6px empty headroom; using
        // ~1.16x fontSize (28px at 24pt) keeps 3 rows cleanly inside each 100px tile band.
        let visualInkHeight = isTibetan
            ? min(29, ceil(ascent + descent))
            : min(ceil(ascent + descent), ceil(input.fontSize * 1.16))
        let minRowStep = isTibetan ? 30 : ceil(input.fontSize * 1.25)
        let numBands = max(1, (input.height + tileHeight - 1) / tileHeight)

        var bandCapacities: [Int] = []
        var bandTops: [CGFloat] = []
        var bandHeights: [CGFloat] = []
        for b in 0 ..< numBands {
            let bTop = CGFloat(b * tileHeight)
            let bH = CGFloat(min(tileHeight, input.height - b * tileHeight))
            bandTops.append(bTop)
            bandHeights.append(bH)
            let cap = max(1, Int(floor(bH / max(16, minRowStep))))
            bandCapacities.append(cap)
        }
        let maxVisible = bandCapacities.reduce(0, +)

        // Choose windowStart:
        // - Full-bright rolling translation mode (empty `upcoming`, all spoken): tail-anchor to
        //   the freshest `maxVisible` lines (6 full lines of crisp Tibetan on Even G2!).
        // - For 95% of teleprompter clauses (currentLines.count <= maxVisible - 2, i.e. <= 4 lines),
        //   pin windowStart = 0 so text stays 100% stationary while brightness sweeps across it.
        // - For long teleprompter clauses (5+ lines), scroll smoothly keeping 1 spoken context line
        //   above the active line so upcoming text enters underneath as the speaker progresses.
        var windowStart = 0
        if input.upcoming.isEmpty && input.spokenChars >= input.current.utf16.count && allLines.count > maxVisible {
            windowStart = max(0, allLines.count - maxVisible)
        } else if currentLines.count > max(1, maxVisible - 2) && allLines.count > maxVisible {
            var activeLine = 0
            if input.spokenChars > 0 {
                // Derive active line directly from each WrappedLine's exact spokenUTF16 offset
                // (avoids drift when continuation lines trim leading ASCII spaces in mixed text).
                activeLine = max(0, currentLines.count - 1)
                for (i, line) in currentLines.enumerated() {
                    let lineLen = (line.text as NSString).length
                    if line.spokenUTF16 < lineLen {
                        activeLine = i
                        break
                    }
                }
            }
            let desired = max(0, activeLine - 1)
            windowStart = min(desired, max(0, allLines.count - maxVisible))
        }

        let visibleSlice = Array(allLines[windowStart ..< min(allLines.count, windowStart + maxVisible)])
        var placed: [PlacedLine] = []
        var cursor = 0

        // Place lines band by band so NO glyph crosses the 100px tile boundary.
        for b in 0 ..< numBands {
            guard cursor < visibleSlice.count else { break }
            let count = min(bandCapacities[b], visibleSlice.count - cursor)
            let bandLines = Array(visibleSlice[cursor ..< (cursor + count)])
            cursor += count

            let bTop = bandTops[b]
            let bH = bandHeights[b]
            let lineInkH = min(visualInkHeight, floor(bH / CGFloat(max(1, count))))

            let hasIntraBandParaBreak = bandLines.dropFirst().contains(where: \.startsUpcomingSection)
            let topInset: CGFloat
            if b > 0 && bandLines[0].startsUpcomingSection {
                topInset = 7
            } else if isTibetan {
                topInset = b == 0 ? 2 : 3
            } else if hasIntraBandParaBreak {
                topInset = 1
            } else {
                topInset = 2
            }
            let bottomInset: CGFloat = isTibetan ? 3 : (hasIntraBandParaBreak ? 1 : 2)
            let usableH = max(0, bH - topInset - bottomInset)
            let slack = max(0, usableH - CGFloat(count) * lineInkH)

            var gaps = [CGFloat](repeating: 0, count: max(0, count - 1))
            var remainingSlack = slack

            // Reserve base intra-paragraph gap first so wrapped lines never collide.
            if count > 1 {
                let baseGap = min(isTibetan ? 2 : 2, floor(remainingSlack / CGFloat(count - 1)))
                for g in 0 ..< gaps.count {
                    gaps[g] += baseGap
                }
                remainingSlack -= baseGap * CGFloat(count - 1)
            }
            // Allocate clear vertical paragraph gap before the upcoming section inside this band.
            for idx in 1 ..< count where bandLines[idx].startsUpcomingSection {
                let paraGap = min(remainingSlack, 8)
                gaps[idx - 1] += paraGap
                remainingSlack -= paraGap
            }
            // Allocate subtle gap before subsequent upcoming clauses if slack remains.
            for idx in 1 ..< count where bandLines[idx].startsUpcomingClause && !bandLines[idx].startsUpcomingSection {
                let clauseGap = min(remainingSlack, 2)
                gaps[idx - 1] += clauseGap
                remainingSlack -= clauseGap
            }
            // Distribute any leftover slack evenly (capped so rows don't drift too far apart).
            if count > 1 && remainingSlack > 0 {
                let perGap = min(isTibetan ? 2 : 3, floor(remainingSlack / CGFloat(count - 1)))
                for g in 0 ..< gaps.count {
                    gaps[g] += perGap
                }
            }

            var y = bTop + topInset
            let descMargin: CGFloat = isTibetan ? ceil(descent * 0.72) : max(4, floor(descent * 0.8))
            let baselineOffset = isTibetan
                ? min(ceil(ascent), max(1, lineInkH - descMargin))
                : min(ceil(input.fontSize * 0.92), max(1, lineInkH - descMargin))
            let maxBaseline = bTop + bH - (isTibetan ? (descMargin + 1) : descMargin)
            for idx in 0 ..< count {
                let rowTop = y
                let baselineY = min(maxBaseline, rowTop + baselineOffset)
                placed.append(PlacedLine(
                    line: bandLines[idx],
                    topY: rowTop,
                    baselineY: baselineY,
                    band: b
                ))
                y += lineInkH + (idx < gaps.count ? gaps[idx] : 0)
            }
        }

        return (allLines, placed, windowStart)
    }

    /// Render the two-brightness caption into an exact 4-bit grayscale framebuffer (`width × height`).
    static func render(_ input: Input) -> RenderOutput {
        let font: CTFont
        let secondaryFont: CTFont
        if input.layout == .splitBilingual {
            font = resolveFont(size: input.fontSize, forText: input.current)
            secondaryFont = resolveFont(size: secondaryFontSize(for: input.fontSize), forText: input.secondary)
        } else {
            font = resolveFont(size: input.fontSize, forText: input.current + "\n" + input.upcoming)
            secondaryFont = font
        }
        let (allLines, placed, windowStart) = input.layout == .splitBilingual
            ? layoutSplitBilingual(input, primaryFont: font, secondaryFont: secondaryFont)
            : layoutInline(input, font: font)
        let w = input.width
        let h = input.height
        let pixelCount = w * h

        var spokenAlpha = [UInt8](repeating: 0, count: pixelCount)
        var unsaidAlpha = [UInt8](repeating: 0, count: pixelCount)

        let white = CGColor(gray: 1, alpha: 1)
        let clear = CGColor(gray: 0, alpha: 0)

        func drawPass(into buffer: inout [UInt8], spokenVisible: Bool) {
            buffer.withUnsafeMutableBytes { rawBuf in
                guard let ctx = CGContext(
                    data: rawBuf.baseAddress,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: w,
                    space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                ) else { return }

                ctx.setFillColor(gray: 0, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.setAllowsAntialiasing(true)
                ctx.setShouldAntialias(true)
                ctx.setAllowsFontSmoothing(false)
                ctx.setAllowsFontSubpixelPositioning(false)
                ctx.setShouldSubpixelPositionFonts(false)
                ctx.setAllowsFontSubpixelQuantization(false)
                ctx.setShouldSubpixelQuantizeFonts(false)
                ctx.textMatrix = .identity

                for item in placed {
                    let nsLen = (item.line.text as NSString).length
                    guard nsLen > 0 else { continue }
                    let spokenLen = max(0, min(nsLen, item.line.spokenUTF16))

                    // Fast-skip lines that contribute nothing to this pass.
                    if spokenVisible && spokenLen == 0 { continue }
                    if !spokenVisible && spokenLen == nsLen { continue }

                    let lineFont = (input.layout == .splitBilingual && item.band == 0) ? secondaryFont : font
                    let isTibetan = containsTibetan(item.line.text)
                    var lineAttrs: [NSAttributedString.Key: Any] = [
                        NSAttributedString.Key(kCTFontAttributeName as String): lineFont,
                    ]
                    if !isTibetan {
                        lineAttrs[NSAttributedString.Key(kCTLigatureAttributeName as String)] = 0
                    }
                    let attr = NSMutableAttributedString(
                        string: item.line.text,
                        attributes: lineAttrs
                    )
                    if spokenLen > 0 {
                        attr.addAttribute(
                            NSAttributedString.Key(kCTForegroundColorAttributeName as String),
                            value: spokenVisible ? white : clear,
                            range: NSRange(location: 0, length: spokenLen)
                        )
                    }
                    if spokenLen < nsLen {
                        attr.addAttribute(
                            NSAttributedString.Key(kCTForegroundColorAttributeName as String),
                            value: spokenVisible ? clear : white,
                            range: NSRange(location: spokenLen, length: nsLen - spokenLen)
                        )
                    }

                    let ctLine = CTLineCreateWithAttributedString(attr)
                    // Clamp drawing strictly inside the line's tile band (and away from the y=98 hairline
                    // / y=100 tile seam in split_bilingual) as a hard safety guard against seam bleed.
                    let clipTopTopDown: CGFloat
                    let clipHeight: CGFloat
                    if input.layout == .splitBilingual && h > tileHeight {
                        if item.band == 0 {
                            clipTopTopDown = 0
                            clipHeight = CGFloat(tileHeight - 3) // y = 0..<97 (above y = 98 hairline)
                        } else {
                            clipTopTopDown = CGFloat(tileHeight + 2) // y = 102..<h (below y = 100 seam)
                            clipHeight = CGFloat(max(0, h - (tileHeight + 2)))
                        }
                    } else if input.layout == .splitBilingual {
                        let splitY = floor(CGFloat(h) / 2)
                        clipTopTopDown = item.band == 0 ? 0 : splitY
                        clipHeight = item.band == 0 ? splitY : (CGFloat(h) - splitY)
                    } else if isTibetan && h > tileHeight {
                        if item.band == 0 {
                            clipTopTopDown = 0
                            clipHeight = CGFloat(tileHeight - 1) // y = 0..<99 (keep y=99..100 spotless)
                        } else {
                            clipTopTopDown = CGFloat(tileHeight + 1) // y = 101..<h (below y=100 seam)
                            clipHeight = CGFloat(max(0, h - (tileHeight + 1)))
                        }
                    } else {
                        clipTopTopDown = CGFloat(item.band * tileHeight)
                        clipHeight = CGFloat(min(tileHeight, h - item.band * tileHeight))
                    }
                    let bandRectCG = CGRect(
                        x: 0,
                        y: CGFloat(h) - (clipTopTopDown + clipHeight),
                        width: CGFloat(w),
                        height: clipHeight
                    )
                    ctx.saveGState()
                    ctx.clip(to: bandRectCG)
                    // Core Text uses Monlam's embedded strike with antialiasing disabled.
                    if isTibetan && lineFont === monlamTibetanFont {
                        ctx.setShouldAntialias(false)
                    }
                    let cgBaselineY = CGFloat(h) - item.baselineY
                    ctx.textPosition = CGPoint(x: horizontalPadding, y: cgBaselineY)
                    CTLineDraw(ctLine, ctx)
                    ctx.restoreGState()
                }
            }
        }

        drawPass(into: &spokenAlpha, spokenVisible: true)
        drawPass(into: &unsaidAlpha, spokenVisible: false)

        let spokenLUT = makeCoverageLUT(targetLevel: maxBrightnessLevel)
        let dimLUT = makeCoverageLUT(targetLevel: input.dimLevel)

        var nibbles = [UInt8](repeating: 0, count: pixelCount)
        var gray8 = [UInt8](repeating: 0, count: pixelCount)
        for i in 0 ..< pixelCount {
            let s = spokenLUT[Int(spokenAlpha[i])]
            let u = dimLUT[Int(unsaidAlpha[i])]
            let level = max(s, u)
            nibbles[i] = level
            gray8[i] = level &* 17 // Lossless under `gray8 >> 4`
        }

        // Subtle 1px dim separator hairline at y = 98 (strictly inside Band 0 / Tiles 0–1,
        // never crossing y = 100) whenever split_bilingual has content on screen.
        if input.layout == .splitBilingual && h > tileHeight && (!input.secondary.isEmpty || !input.current.isEmpty) {
            let dividerY = tileHeight - splitHairlineYOffsetFromSeam
            if dividerY >= 0 && dividerY < tileHeight {
                let inset = min(Int(horizontalPadding), max(0, (w - 4) / 2))
                let hairlineLevel = UInt8(min(3, max(1, Int(input.dimLevel) / 2)))
                let rowOffset = dividerY * w
                for x in inset ..< (w - inset) {
                    let level = max(nibbles[rowOffset + x], hairlineLevel)
                    nibbles[rowOffset + x] = level
                    gray8[rowOffset + x] = level &* 17
                }
            }
        }

        return RenderOutput(
            width: w,
            height: h,
            grayscalePixels: Data(gray8),
            nibbles: nibbles,
            allLines: allLines,
            visibleLines: placed,
            windowStart: windowStart
        )
    }

    // MARK: - PNG Preview Exporters (for visual inspection & test verification)

    /// Export a full 576×288 PNG simulating the Even Realities G2 green micro-LED waveguide
    /// (or raw 4-bit grayscale when `greenWaveguide == false`).
    static func exportCanvasPNG(
        _ output: RenderOutput,
        offsetX: Int = Int(defaultBoxX),
        offsetY: Int = Int(defaultBoxY),
        greenWaveguide: Bool = true,
        showTileGuides: Bool = false
    ) -> Data? {
        let W = canvasWidth
        let H = canvasHeight
        var rgba = [UInt8](repeating: 0, count: W * H * 4)

        // Opaque black waveguide canvas.
        for i in 0 ..< (W * H) {
            rgba[i * 4 + 3] = 255
        }

        // Optional subtle tile boundary guides (outside text pixels) for seam verification.
        if showTileGuides {
            let guideR: UInt8 = 0, guideG: UInt8 = 34, guideB: UInt8 = 20
            let xs = [offsetX, offsetX + tileWidth, offsetX + output.width - 1].filter { $0 >= 0 && $0 < W }
            let ys = [offsetY, offsetY + tileHeight, offsetY + output.height - 1].filter { $0 >= 0 && $0 < H }
            for x in xs {
                for y in max(0, offsetY) ..< min(H, offsetY + output.height) {
                    let p = (y * W + x) * 4
                    rgba[p] = guideR; rgba[p + 1] = guideG; rgba[p + 2] = guideB
                }
            }
            for y in ys {
                for x in max(0, offsetX) ..< min(W, offsetX + output.width) {
                    let p = (y * W + x) * 4
                    rgba[p] = guideR; rgba[p + 1] = guideG; rgba[p + 2] = guideB
                }
            }
        }

        // Blit 4-bit framebuffer nibbles onto the 576×288 canvas.
        for row in 0 ..< output.height {
            let dstY = offsetY + row
            guard dstY >= 0 && dstY < H else { continue }
            for col in 0 ..< output.width {
                let dstX = offsetX + col
                guard dstX >= 0 && dstX < W else { continue }
                let nibble = output.nibbles[row * output.width + col]
                guard nibble > 0 else { continue }
                let p = (dstY * W + dstX) * 4
                if greenWaveguide {
                    // Realistic monochrome green micro-LED intensity mapping (level 15 = bright #18FF78).
                    let t = Double(nibble) / 15.0
                    let r = UInt8((t * 24.0).rounded())
                    let g = UInt8((t * 255.0).rounded())
                    let b = UInt8((t * 116.0).rounded())
                    rgba[p] = r; rgba[p + 1] = g; rgba[p + 2] = b
                } else {
                    let v = nibble &* 17
                    rgba[p] = v; rgba[p + 1] = v; rgba[p + 2] = v
                }
            }
        }

        return encodeRGBAPNG(rgba: rgba, width: W, height: H)
    }

    static func encodeRGBAPNG(rgba: [UInt8], width: Int, height: Int) -> Data? {
        var mutable = rgba
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let cgImage: CGImage = mutable.withUnsafeMutableBytes({ buf in
            guard let ctx = CGContext(
                data: buf.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo.rawValue
            ) else { return nil }
            return ctx.makeImage()
        }) else { return nil }

        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}
