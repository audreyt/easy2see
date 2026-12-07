import CoreGraphics
import CoreText
import Foundation
@testable import MentraBluetoothSDK
import XCTest

final class G2TwoToneCaptionRendererTests: XCTestCase {
    private let s01Clause0 = "測試字幕甲乙丙丁測試"
    private let s01Clause1 = "合成文字天地玄黃合成文字天地玄黃合成文字天地玄黃合成文字天地"
    private let s01Clause2 = "畫面測試春夏秋冬畫面測試春夏秋冬畫面測試春夏秋冬畫面測"
    private let s01Clause3 = "閱讀資料東西南北閱讀資料東西南北閱讀資料東西南北閱讀資料東西"
    private let s01Clause4 = "測試 Sample 中英混合文字測試 Sample 中英混合文字測試 Sample 中英混合文字測試 Sample 中英混合文字測試 Sample 中"
    private let s05LongClause = "這是用於換行測試的合成長句這是用於換行測試的合成長句這是用於換行測試的合成長句這是用於換行測試的合成長句這是用於換行測試的合成長句這是用於換行測試的合成長"

    func testCoverageLUTMappingAndRoundTrip() {
        let spokenLUT = G2TwoToneCaptionRenderer.makeCoverageLUT(targetLevel: 15)
        let dimLUT = G2TwoToneCaptionRenderer.makeCoverageLUT(targetLevel: 7)

        XCTAssertEqual(spokenLUT[0], 0)
        XCTAssertEqual(spokenLUT[35], 0)
        XCTAssertEqual(spokenLUT[255], 15)

        XCTAssertEqual(dimLUT[0], 0)
        XCTAssertEqual(dimLUT[35], 0)
        XCTAssertEqual(dimLUT[255], 7)
        XCTAssertGreaterThanOrEqual(dimLUT[80], 2)

        // Verify nibble * 17 survives G2.build4BitBmp's `gray8 >> 4` bit-for-bit.
        for nibble: UInt8 in 0 ... 15 {
            XCTAssertEqual((nibble &* 17) >> 4, nibble)
        }
    }

    func testKinsokuAndZeroSeamCrossing() {
        let input = G2TwoToneCaptionRenderer.Input(
            current: s01Clause4,
            spokenChars: 39,
            upcoming: "\(s01Clause2)\n\(s01Clause3)",
            dimLevel: 7,
            fontSize: 24
        )
        let output = G2TwoToneCaptionRenderer.render(input)

        XCTAssertEqual(output.width, 400)
        XCTAssertEqual(output.height, 200)
        XCTAssertEqual(output.nibbles.count, 400 * 200)
        XCTAssertEqual(output.grayscalePixels.count, 400 * 200)
        XCTAssertEqual(output.visibleLines.count, 6)

        let forbiddenStart: Set<Character> = Set(["，", "。", "、", "；", "：", "！", "？", "）", "」", "》"])
        for placed in output.visibleLines {
            if let first = placed.line.text.first {
                XCTAssertFalse(
                    forbiddenStart.contains(first),
                    "Line started with forbidden kinsoku punctuation: \(placed.line.text)"
                )
            }
            // Every row must sit cleanly inside its 100px tile band.
            let bandTop = CGFloat(placed.band * 100)
            let bandBottom = bandTop + 100
            XCTAssertGreaterThanOrEqual(placed.topY, bandTop)
            XCTAssertLessThanOrEqual(placed.baselineY, bandBottom)
        }

        // Lossless 8-bit encoding check.
        for i in 0 ..< output.nibbles.count {
            XCTAssertEqual(output.grayscalePixels[i] >> 4, output.nibbles[i])
        }
    }

    func testTwoBrightnessContrastLevels() {
        // 1. All-unsaid (spokenChars == 0): no pixel may exceed dimLevel (7).
        let unsaidOnly = G2TwoToneCaptionRenderer.render(
            .init(current: s01Clause1, spokenChars: 0, upcoming: s01Clause2, dimLevel: 7)
        )
        let maxUnsaid = unsaidOnly.nibbles.max() ?? 0
        XCTAssertEqual(maxUnsaid, 7)

        // 2. Partial spoken (mid-sentence): spoken pixels reach 15, upcoming band stays <= 7.
        let partial = G2TwoToneCaptionRenderer.render(
            .init(current: s01Clause1, spokenChars: 12, upcoming: "\(s01Clause2)\n\(s01Clause3)", dimLevel: 7)
        )
        let topBandMax = partial.nibbles[0 ..< (400 * 100)].max() ?? 0
        let bottomBandMax = partial.nibbles[(400 * 100) ..< (400 * 200)].max() ?? 0
        XCTAssertEqual(topBandMax, 15, "Spoken text in top band must hit max brightness 15/15")
        XCTAssertEqual(bottomBandMax, 7, "Upcoming text in bottom band must stay at dimLevel 7/15")
    }

    func testParagraphSpacingBetweenCurrentAndUpcoming() {
        // Short 1-line current clause followed by upcoming clauses inside band 0.
        let output = G2TwoToneCaptionRenderer.render(
            .init(current: s01Clause0, spokenChars: 5, upcoming: "\(s01Clause1)\n\(s01Clause2)", dimLevel: 7)
        )
        XCTAssertGreaterThanOrEqual(output.visibleLines.count, 3)
        let line0 = output.visibleLines[0]
        let line1 = output.visibleLines[1]
        let line2 = output.visibleLines[2]
        XCTAssertTrue(line0.line.isCurrent)
        XCTAssertTrue(line1.line.startsUpcomingSection)
        XCTAssertFalse(line2.line.startsUpcomingSection)

        let gapCurrentToUpcoming = line1.topY - line0.topY
        let gapWithinUpcoming = line2.topY - line1.topY
        XCTAssertGreaterThan(
            gapCurrentToUpcoming,
            gapWithinUpcoming,
            "Paragraph gap before upcoming (\(gapCurrentToUpcoming)) must exceed intra-paragraph step (\(gapWithinUpcoming))"
        )
    }

    func testWindowPinningAndLongClauseScrolling() {
        // Medium clause (2 lines): window stays pinned at 0 across entire clause.
        let mid = G2TwoToneCaptionRenderer.render(
            .init(current: s01Clause1, spokenChars: 24, upcoming: "\(s01Clause2)\n\(s01Clause3)")
        )
        XCTAssertEqual(mid.windowStart, 0)

        // Long 77-char clause (5 lines): starts at 0, scrolls once active line advances past row 1.
        let longStart = G2TwoToneCaptionRenderer.render(
            .init(current: s05LongClause, spokenChars: 0, upcoming: "\(s01Clause2)\n\(s01Clause3)")
        )
        XCTAssertEqual(longStart.windowStart, 0)

        let longLate = G2TwoToneCaptionRenderer.render(
            .init(current: s05LongClause, spokenChars: 56, upcoming: "\(s01Clause2)\n\(s01Clause3)")
        )
        XCTAssertGreaterThan(longLate.windowStart, 0)
        XCTAssertTrue(
            longLate.visibleLines.contains(where: { !$0.line.isCurrent }),
            "Upcoming text should be visible below the scrolled active line"
        )
    }

    @MainActor
    func testG2TileDiffingAndCacheInvalidation() async {
        let g2 = G2()
        // Keep pageCreated true while applying updates so structural vs in-place behavior is deterministic.
        let frame0 = SceneFrame(
            appId: "com.mentra.teleprompter",
            epoch: 1,
            replay: false,
            elements: [
                SceneElement(
                    id: "prompter",
                    type: "rich_text",
                    x: 88, y: 44, w: 400, h: 200,
                    text: s01Clause1,
                    data: nil,
                    border: 0, radius: 0,
                    change: "created",
                    contentHash: "h0",
                    spokenChars: 0,
                    upcoming: "\(s01Clause2)\n\(s01Clause3)",
                    dimLevel: 7,
                    fontSize: 24
                ),
            ],
            removed: []
        )
        await g2.applySceneFrame(frame0)

        let snap0 = g2.testImageContainerSnapshots
        XCTAssertEqual(snap0.count, 4, "400x200 must allocate exactly 4 200x100 tiles")
        for tile in snap0 {
            XCTAssertEqual(tile.w, 200)
            XCTAssertEqual(tile.h, 100)
            XCTAssertEqual(tile.byteCount, 118 + 100 * 100, "4-bit 200x100 BMP must be 10,118 bytes")
            XCTAssertTrue(tile.dirty)
        }

        // Simulate page live and all 4 tiles ACKed on-glass.
        g2.testPageCreated = true
        g2.testMarkAllCurrentTilesUploaded()
        XCTAssertEqual(g2.testUploadedTileCacheCount, 4)

        // Advance spokenChars on the LEFT half of line 0 (0 -> 4 chars):
        // ONLY Tile 0 (top-left 88,44) should become dirty; Tiles 1, 2, 3 stay clean!
        g2.testResetRichTextThrottle()
        let frame1 = SceneFrame(
            appId: "com.mentra.teleprompter",
            epoch: 1,
            replay: false,
            elements: [
                SceneElement(
                    id: "prompter",
                    type: "rich_text",
                    x: 88, y: 44, w: 400, h: 200,
                    text: s01Clause1,
                    data: nil,
                    border: 0, radius: 0,
                    change: "updated",
                    contentHash: "h1",
                    spokenChars: 4,
                    upcoming: "\(s01Clause2)\n\(s01Clause3)",
                    dimLevel: 7,
                    fontSize: 24
                ),
            ],
            removed: []
        )
        await g2.applySceneFrame(frame1)
        let snap1 = g2.testImageContainerSnapshots
        let dirtyRects1 = snap1.filter(\.dirty).map { "\($0.x),\($0.y)" }
        XCTAssertEqual(dirtyRects1, ["88,44"], "Spoken chars 0..4 should dirty ONLY the top-left tile")
        XCTAssertTrue(g2.testPageCreated, "Mid-clause update must NEVER trigger page rebuild/teardown")

        // Mark uploaded again, then advance spokenChars across the RIGHT half of line 0 (4 -> 14):
        // Bottom tiles (88,144 and 288,144) must stay completely untouched!
        g2.testMarkAllCurrentTilesUploaded()
        g2.testResetRichTextThrottle()
        let frame2 = SceneFrame(
            appId: "com.mentra.teleprompter",
            epoch: 1,
            replay: false,
            elements: [
                SceneElement(
                    id: "prompter",
                    type: "rich_text",
                    x: 88, y: 44, w: 400, h: 200,
                    text: s01Clause1,
                    data: nil,
                    border: 0, radius: 0,
                    change: "updated",
                    contentHash: "h2",
                    spokenChars: 14,
                    upcoming: "\(s01Clause2)\n\(s01Clause3)",
                    dimLevel: 7,
                    fontSize: 24
                ),
            ],
            removed: []
        )
        await g2.applySceneFrame(frame2)
        let dirtyRects2 = g2.testImageContainerSnapshots.filter(\.dirty).map { "\($0.x),\($0.y)" }
        XCTAssertFalse(dirtyRects2.contains("88,144"), "Bottom-left upcoming tile must stay clean")
        XCTAssertFalse(dirtyRects2.contains("288,144"), "Bottom-right upcoming tile must stay clean")
        XCTAssertFalse(dirtyRects2.isEmpty)

        // Invalidation check 1: page teardown (disconnect / firmware shutdown / rebuild) clears cache!
        g2.testMarkAllCurrentTilesUploaded()
        XCTAssertEqual(g2.testUploadedTileCacheCount, 4)
        g2.testPageCreated = false
        XCTAssertEqual(g2.testUploadedTileCacheCount, 0, "Page teardown must clear uploaded tile cache")

        // Next frame on a newly-restored page must mark ALL 4 tiles dirty even with identical content!
        g2.testPageCreated = true
        g2.testResetRichTextThrottle()
        await g2.applySceneFrame(frame2)
        XCTAssertEqual(g2.testImageContainerSnapshots.filter(\.dirty).count, 4)

        // Invalidation check 2: clearDisplay() clears cache!
        g2.testMarkAllCurrentTilesUploaded()
        XCTAssertEqual(g2.testUploadedTileCacheCount, 4)
        g2.clearDisplay()
        XCTAssertEqual(g2.testUploadedTileCacheCount, 0, "clearDisplay must clear uploaded tile cache")

        // Invalidation check 3: replay frame clears cache and repaints all 4 tiles!
        g2.testPageCreated = true
        g2.testResetRichTextThrottle()
        await g2.applySceneFrame(frame2.asReplay())
        XCTAssertEqual(g2.testImageContainerSnapshots.filter(\.dirty).count, 4)
    }

    func testSplitBilingualLayoutTailAnchoringContrastAndZeroSeamCrossing() {
        let longEn = "Good afternoon everyone, thank you for joining us today at the ArtScience Museum. When we design civic technology together, language accessibility should never be an afterthought."
        let longZh = "各位午安，謝謝大家今天來到藝術科學博物館與我們相聚。當我們共同設計公民科技時，讓不同語言享有同等清楚的閱讀空間，從來不該只是事後補救，而是關懷設計的核心起點。"

        let output = G2TwoToneCaptionRenderer.render(
            .init(
                current: longZh,
                spokenChars: longZh.utf16.count,
                secondary: longEn,
                layout: .splitBilingual,
                dimLevel: 7,
                fontSize: 24
            )
        )

        XCTAssertEqual(output.width, 400)
        XCTAssertEqual(output.height, 200)

        let band0Lines = output.visibleLines.filter { $0.band == 0 }
        let band1Lines = output.visibleLines.filter { $0.band == 1 }
        XCTAssertEqual(band0Lines.count, 3, "Long English top band should cap at 3 tail-anchored lines")
        XCTAssertEqual(band1Lines.count, 3, "Long zh-TW bottom band should cap at 3 tail-anchored lines")

        // Tail-anchoring: freshest ending words of both languages must be visible on screen.
        let topVisibleText = band0Lines.map(\.line.text).joined(separator: " ")
        let botVisibleText = band1Lines.map(\.line.text).joined()
        XCTAssertTrue(topVisibleText.contains("afterthought."), "Top band must show tail of rolling English: \(topVisibleText)")
        XCTAssertTrue(botVisibleText.contains("核心起點。"), "Bottom band must show tail of rolling zh-TW: \(botVisibleText)")

        // Zero seam crossing: band 0 sits strictly above y=97, band 1 strictly below y=102.
        for placed in band0Lines {
            XCTAssertGreaterThanOrEqual(placed.topY, 0)
            XCTAssertLessThanOrEqual(placed.baselineY, 97)
        }
        for placed in band1Lines {
            XCTAssertGreaterThanOrEqual(placed.topY, 102)
            XCTAssertLessThanOrEqual(placed.baselineY, 200)
        }

        // Exact pixel verification around the hairline (y=98) and tile seam (y=99, 100, 101).
        let hairlineRow = output.nibbles[(98 * 400) ..< (99 * 400)]
        XCTAssertEqual(hairlineRow.max(), 3, "Hairline at y=98 should draw at subtle dim level 3/15")
        XCTAssertEqual(output.nibbles[(99 * 400) ..< (100 * 400)].max(), 0, "Row y=99 must stay pure black")
        XCTAssertEqual(output.nibbles[(100 * 400) ..< (101 * 400)].max(), 0, "Row y=100 (tile seam) must stay pure black")
        XCTAssertEqual(output.nibbles[(101 * 400) ..< (102 * 400)].max(), 0, "Row y=101 must stay pure black")

        // Two-brightness contrast: top band text stays at dimLevel (7/15); bottom band hits 15/15.
        let topTextMax = output.nibbles[0 ..< (97 * 400)].max() ?? 0
        let bottomTextMax = output.nibbles[(102 * 400) ..< (200 * 400)].max() ?? 0
        XCTAssertEqual(topTextMax, 7, "Secondary heard text in top band must stay at dimLevel 7/15")
        XCTAssertEqual(bottomTextMax, 15, "Primary translation in bottom band must hit max brightness 15/15")

        // Empty top (e.g. same-language passthrough): top text region stays black, bottom renders 15/15.
        let emptyTop = G2TwoToneCaptionRenderer.render(
            .init(current: "這是繁體中文。", spokenChars: 7, secondary: "", layout: .splitBilingual, dimLevel: 7)
        )
        XCTAssertEqual(emptyTop.nibbles[0 ..< (97 * 400)].max(), 0)
        XCTAssertEqual(emptyTop.nibbles[(102 * 400) ..< (200 * 400)].max(), 15)

        // Empty bottom (heard English ahead of lagging translation): top renders 7/15, bottom stays black.
        let emptyBottom = G2TwoToneCaptionRenderer.render(
            .init(current: "", spokenChars: 0, secondary: "Listening in English...", layout: .splitBilingual, dimLevel: 7)
        )
        XCTAssertEqual(emptyBottom.nibbles[0 ..< (97 * 400)].max(), 7)
        XCTAssertEqual(emptyBottom.nibbles[(100 * 400) ..< (200 * 400)].max(), 0)

        // Both empty: completely blank frame (no floating hairline).
        let bothEmpty = G2TwoToneCaptionRenderer.render(
            .init(current: "", spokenChars: 0, secondary: "", layout: .splitBilingual, dimLevel: 7)
        )
        XCTAssertEqual(bothEmpty.nibbles.max(), 0)
    }

    @MainActor
    func testG2SplitBilingualOneBandTileDiffing() async {
        let g2 = G2()
        let frame0 = SceneFrame(
            appId: "com.mentra.translation",
            epoch: 1,
            replay: false,
            elements: [
                SceneElement(
                    id: "translation",
                    type: "rich_text",
                    x: 88, y: 44, w: 400, h: 200,
                    text: "各位午安，謝謝大家今天的參與。",
                    data: nil,
                    border: 0, radius: 0,
                    change: "created",
                    contentHash: "sb0",
                    spokenChars: 15,
                    upcoming: nil,
                    secondary: "Good afternoon everyone, thank you for joining us.",
                    layout: "split_bilingual",
                    dimLevel: 7,
                    fontSize: 24
                ),
            ],
            removed: []
        )
        await g2.applySceneFrame(frame0)
        XCTAssertEqual(g2.testImageContainerSnapshots.count, 4)

        g2.testPageCreated = true
        g2.testMarkAllCurrentTilesUploaded()
        g2.testResetRichTextThrottle()

        // 1. Update ONLY `secondary` (top band English): ONLY Tiles 0–1 (y=44) may dirty; Tiles 2–3 (y=144) stay clean!
        let frameTopOnly = SceneFrame(
            appId: "com.mentra.translation",
            epoch: 1,
            replay: false,
            elements: [
                SceneElement(
                    id: "translation",
                    type: "rich_text",
                    x: 88, y: 44, w: 400, h: 200,
                    text: "各位午安，謝謝大家今天的參與。",
                    data: nil,
                    border: 0, radius: 0,
                    change: "updated",
                    contentHash: "sb1",
                    spokenChars: 15,
                    upcoming: nil,
                    secondary: "Good afternoon everyone, thank you for joining us today at the museum.",
                    layout: "split_bilingual",
                    dimLevel: 7,
                    fontSize: 24
                ),
            ],
            removed: []
        )
        await g2.applySceneFrame(frameTopOnly)
        let dirtyTop = g2.testImageContainerSnapshots.filter(\.dirty).map { "\($0.x),\($0.y)" }
        XCTAssertFalse(dirtyTop.isEmpty, "Top-band English update must dirty top tile(s)")
        XCTAssertFalse(dirtyTop.contains("88,144"), "Bottom-left tile must remain untouched on top-only update")
        XCTAssertFalse(dirtyTop.contains("288,144"), "Bottom-right tile must remain untouched on top-only update")
        XCTAssertTrue(g2.testPageCreated, "Split bilingual update must never trigger page rebuild")

        // 2. Update ONLY `text` (bottom band zh-TW): ONLY Tiles 2–3 (y=144) may dirty; Tiles 0–1 (y=44) stay clean!
        g2.testMarkAllCurrentTilesUploaded()
        g2.testResetRichTextThrottle()
        let frameBottomOnly = SceneFrame(
            appId: "com.mentra.translation",
            epoch: 1,
            replay: false,
            elements: [
                SceneElement(
                    id: "translation",
                    type: "rich_text",
                    x: 88, y: 44, w: 400, h: 200,
                    text: "各位午安，謝謝大家今天來到博物館參與這場分享。",
                    data: nil,
                    border: 0, radius: 0,
                    change: "updated",
                    contentHash: "sb2",
                    spokenChars: 23,
                    upcoming: nil,
                    secondary: "Good afternoon everyone, thank you for joining us today at the museum.",
                    layout: "split_bilingual",
                    dimLevel: 7,
                    fontSize: 24
                ),
            ],
            removed: []
        )
        await g2.applySceneFrame(frameBottomOnly)
        let dirtyBottom = g2.testImageContainerSnapshots.filter(\.dirty).map { "\($0.x),\($0.y)" }
        XCTAssertFalse(dirtyBottom.isEmpty, "Bottom-band translation update must dirty bottom tile(s)")
        XCTAssertFalse(dirtyBottom.contains("88,44"), "Top-left tile must remain untouched on bottom-only update")
        XCTAssertFalse(dirtyBottom.contains("288,44"), "Top-right tile must remain untouched on bottom-only update")
        XCTAssertTrue(g2.testPageCreated, "Split bilingual update must never trigger page rebuild")
    }

    func testTibetanMonlamFontSelectionBandFitAndZeroSeamCrossing() {
        let boLong = "སྐུ་ཁམས་བཟང་། ང་ནི་བསྟན་འཛིན་དབྱངས་ཅན་མཚོ་ཡིན། འདི་ནི་བོད་མིའི་མིང་ཞིག་རེད། ཡིན་ནའང་ང་ནི་ཐའེ་ཝན་ནས་ཡིན། སྒྱུ་རྩལ་ཚན་རིག་དངོས་མང་འགྲེམས་སྟོན་ཁང་ལ་ཐུགས་རྗེ་ཆེ་ཞུ།"
        let zhLong = "大家好，我是測試讀者。這是一個藏文名字，但我來自臺灣，謝謝藝術科學博物館讓我用華語分享想法。"

        XCTAssertTrue(G2TwoToneCaptionRenderer.containsTibetan(boLong))
        XCTAssertFalse(G2TwoToneCaptionRenderer.containsTibetan(zhLong))

        let boFont = G2TwoToneCaptionRenderer.resolveFont(size: 24, forText: boLong)
        let boFontName = CTFontCopyPostScriptName(boFont) as String
        XCTAssertEqual(boFontName, "MonlamTBslim-Bitmap")
        XCTAssertEqual(CTFontGetSize(boFont), 16)

        // Direction 1: zh-TW (dim top) -> Tibetan (bright bottom)
        let zhToBo = G2TwoToneCaptionRenderer.render(
            .init(
                current: boLong,
                spokenChars: boLong.utf16.count,
                secondary: zhLong,
                layout: .splitBilingual,
                dimLevel: 7,
                fontSize: 24
            )
        )
        let zhToBoBand0 = zhToBo.visibleLines.filter { $0.band == 0 }
        let zhToBoBand1 = zhToBo.visibleLines.filter { $0.band == 1 }
        XCTAssertEqual(zhToBoBand0.count, 3)
        XCTAssertEqual(zhToBoBand1.count, 3)
        XCTAssertEqual(zhToBo.nibbles[(98 * 400) ..< (99 * 400)].max(), 3)
        XCTAssertEqual(zhToBo.nibbles[(99 * 400) ..< (100 * 400)].max(), 0, "y=99 must stay black")
        XCTAssertEqual(zhToBo.nibbles[(100 * 400) ..< (101 * 400)].max(), 0, "y=100 tile seam must stay black")
        XCTAssertEqual(zhToBo.nibbles[(101 * 400) ..< (102 * 400)].max(), 0, "y=101 must stay black")
        XCTAssertEqual(zhToBo.nibbles[0 ..< (97 * 400)].max(), 7)
        XCTAssertEqual(zhToBo.nibbles[(102 * 400) ..< (200 * 400)].max(), 15)

        // Tibetan kinsoku: no line may start with shad `།`, double shad `༎`, or tsheg `་`.
        let tibetanNoStart: Set<Character> = Set(["།", "༎", "་"])
        for placed in zhToBo.visibleLines {
            if let first = placed.line.text.first {
                XCTAssertFalse(tibetanNoStart.contains(first), "Tibetan line started with forbidden punctuation: \(placed.line.text)")
            }
        }

        // Direction 2: Tibetan (dim top) -> zh-TW (bright bottom)
        let boToZh = G2TwoToneCaptionRenderer.render(
            .init(
                current: zhLong,
                spokenChars: zhLong.utf16.count,
                secondary: boLong,
                layout: .splitBilingual,
                dimLevel: 7,
                fontSize: 24
            )
        )
        let boToZhBand0 = boToZh.visibleLines.filter { $0.band == 0 }
        let boToZhBand1 = boToZh.visibleLines.filter { $0.band == 1 }
        XCTAssertEqual(boToZhBand0.count, 3)
        XCTAssertEqual(boToZhBand1.count, 3)
        XCTAssertEqual(boToZh.nibbles[(98 * 400) ..< (99 * 400)].max(), 3)
        XCTAssertEqual(boToZh.nibbles[(99 * 400) ..< (100 * 400)].max(), 0, "y=99 must stay black")
        XCTAssertEqual(boToZh.nibbles[(100 * 400) ..< (101 * 400)].max(), 0, "y=100 tile seam must stay black")
        XCTAssertEqual(boToZh.nibbles[(101 * 400) ..< (102 * 400)].max(), 0, "y=101 must stay black")
        XCTAssertEqual(boToZh.nibbles[0 ..< (97 * 400)].max(), 7)
        XCTAssertEqual(boToZh.nibbles[(102 * 400) ..< (200 * 400)].max(), 15)
    }

    func testTibetanCaptionDrawsTheEmbeddedOneBitStrikeAtBothBrightnesses() {
        let text = "ཀ"
        let cases: [(spokenChars: Int, brightness: UInt8)] = [(0, 7), (1, 15)]
        for (spokenChars, brightness) in cases {
            let rendered = G2TwoToneCaptionRenderer.render(.init(current: text, spokenChars: spokenChars))
            XCTAssertEqual(Set(rendered.nibbles), Set([0, brightness]))
            // The supplied 16 px Monlam strike for U+0F40 contains 63 set pixels.
            XCTAssertEqual(rendered.nibbles.filter { $0 == brightness }.count, 63)
        }
    }

    func testExportVisualPNGPreviewsWhenRequested() throws {
        guard let outDir = ProcessInfo.processInfo.environment["G2_PREVIEW_OUT_DIR"], !outDir.isEmpty else {
            return
        }
        let dirURL = URL(fileURLWithPath: outDir, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        // 1. Opening state on S01 (spokenChars = 0 — all dim, ready for the reader’s first word).
        let opening = G2TwoToneCaptionRenderer.render(
            .init(current: s01Clause0, spokenChars: 0, upcoming: "\(s01Clause1)\n\(s01Clause2)", dimLevel: 7)
        )
        let openingPNG = try XCTUnwrap(G2TwoToneCaptionRenderer.exportCanvasPNG(opening, greenWaveguide: true))
        try openingPNG.write(to: dirURL.appendingPathComponent("g2-preview-s01-opening.png"))

        // 2. Mid-sentence mixed zh-TW + English ("Easy2Say" / "Sample") + upcoming clause (waveguide + tile guides).
        let midMixed = G2TwoToneCaptionRenderer.render(
            .init(current: s01Clause4, spokenChars: 39, upcoming: "\(s01Clause2)\n\(s01Clause3)", dimLevel: 7)
        )
        let midMixedPNG = try XCTUnwrap(
            G2TwoToneCaptionRenderer.exportCanvasPNG(midMixed, greenWaveguide: true, showTileGuides: false)
        )
        try midMixedPNG.write(to: dirURL.appendingPathComponent("g2-preview-s01-mid-sentence.png"))

        let midGuidesPNG = try XCTUnwrap(
            G2TwoToneCaptionRenderer.exportCanvasPNG(midMixed, greenWaveguide: true, showTileGuides: true)
        )
        try midGuidesPNG.write(to: dirURL.appendingPathComponent("g2-preview-s01-mid-tile-guides.png"))

        // 3. Short clause partially spoken + upcoming clauses (demonstrates intra-band paragraph spacing).
        let shortSpoken = G2TwoToneCaptionRenderer.render(
            .init(current: s01Clause0, spokenChars: 6, upcoming: "\(s01Clause1)\n\(s01Clause2)", dimLevel: 7)
        )
        let shortPNG = try XCTUnwrap(G2TwoToneCaptionRenderer.exportCanvasPNG(shortSpoken, greenWaveguide: true))
        try shortPNG.write(to: dirURL.appendingPathComponent("g2-preview-s01-short-spoken.png"))

        // 4. Long 77-char clause mid-scroll with upcoming clause underneath.
        let longScroll = G2TwoToneCaptionRenderer.render(
            .init(current: s05LongClause, spokenChars: 48, upcoming: "\(s01Clause2)\n\(s01Clause3)", dimLevel: 7)
        )
        let longPNG = try XCTUnwrap(G2TwoToneCaptionRenderer.exportCanvasPNG(longScroll, greenWaveguide: true))
        try longPNG.write(to: dirURL.appendingPathComponent("g2-preview-s05-long-scroll.png"))

        // 5. dimLevel 6 / 7 / 8 / 9 / 10 contrast comparison sheet (5 stacked 576×288 panels).
        let levels: [UInt8] = [6, 7, 8, 9, 10]
        let panelW = G2TwoToneCaptionRenderer.canvasWidth
        let panelH = G2TwoToneCaptionRenderer.canvasHeight
        let headerH = 26
        let rowH = panelH + headerH
        let sheetH = rowH * levels.count
        var sheetRGBA = [UInt8](repeating: 0, count: panelW * sheetH * 4)
        for i in 0 ..< (panelW * sheetH) {
            sheetRGBA[i * 4 + 3] = 255
        }

        // Draw labels and each rendered 576×288 waveguide frame into the comparison sheet.
        sheetRGBA.withUnsafeMutableBytes { buf in
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: buf.baseAddress,
                width: panelW,
                height: sheetH,
                bitsPerComponent: 8,
                bytesPerRow: panelW * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }

            let labelFont = CTFontCreateWithName("Menlo-Bold" as CFString, 14, nil)
            let labelColor = CGColor(colorSpace: colorSpace, components: [0.75, 0.95, 0.82, 1.0])!
            let borderColor = CGColor(colorSpace: colorSpace, components: [0.10, 0.25, 0.16, 1.0])!

            for (idx, level) in levels.enumerated() {
                let topY = idx * rowH
                // Divider strip
                ctx.setFillColor(borderColor)
                ctx.fill(CGRect(x: 0, y: CGFloat(sheetH - topY - headerH), width: CGFloat(panelW), height: CGFloat(headerH)))

                let tag = level == 7 ? "dimLevel = \(level)/15 (DEFAULT)  |  spoken = 15/15" : "dimLevel = \(level)/15           |  spoken = 15/15"
                let attr = NSAttributedString(
                    string: tag,
                    attributes: [
                        NSAttributedString.Key(kCTFontAttributeName as String): labelFont,
                        NSAttributedString.Key(kCTForegroundColorAttributeName as String): labelColor,
                    ]
                )
                ctx.textMatrix = .identity
                ctx.textPosition = CGPoint(x: 12, y: CGFloat(sheetH - topY - headerH + 7))
                CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
            }
        }

        for (idx, level) in levels.enumerated() {
            let rendered = G2TwoToneCaptionRenderer.render(
                .init(current: s01Clause4, spokenChars: 39, upcoming: "\(s01Clause2)\n\(s01Clause3)", dimLevel: level)
            )
            let baseY = idx * rowH + headerH + Int(G2TwoToneCaptionRenderer.defaultBoxY)
            let baseX = Int(G2TwoToneCaptionRenderer.defaultBoxX)
            for row in 0 ..< rendered.height {
                let dstY = baseY + row
                for col in 0 ..< rendered.width {
                    let dstX = baseX + col
                    let nibble = rendered.nibbles[row * rendered.width + col]
                    guard nibble > 0 else { continue }
                    let p = (dstY * panelW + dstX) * 4
                    let t = Double(nibble) / 15.0
                    sheetRGBA[p] = UInt8((t * 24.0).rounded())
                    sheetRGBA[p + 1] = UInt8((t * 255.0).rounded())
                    sheetRGBA[p + 2] = UInt8((t * 116.0).rounded())
                }
            }
        }

        let sheetPNG = try XCTUnwrap(G2TwoToneCaptionRenderer.encodeRGBAPNG(rgba: sheetRGBA, width: panelW, height: sheetH))
        try sheetPNG.write(to: dirURL.appendingPathComponent("g2-preview-dim-comparison.png"))

        // 6. Split bilingual live translation previews (dim EN top band 7/15 + y=98 hairline + bright zh-TW bottom band 15/15).
        let splitRolling = G2TwoToneCaptionRenderer.render(
            .init(
                current: "當我們共同設計公民科技時，讓不同語言享有同等清楚的閱讀空間，這件事本身就是一種關懷設計。",
                spokenChars: 44,
                secondary: "When we design civic technology together, giving every language equal, equally clear space is itself an act of care.",
                layout: .splitBilingual,
                dimLevel: 7,
                fontSize: 24
            )
        )
        let splitPNG = try XCTUnwrap(
            G2TwoToneCaptionRenderer.exportCanvasPNG(splitRolling, greenWaveguide: true, showTileGuides: false)
        )
        try splitPNG.write(to: dirURL.appendingPathComponent("g2-preview-split-bilingual-en-zh.png"))

        let splitGuidesPNG = try XCTUnwrap(
            G2TwoToneCaptionRenderer.exportCanvasPNG(splitRolling, greenWaveguide: true, showTileGuides: true)
        )
        try splitGuidesPNG.write(to: dirURL.appendingPathComponent("g2-preview-split-bilingual-tile-guides.png"))

        let splitShort = G2TwoToneCaptionRenderer.render(
            .init(
                current: "謝謝大家今天的蒞臨。",
                spokenChars: 10,
                secondary: "Thank you all for joining us today.",
                layout: .splitBilingual,
                dimLevel: 7,
                fontSize: 24
            )
        )
        let splitShortPNG = try XCTUnwrap(
            G2TwoToneCaptionRenderer.exportCanvasPNG(splitShort, greenWaveguide: true, showTileGuides: false)
        )
        try splitShortPNG.write(to: dirURL.appendingPathComponent("g2-preview-split-bilingual-short.png"))

        // 7. Split bilingual Tibetan previews (BOTH zh-TW -> bo AND bo -> zh-TW).
        let boDemo = "སྐུ་ཁམས་བཟང་། ང་ནི་བསྟན་འཛིན་དབྱངས་ཅན་མཚོ་ཡིན། འདི་ནི་བོད་མིའི་མིང་ཞིག་རེད། ཡིན་ནའང་ང་ནི་ཐའེ་ཝན་ནས་ཡིན། ཐུགས་རྗེ་ཆེ་ཞུ།"
        let zhDemo = "大家好，我是測試讀者。這是一個藏文名字，但我來自臺灣，謝謝大家給我這個機會。"

        let zhToBo = G2TwoToneCaptionRenderer.render(
            .init(
                current: boDemo,
                spokenChars: boDemo.utf16.count,
                secondary: zhDemo,
                layout: .splitBilingual,
                dimLevel: 7,
                fontSize: 24
            )
        )
        let zhToBoPNG = try XCTUnwrap(
            G2TwoToneCaptionRenderer.exportCanvasPNG(zhToBo, greenWaveguide: true, showTileGuides: false)
        )
        try zhToBoPNG.write(to: dirURL.appendingPathComponent("g2-preview-tibetan-zh-to-bo.png"))

        let zhToBoGuidesPNG = try XCTUnwrap(
            G2TwoToneCaptionRenderer.exportCanvasPNG(zhToBo, greenWaveguide: true, showTileGuides: true)
        )
        try zhToBoGuidesPNG.write(to: dirURL.appendingPathComponent("g2-preview-tibetan-zh-to-bo-guides.png"))

        let boToZh = G2TwoToneCaptionRenderer.render(
            .init(
                current: zhDemo,
                spokenChars: zhDemo.utf16.count,
                secondary: boDemo,
                layout: .splitBilingual,
                dimLevel: 7,
                fontSize: 24
            )
        )
        let boToZhPNG = try XCTUnwrap(
            G2TwoToneCaptionRenderer.exportCanvasPNG(boToZh, greenWaveguide: true, showTileGuides: false)
        )
        try boToZhPNG.write(to: dirURL.appendingPathComponent("g2-preview-tibetan-bo-to-zh.png"))

        // 8. Full-canvas 6-line Tibetan translation-only preview (en -> bo default mode).
        let boSixLine = [
            "སྐུ་ཁམས་བཟང་། ང་ནི་བསྟན་འཛིན་དབྱངས་ཅན་མཚོ་ཡིན།",
            "འདི་ནི་བོད་མིའི་མིང་ཞིག་རེད། ཡིན་ནའང་ང་ནི་ཐའེ་ཝན་ནས་ཡིན།",
            "སྒྱུ་རྩལ་ཚན་རིག་དངོས་མང་འགྲེམས་སྟོན་ཁང་དང་ཐེབས་རྩ་འཛུགས་ལ་ཐུགས་རྗེ་ཆེ་ཞུ།",
            "སྐད་ཡིག་ཐམས་ཅད་ལ་འདྲ་མཉམ་དང་གསལ་བའི་བར་སྟོང་སྤྲོད་པ་འདི་རང་བཞིན་གྱིས་བྱམས་བརྩེའི་ཇུས་འགོད་ཡིན།",
        ].joined(separator: "\n")
        let fullBo = G2TwoToneCaptionRenderer.render(
            .init(
                current: boSixLine,
                spokenChars: boSixLine.utf16.count,
                upcoming: "",
                layout: .inline,
                dimLevel: 7,
                fontSize: 22
            )
        )
        let fullBoPNG = try XCTUnwrap(
            G2TwoToneCaptionRenderer.exportCanvasPNG(fullBo, greenWaveguide: true, showTileGuides: false)
        )
        try fullBoPNG.write(to: dirURL.appendingPathComponent("g2-preview-tibetan-6line-full.png"))

        let fullBoGuidesPNG = try XCTUnwrap(
            G2TwoToneCaptionRenderer.exportCanvasPNG(fullBo, greenWaveguide: true, showTileGuides: true)
        )
        try fullBoGuidesPNG.write(to: dirURL.appendingPathComponent("g2-preview-tibetan-6line-full-guides.png"))
    }

    @MainActor
    func testG2RichTextImmediateCancelsStaleCoalesceTimerAndNeverJumpsBackwards() async {
        let g2 = G2()
        let makeFrame: (Int, String, String, String) -> SceneFrame = { spoken, text, change, hash in
            SceneFrame(
                appId: "com.mentra.teleprompter",
                epoch: 1,
                replay: false,
                elements: [
                    SceneElement(
                        id: "prompter",
                        type: "rich_text",
                        x: 88, y: 44, w: 400, h: 200,
                        text: text,
                        data: nil,
                        border: 0, radius: 0,
                        change: change,
                        contentHash: hash,
                        spokenChars: spoken,
                        upcoming: "\(self.s01Clause2)\n\(self.s01Clause3)",
                        dimLevel: 7,
                        fontSize: 24
                    ),
                ],
                removed: []
            )
        }

        // 1. Initial immediate render (spokenChars = 0).
        await g2.applySceneFrame(makeFrame(0, s01Clause1, "created", "h0"))
        g2.testPageCreated = true
        g2.testMarkAllCurrentTilesUploaded()
        XCTAssertEqual(g2.testLastCommittedRichTextSpokenChars, 0)

        // 2. Rapid mid-clause partial (spokenChars = 6) within 220ms -> schedules coalesce timer!
        await g2.applySceneFrame(makeFrame(6, s01Clause1, "updated", "h1"))
        XCTAssertTrue(g2.testHasPendingRichTextCoalesceTask, "Mid-clause update inside 220ms window must coalesce")

        // 3. Immediate completion frame (spokenChars == text.utf16.count) overtakes the pending coalesce!
        let fullLen = s01Clause1.utf16.count
        await g2.applySceneFrame(makeFrame(fullLen, s01Clause1, "updated", "h2"))
        XCTAssertFalse(g2.testHasPendingRichTextCoalesceTask, "Immediate render must cancel pending coalesce task")
        XCTAssertEqual(g2.testLastCommittedRichTextSpokenChars, fullLen)

        // 4. Wait well past the 220ms coalesce window — stale spokenChars=6 timer must NEVER fire!
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(
            g2.testLastCommittedRichTextSpokenChars,
            fullLen,
            "Stale coalesce timer must NEVER overwrite a newer immediate frame backwards!"
        )

        // 5. Same check across clause change: prime render timestamp, schedule coalesced partial on clause 1 -> immediate clause 2!
        await g2.applySceneFrame(makeFrame(4, s01Clause1, "updated", "h3a"))
        await g2.applySceneFrame(makeFrame(8, s01Clause1, "updated", "h3"))
        XCTAssertTrue(g2.testHasPendingRichTextCoalesceTask)
        await g2.applySceneFrame(makeFrame(0, s01Clause2, "updated", "h4"))
        XCTAssertFalse(g2.testHasPendingRichTextCoalesceTask)
        XCTAssertEqual(g2.testLastCommittedRichTextText, s01Clause2)
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(g2.testLastCommittedRichTextText, s01Clause2, "Stale clause 1 timer must NEVER resurrect over clause 2!")
    }

    @MainActor
    func testDeviceManagerSerializesConcurrentRichTextSceneFramesInOrder() async {
        final class SuspendingSceneRecorder: SGCManager {
            var type = "G2Test"
            let hasMic = false
            var recordedSpoken: [Int] = []
            private var inApply = false
            var observedOverlap = false

            func applySceneFrame(_ frame: SceneFrame) async {
                if inApply { observedOverlap = true }
                inApply = true
                // Yield across suspension points to expose any concurrent Task overtaking!
                try? await Task.sleep(nanoseconds: 3_000_000)
                if let spoken = frame.elements.first?.spokenChars {
                    recordedSpoken.append(spoken)
                }
                inApply = false
            }

            func setMicEnabled(_: Bool) {}
            func sortMicRanking(list: [String]) -> [String] { list }
            func sendJson(_: [String: Any], wakeUp _: Bool, requireAck _: Bool) {}
            func uploadPhoto(_: PhotoRequest) {}
            func startStream(_: [String: Any]) {}
            func stopStream() {}
            func sendStreamKeepAlive(_: [String: Any]) {}
            func startVideoRecording(requestId _: String, save _: Bool, sound _: Bool) {}
            func stopVideoRecording(requestId _: String) {}
            func sendButtonPhotoSettings() {}
            func sendButtonVideoRecordingSettings() {}
            func sendCameraFovSetting() {}
            func sendButtonMaxRecordingTime() {}
            func setBrightness(_: Int, autoMode _: Bool) {}
            func sendText(_: String) async {}
            func sendTextWall(_: String) async {}
            func sendDoubleTextWall(_: String, _: String) async {}
            func displayBitmap(base64ImageData _: String, x _: Int32?, y _: Int32?, width _: Int32?, height _: Int32?) async -> Bool { false }
            func showDashboard() {}
            func setDashboardPosition(_: Int, _: Int) {}
            func setHeadUpAngle(_: Int) {}
            func getBatteryStatus() {}
            func setSilentMode(_: Bool) {}
            func exit() {}
            func clearDisplay() {}
            func sendShutdown() {}
            func sendReboot() {}
            func sendRgbLedControl(requestId _: String, packageName _: String?, action _: String, color _: String?, onDurationMs _: Int, offDurationMs _: Int, count _: Int) {}
            func disconnect() {}
            func forget() {}
            func findCompatibleDevices() {}
            func stopScan() {}
            func connectById(_: String) {}
            func getConnectedBluetoothName() -> String? { nil }
            func cleanup() {}
            func ping() {}
            func dbg1() {}
            func dbg2() {}
            func connectController() {}
            func disconnectController() {}
            func requestWifiScan(scanId _: String?) {}
            func sendWifiCredentials(_: String, _: String) {}
            func forgetWifiNetwork(_: String) {}
            func sendHotspotState(_: Bool) {}
            func sendUserEmailToGlasses(_: String) {}
            func sendOtaStart(otaVersionUrl _: String?) {}
            func sendOtaQueryStatus() {}
            func queryGalleryStatus() {}
            func sendGalleryMode() {}
            func requestVersionInfo() {}
            func sendIncidentId(_: String, apiBaseUrl _: String?) {}
        }

        let manager = DeviceManager()
        let recorder = SuspendingSceneRecorder()
        manager.sgc = recorder
        DeviceStore.shared.apply("glasses", "fullyBooted", true)
        DeviceStore.shared.apply("glasses", "headUp", false)
        DeviceStore.shared.apply("bluetooth", "contextual_dashboard", false)
        DeviceStore.shared.apply("bluetooth", "screen_disabled", false)

        // Rapid burst of 20 ascending rich_text scene events (simulating rapid ASR partials).
        for step in 0 ..< 20 {
            manager.displayEvent([
                "view": "main",
                "scene": [
                    "appId": "com.mentra.teleprompter",
                    "sceneEpoch": 1,
                    "elements": [
                        [
                            "id": "prompter",
                            "type": "rich_text",
                            "change": step == 0 ? "created" : "updated",
                            "text": s01Clause1,
                            "spokenChars": step,
                            "upcoming": s01Clause2,
                            "contentHash": "h\(step)",
                        ] as [String: Any],
                    ],
                ] as [String: Any],
            ])
        }

        await manager.flushSceneDispatches()

        XCTAssertFalse(recorder.observedOverlap, "Scene dispatches must NEVER overlap concurrently")
        XCTAssertFalse(recorder.recordedSpoken.isEmpty)
        XCTAssertEqual(recorder.recordedSpoken.last, 19, "Final delivered frame MUST be the newest (spokenChars=19)")
        for idx in 1 ..< recorder.recordedSpoken.count {
            XCTAssertGreaterThanOrEqual(
                recorder.recordedSpoken[idx],
                recorder.recordedSpoken[idx - 1],
                "Serialized scene delivery must be strictly non-decreasing: \(recorder.recordedSpoken)"
            )
        }
    }

    func testFullCanvasSixLineTibetanInlineLayoutAndZeroSeamCrossing() {
        let boFont = G2TwoToneCaptionRenderer.resolveTibetanFont(size: 22)
        XCTAssertTrue(G2TwoToneCaptionRenderer.fontSupportsTibetan(boFont), "Resolved Tibetan font MUST map Tibetan Unicode glyphs")

        // 4 multi-line rolling paragraphs (>6 wrapped lines total) simulating CaptionsFormatter `en -> bo`.
        let rollingBo = [
            "སྐུ་ཁམས་བཟང་། ང་ནི་བསྟན་འཛིན་དབྱངས་ཅན་མཚོ་ཡིན།",
            "འདི་ནི་བོད་མིའི་མིང་ཞིག་རེད། ཡིན་ནའང་ང་ནི་ཐའེ་ཝན་ནས་ཡིན།",
            "སྒྱུ་རྩལ་ཚན་རིག་དངོས་མང་འགྲེམས་སྟོན་ཁང་དང་ཐེབས་རྩ་འཛུགས་ལ་ཐུགས་རྗེ་ཆེ་ཞུ།",
            "སྐད་ཡིག་ཐམས་ཅད་ལ་འདྲ་མཉམ་དང་གསལ་བའི་བར་སྟོང་སྤྲོད་པ་འདི་རང་བཞིན་གྱིས་བྱམས་བརྩེའི་ཇུས་འགོད་ཡིན།",
        ].joined(separator: "\n")

        let output = G2TwoToneCaptionRenderer.render(
            .init(
                current: rollingBo,
                spokenChars: rollingBo.utf16.count,
                upcoming: "",
                layout: .inline,
                dimLevel: 7,
                fontSize: 22
            )
        )

        XCTAssertGreaterThanOrEqual(output.allLines.count, 6)
        XCTAssertEqual(output.visibleLines.count, 6, "Full-canvas Tibetan mode must show 6 crisp lines across 2x2 tiles")
        // Tail-anchored to freshest 6 lines.
        XCTAssertEqual(output.windowStart, output.allLines.count - 6)
        let band0 = output.visibleLines.filter { $0.band == 0 }
        let band1 = output.visibleLines.filter { $0.band == 1 }
        XCTAssertEqual(band0.count, 3)
        XCTAssertEqual(band1.count, 3)
        // Full max brightness 15/15 in both bands, ZERO pixels on y = 99..100 tile seam!
        XCTAssertEqual(output.nibbles[0 ..< (99 * 400)].max(), 15)
        XCTAssertEqual(output.nibbles[(101 * 400) ..< (200 * 400)].max(), 15)
        XCTAssertEqual(output.nibbles[(99 * 400) ..< (100 * 400)].max(), 0, "Row y=99 must stay black")
        XCTAssertEqual(output.nibbles[(100 * 400) ..< (101 * 400)].max(), 0, "Row y=100 seam must stay black")
        // Final visible line contains tail of the rolling Tibetan text (and zero raw newlines).
        let visibleJoined = output.visibleLines.map(\.line.text).joined()
        XCTAssertTrue(visibleJoined.contains("ཇུས་འགོད་ཡིན།"), "Must tail-anchor to freshest Tibetan: \(visibleJoined)")
        XCTAssertFalse(visibleJoined.contains("\n"), "Wrapped lines must never contain raw newline scalars")
    }

    @MainActor
    func testG2DriverSafetyNetRoutesTibetanTextAndTextWallToBitmapNeverTextContainer() async {
        let g2 = G2()
        let boText = "སྐུ་ཁམས་བཟང་། ང་ནི་བསྟན་འཛིན་དབྱངས་ཅན་མཚོ་ཡིན།"

        // 1. Plain `type: "text"` scene frame containing Tibetan -> MUST route to 4-tile BMP, 0 TextContainers!
        let plainTextTibetanFrame = SceneFrame(
            appId: "com.mentra.translation",
            epoch: 1,
            replay: false,
            elements: [
                SceneElement(
                    id: "translation",
                    type: "text",
                    x: 0, y: 0, w: 576, h: 288,
                    text: boText,
                    data: nil,
                    border: 0, radius: 0,
                    change: "created",
                    contentHash: "t0"
                ),
            ],
            removed: []
        )
        await g2.applySceneFrame(plainTextTibetanFrame)
        XCTAssertEqual(g2.testTextContainerCount, 0, "Tibetan text MUST NEVER allocate a firmware TextContainer!")
        XCTAssertEqual(g2.testImageContainerSnapshots.count, 4, "Tibetan text MUST allocate 4x 200x100 BMP tiles")
        XCTAssertEqual(g2.testLastCommittedRichTextText, boText)

        // 2. Switching from English plain `type: "text"` -> Tibetan `type: "text"` under same id drops old TextContainer!
        let g2Switch = G2()
        let enFrame = SceneFrame(
            appId: "com.mentra.translation",
            epoch: 1,
            replay: false,
            elements: [
                SceneElement(
                    id: "translation",
                    type: "text",
                    x: 0, y: 0, w: 576, h: 288,
                    text: "Hello world",
                    data: nil,
                    border: 0, radius: 0,
                    change: "created",
                    contentHash: "en0"
                ),
            ],
            removed: []
        )
        await g2Switch.applySceneFrame(enFrame)
        XCTAssertEqual(g2Switch.testTextContainerCount, 1)

        await g2Switch.applySceneFrame(plainTextTibetanFrame)
        XCTAssertEqual(g2Switch.testTextContainerCount, 0, "Old English TextContainer must be removed when Tibetan bitmap takes over")
        XCTAssertEqual(g2Switch.testImageContainerSnapshots.count, 4)

        // 3. Legacy `sendTextWall` with Tibetan -> MUST also route to 4-tile BMP, 0 TextContainers!
        let g2Legacy = G2()
        await g2Legacy.sendTextWall(boText)
        XCTAssertEqual(g2Legacy.testTextContainerCount, 0)
        XCTAssertEqual(g2Legacy.testImageContainerSnapshots.count, 4)

        // 4. Legacy `sendDoubleTextWall` with English top + Tibetan bottom -> split bilingual BMP, 0 TextContainers!
        let g2Double = G2()
        await g2Double.sendDoubleTextWall("Hello everyone", boText)
        XCTAssertEqual(g2Double.testTextContainerCount, 0)
        XCTAssertEqual(g2Double.testImageContainerSnapshots.count, 4)
    }
}
