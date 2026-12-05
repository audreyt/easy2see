@testable import MentraBluetoothSDK
import XCTest

final class GmWireTests: XCTestCase {
    private static let publishedFrames = [
        "fa0000090101010106",
        "fa0000090101020107",
        "fa000009010106010b",
        "fa00000e01010e08000001050126",
        "fa00000e01010f08000001010123",
        "fa00000e01010a08000001040121",
        "fa00000e01010b08000001040122",
        "fa00001301012f080000010008000001000150",
        "fa00000e01012f08000001010143",
        "fa00000e01017608000001000189",
        "fa00000e0101760800000101018a",
        "fa0000130101760800000105080000013201ce",
        "fa0000110103010200000444656d6f029b",
        "fa00001b0103040500000e5b2248656c6c6f222c224869225d0541",
        "fa0000090103020109",
        "fa000020010401050000135b3630302c3335302c332c312c312c322c305d051d",
        "fa00001b0104050800000101050000095b2248656c6c6f225d0427",
        "fa000012010406050000055b302c355d026a",
        "fa000009010402010a",
        "fa0000650105010800000101050000537b226964223a312c2261223a2244656d6f222c2274797065223a302c227473223a302c2263223a2248656c6c6f222c227469223a2253444b222c22706b675f6e616d65223a226578616d706c652e73646b227d19eb",
        "fa000009010165016a",
        "fa000014010f2807000002000101000001000152",
        "fa000020010f280700000200020100000d01000a001400c8002800004869032b",
        "fa00001e010f280700000200030100000b02000a001400c8002801000279",
        "fa00001d010f280700000200050100000a030000000000640032010202",
        "fa00001f010f280700000200060100000c00000000000200020001f00f0271",
        "fa000014010f2807000002000401000001010156",
        "fa000024010f2807000002000701000011000000000002000200010000000220f00f029e",
        "fa000019010f28070000020008010000060000000100010165",
        "fa00002a010f2807000002000901000017000000010000000000000002000200010000000220f00f02ad",
        "fa00001f011001050000127b226f70223a2271756572795f636170227d07a4",
        "fa000022011001050000157b226f70223a2271756572795f737461747573227d091a",
        "fa000042011001050000357b226f70223a227363616e5f7374617274222c227265706f7274223a747275652c226475726174696f6e5f6d73223a31303030307d1399",
        "fa00001f011001050000127b226f70223a227363616e5f73746f70227d07a5",
        "fa000046011001050000397b226f70223a22636f6e6e656374222c2261646472223a2241413a42423a43433a44443a45453a4646222c22616464725f74797065223a307d127e",
        "fa000040011001050000337b226f70223a22656e61626c655f6869645f6576656e74222c22656e61626c65223a747275652c22726177223a66616c73657d1369",
        "fa00003f011001050000327b226f70223a22656e61626c655f6869645f6576656e74222c22656e61626c65223a747275652c22726177223a747275657d131c",
        "fa000025011001050000187b226f70223a2271756572795f676174745f6c697374227d0a47",
        "fa00003a0110010500002d7b226f70223a2271756572795f6869645f64657363222c22696e636c7564655f757361676573223a747275657d120e",
        "fa000041011003050000347b22736571223a31322c226f70223a2272656164222c226c6973745f6964223a312c2276616c75655f68616e646c65223a33377d11d2",
        "fa000048011003050000357b22736571223a31332c226f70223a227772697465222c226c6973745f6964223a312c2276616c75655f68616e646c65223a33377d0100000201021270",
        "fa000071011003050000647b22736571223a31342c226f70223a22737562736372696265222c226c6973745f6964223a312c2276616c75655f68616e646c65223a33372c22636363645f68616e646c65223a33382c227375627363726962655f74797065223a226e6f74696679227d2331",
        "fa0000590110030500004c7b22736571223a31352c226f70223a22756e737562736372696265222c226c6973745f6964223a312c2276616c75655f68616e646c65223a33372c22636363645f68616e646c65223a33387d1a7b",
        "fa00005801100b0500004b7b2276657273696f6e223a312c2272756c6573223a5b7b2274797065223a2275736167655f6b6579222c2270616765223a31322c227573616765223a3230352c226b6579223a31307d5d7d1985",
        "fa000020011001050000137b226f70223a22646973636f6e6e656374227d0807",
        "fa00001c0110010500000f7b226f70223a22756e626f6e64227d065b",
        "fa00005d0110040500004a7b22736571223a31322c226576656e74223a22726561645f726573756c74222c226c6973745f6964223a312c2276616c75655f68616e646c65223a33372c226174745f657272223a307d0100000201021a17",
        "fa00004a011004050000387b226576656e74223a226e6f74696679222c22736571223a302c226c6973745f6964223a312c2276616c75655f68616e646c65223a33377d010000010113f0",
        "fa00000e01100106000001000121",
        "fa0000970110020500008a7b22736571223a302c227363616e5f6964223a312c2264657669636573223a5b7b226164765f61646472223a2241413a42423a43433a44443a45453a4646222c226164765f616464725f74797065223a302c2272737369223a2d34382c226e616d65223a2244656d6f20484944222c22736572766963655f7575696473223a5b2231383132225d7d5d7d2c77",
        "fa00008a0110070500007d7b227374617465223a322c22726561736f6e223a312c22657272223a302c22636f6e6e6563746564223a312c22626f6e646564223a312c226869645f7265616479223a312c22676174745f7265616479223a302c2261646472223a2241413a42423a43433a44443a45453a4646222c22616464725f74797065223a307d282f",
        "fa00008a0110070500007d7b227374617465223a342c22726561736f6e223a352c22657272223a302c22636f6e6e6563746564223a302c22626f6e646564223a312c226869645f7265616479223a302c22676174745f7265616479223a302c2261646472223a2241413a42423a43433a44443a45453a4646222c22616464725f74797065223a307d2833",
        "fa0000990110060500008c7b2274797065223a226869645f6b6579222c226b6579223a302c227068617365223a302c22737263223a312c2261786973223a302c22726964223a312c22617070223a36353534322c2276616c223a312c226e6f726d223a312c2278223a302c2279223a302c226d6f64223a302c2270616765223a372c227573616765223a38322c227473223a313030307d28cc",
        "fa0000990110060500008c7b2274797065223a226869645f6b6579222c226b6579223a302c227068617365223a312c22737263223a312c2261786973223a302c22726964223a312c22617070223a36353534322c2276616c223a302c226e6f726d223a302c2278223a302c2279223a302c226d6f64223a302c2270616765223a372c227573616765223a38322c227473223a313130307d28cc",
        "fa000035011006050000227b2274797065223a226869645f726177222c22726964223a312c226c656e223a327d0100000201000c00",
    ]

    func testPublishedFramesRoundTripAtEveryWriteLimit() {
        XCTAssertEqual(Self.publishedFrames.count, 55)
        for hex in Self.publishedFrames {
            let packet = Data(gmHex: hex)
            let body = packet.subdata(in: 7 ..< packet.count - 2)
            let service = packet[5]
            let command = packet[6]
            XCTAssertEqual(GmWire.frames(event: 1, service: service, command: command, body: body)?.first, packet, hex)
            for limit in [20, 64, 244, 512] {
                let parts = GmWire.frames(event: 1, service: service, command: command, body: body, frameBytes: limit)
                XCTAssertEqual(GmWire.reassemble(parts ?? []), body, "\(hex) @ \(limit)")
            }
        }
    }

    func testBrightnessHeartbeatAndTextCommandsMatchThePublishedBytes() {
        XCTAssertEqual(GmWire.frames(event: 1, service: 1, command: 14, body: GmCommands.brightness(5)!)?.first?.gmHex,
                       "fa00000e01010e08000001050126")
        XCTAssertEqual(GmWire.frames(event: 1, service: 1, command: 1, body: Data())?.first?.gmHex, "fa0000090101010106")
        let translated = GmCommands.translationFinal(translated: "Hello", source: "Hi")!
        XCTAssertEqual(GmWire.frames(event: 1, service: 3, command: 4, body: translated)?.first?.gmHex,
                       "fa00001b0103040500000e5b2248656c6c6f222c224869225d0541")
        let page = GmCommands.teleprompterStart()!
        XCTAssertEqual(GmWire.frames(event: 1, service: 4, command: 1, body: page)?.first?.gmHex,
                       "fa000020010401050000135b3630302c3335302c332c312c312c322c305d051d")
        let line = GmCommands.teleprompterText(["Hello"])!
        XCTAssertEqual(GmWire.frames(event: 1, service: 4, command: 5, body: line)?.first?.gmHex,
                       "fa00001b0104050800000101050000095b2248656c6c6f225d0427")
        let note = GmCommands.notification(
            id: 1, app: "Demo", title: "SDK", body: "Hello", timestampSeconds: 0, packageName: "example.sdk"
        )!
        XCTAssertEqual(GmWire.frames(event: 1, service: 5, command: 1, body: note)?.first?.gmHex, Self.publishedFrames[19])
    }

    func testSixHundredBytePayloadSplitsInto512And116() {
        let body = GmWire.applicationBody(channel: 1, payload: Data(repeating: 0x41, count: 600))!
        let frames = GmWire.frames(event: 1, service: 0x0F, command: 0x28, body: body)!
        XCTAssertEqual(frames.map(\.count), [512, 116])
        XCTAssertEqual(frames.map { Data($0.suffix(2)).gmHex }, ["7f31", "1bd1"])
        XCTAssertEqual(Data(frames[0].prefix(17)).gmHex, "fa00026b010f2807000002000101000258")
        XCTAssertEqual(Data(frames[1].prefix(7)).gmHex, "0100026b010f28")
        XCTAssertEqual(GmWire.reassemble(frames), body)
        XCTAssertNil(GmWire.reassemble([frames[0]]))
        XCTAssertNil(GmWire.reassemble(frames.reversed()))
        XCTAssertNil(GmWire.reassemble(frames + [frames[1]]))
        var damaged = [UInt8](frames[0])
        damaged[damaged.count - 1] ^= 1
        XCTAssertNil(GmWire.parseFrame(Data(damaged)))
    }

    func testTwentyByteFallbackReassemblesTheSameBody() {
        let body = GmWire.applicationBody(channel: 1, payload: Data(repeating: 0x41, count: 600))!
        let frames = GmWire.frames(event: 1, service: 0x0F, command: 0x28, body: body, frameBytes: 20)!
        XCTAssertEqual(frames.count, 56)
        XCTAssertEqual(frames[0].gmHex, "fa00026b010f2807000002000101000258410245")
        XCTAssertTrue(frames.dropFirst().allSatisfy { $0.count <= 20 })
        XCTAssertEqual(GmWire.reassemble(frames), body)
        XCTAssertNil(GmWire.frames(event: 1, service: 1, command: 1, body: Data(), frameBytes: 9))
    }

    func testMalformedTLVsAreRejected() {
        XCTAssertNil(GmWire.parseTLVs(Data(gmHex: "08000002ff")))
        XCTAssertNil(GmWire.parseTLVs(Data(gmHex: "080000020001")))
        XCTAssertNil(GmWire.parseFrame(Data([0xFA])))
        let status = GmWire.parseTLVs(Data(gmHex: "0600000100"))
        XCTAssertEqual(status?.first?.kind, GmWire.tlvStatus)
        XCTAssertEqual(status?.first?.value.first, 0)
    }

    func testGray4BitmapMatchesThePublishedCheckerboard() {
        let body = GmWire.webBridgeBitmap(x: 0, y: 0, width: 2, height: 2, samples: [255, 0, 0, 255])!
        XCTAssertEqual(GmWire.frames(event: 1, service: 0x0F, command: 0x28, body: body)?.first?.gmHex,
                       "fa00001f010f280700000200060100000c00000000000200020001f00f0271")
        XCTAssertEqual(GmWire.gray4(width: 2, height: 2, samples: [255, 0, 0, 255]), Data([0xF0, 0x0F]))
    }

    func testReceiverHandlesDirtyBytesSplitsAndANewFrame() {
        var receiver = GmReceiver()
        let brightness = Data(gmHex: "fa00000e01010e08000001050126")
        XCTAssertTrue(receiver.ingest(Data([0x00, 0xFF])).isEmpty)
        XCTAssertEqual(receiver.ingest(Data(brightness.prefix(4))).count, 0)
        let messages = receiver.ingest(Data(brightness.dropFirst(4)))
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].command, 14)
        XCTAssertEqual(messages[0].body, Data(gmHex: "0800000105"))
        let heartbeat = Data(gmHex: "fa0000090101010106")
        let both = receiver.ingest(heartbeat + brightness)
        XCTAssertEqual(both.map(\.command), [1, 14])
        XCTAssertTrue(receiver.ingest(Data()).isEmpty)
    }

    func testFragmentTransferWaitsForFlowControlThenAFinalStatus() {
        let body = GmWire.applicationBody(channel: 1, payload: Data(repeating: 0x41, count: 600))!
        let frames = GmWire.frames(event: 7, service: 0x0F, command: 0x28, body: body, frameBytes: 20)!
        var early = GmTransfer(event: 7, frames: frames)
        XCTAssertEqual(early.frameToWrite, frames[0])
        early.markWritten()
        let status = GmWire.Inbound(event: 7, service: 0x0F, command: 0x28, body: Data(gmHex: "0600000101"))
        XCTAssertNil(early.advance(emptyNotification: false, message: status))
        XCTAssertEqual(early.phase, .failed)
        var paced = GmTransfer(event: 7, frames: frames)
        _ = paced.frameToWrite
        paced.markWritten()
        XCTAssertEqual(paced.advance(emptyNotification: true, message: nil), frames[1])
        paced.markWritten()
        // Walk the remaining credits, then require a nonempty final response.
        while paced.phase == .needsFlow {
            XCTAssertNotNil(paced.advance(emptyNotification: true, message: nil))
            paced.markWritten()
        }
        XCTAssertEqual(paced.phase, .needsFinal)
        XCTAssertNil(paced.advance(emptyNotification: true, message: nil))
        let unrelated = GmWire.Inbound(event: 1, service: 1, command: 1, body: Data(gmHex: "0600000100"))
        XCTAssertNil(paced.advance(emptyNotification: false, message: unrelated))
        XCTAssertEqual(paced.phase, .needsFinal)
        let ok = GmWire.Inbound(event: 7, service: 0x0F, command: 0x28, body: Data(gmHex: "0600000100"))
        XCTAssertNil(paced.advance(emptyNotification: false, message: ok))
        XCTAssertEqual(paced.phase, .done)
        XCTAssertEqual(status.status, 1)
    }

    func testPacedQueueKeepsOnlyTheLatestTextAndWaitsFor30Hz() {
        var queue = GmSendQueue()
        let first = item("hud-text", paced: true, event: 1)
        let second = item("hud-text", paced: true, event: 2)
        let brightness = item("brightness", paced: false, event: 3)
        queue.enqueue(first)
        queue.enqueue(brightness)
        queue.enqueue(second)
        XCTAssertEqual(queue.queued.map(\.event), [2, 3])
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(queue.next(now: start)?.event, 2)
        XCTAssertNil(queue.next(now: start))
        queue.finished()
        XCTAssertEqual(queue.next(now: start.addingTimeInterval(0.01))?.event, 3)
    }

    func testEventIdsStayUniqueWhilePending() {
        var ids = GmEventIds()
        var held: [UInt8] = []
        for _ in 0 ..< 255 {
            held.append(ids.allocate()!)
        }
        XCTAssertNil(ids.allocate())
        XCTAssertEqual(Set(held).count, 255)
        XCTAssertFalse(held.contains(0))
        ids.release(held[0])
        XCTAssertEqual(ids.allocate(), held[0])
    }

    func testScanFilterMatchesTheLegacyServiceAndNotNimo() {
        XCTAssertTrue(GmScanFilter.matches(name: "Something", advertisedServices: ["FB349B5F-8000-0080-0010-002020000000"]))
        XCTAssertTrue(GmScanFilter.matches(name: "MemoMind One"))
        XCTAssertTrue(GmScanFilter.matches(name: "XGIMI Glass"))
        XCTAssertTrue(GmScanFilter.matches(name: "GM-1042"))
        XCTAssertFalse(GmScanFilter.matches(name: "NIMO_1234"))
        XCTAssertFalse(GmScanFilter.matches(name: "Even Realities G2"))
        XCTAssertFalse(GmScanFilter.matches(name: nil, advertisedServices: ["00002020-0000-1000-8000-00805F9B34FB"]))
        XCTAssertTrue(GmScanFilter.isRejectedService("00007033-0000-1000-8000-00805F9B34FB"))
    }

    func testBrightnessAndOpticLevels() {
        XCTAssertEqual(GmLevels.brightness(percent: 0), 0)
        XCTAssertEqual(GmLevels.brightness(percent: 50), 5)
        XCTAssertEqual(GmLevels.brightness(percent: 100), 10)
        XCTAssertEqual(GmLevels.optic(-3), 0)
        XCTAssertEqual(GmLevels.optic(4), 4)
        XCTAssertEqual(GmLevels.optic(11), 8)
        XCTAssertEqual(GmLevels.angle(90), 60)
    }

    func testEmptyPayloadsAndInt8Bounds() {
        let empty = GmWire.frames(event: 1, service: 1, command: 1, body: Data(), frameBytes: 10)!
        XCTAssertEqual(empty.count, 1)
        XCTAssertEqual(empty[0].count, GmWire.headerAndChecksum)
        XCTAssertEqual(GmWire.reassemble(empty), Data())
        XCTAssertEqual(GmWire.parseTLVs(Data())?.count, 0)
        XCTAssertNil(GmWire.applicationBody(channel: 1, payload: Data()))
        XCTAssertNil(GmWire.int8(-1))
        XCTAssertNil(GmWire.int8(256))
        XCTAssertEqual(GmWire.int8(0)?.gmHex, "0800000100")
        XCTAssertEqual(GmWire.int8(255)?.gmHex, "08000001ff")
    }

    func testExactMultipleFragmentSizesAnd239FragmentLimit() {
        // At frameBytes = 20, capacity is 11 body bytes per fragment.
        for count in [11, 22, 33] {
            let body = Data(repeating: 0x5A, count: count)
            let parts = GmWire.frames(event: 2, service: 1, command: 1, body: body, frameBytes: 20)!
            XCTAssertEqual(parts.count, count / 11)
            XCTAssertTrue(parts.allSatisfy { $0.count == 20 })
            XCTAssertEqual(GmWire.reassemble(parts), body)
        }
        // At frameBytes = 512, capacity is 503 body bytes per fragment.
        for count in [503, 1006] {
            let body = Data(repeating: 0x33, count: count)
            let parts = GmWire.frames(event: 3, service: 1, command: 1, body: body, frameBytes: 512)!
            XCTAssertEqual(parts.count, count / 503)
            XCTAssertTrue(parts.allSatisfy { $0.count == 512 })
            XCTAssertEqual(GmWire.reassemble(parts), body)
        }
        // Exactly 239 fragments succeeds; 240 fragments is rejected.
        let maxBody = Data(repeating: 0x42, count: 239 * 11)
        let maxParts = GmWire.frames(event: 4, service: 1, command: 1, body: maxBody, frameBytes: 20)
        XCTAssertEqual(maxParts?.count, 239)
        XCTAssertEqual(GmWire.reassemble(maxParts ?? []), maxBody)
        let tooMany = Data(repeating: 0x42, count: 239 * 11 + 1)
        XCTAssertNil(GmWire.frames(event: 4, service: 1, command: 1, body: tooMany, frameBytes: 20))
    }

    func testEventIdsWrapAroundFrom255To1Skipping0() {
        var ids = GmEventIds()
        var firstPass: [UInt8] = []
        for _ in 0 ..< 255 {
            firstPass.append(ids.allocate()!)
        }
        XCTAssertEqual(firstPass.first, 1)
        XCTAssertEqual(firstPass.last, 255)
        XCTAssertEqual(ids.inUse, 255)
        XCTAssertNil(ids.allocate())
        // Release 1 and 255; next wrap should allocate 1 then 255, never 0.
        ids.release(1)
        ids.release(255)
        XCTAssertEqual(ids.inUse, 253)
        XCTAssertEqual(ids.allocate(), 1)
        XCTAssertEqual(ids.allocate(), 255)
        XCTAssertNil(ids.allocate())
    }

    func testMalformedInboundFramesAndSlices() {
        // Invalid head bytes (0x00, 0xF0, 0xF9, 0xFB, 0xFF) with otherwise valid checksum.
        for badHead: UInt8 in [0x00, 0xF0, 0xF9, 0xFB, 0xFF] {
            var raw = Data([badHead, 0x00, 0x00, 0x09, 0x01, 0x01, 0x01])
            let sum = raw.reduce(0) { $0 + Int($1) } & 0xFFFF
            raw.append(UInt8((sum >> 8) & 0xFF))
            raw.append(UInt8(sum & 0xFF))
            XCTAssertNil(GmWire.parseFrame(raw), "head \(badHead) should be rejected")
        }
        // Logical length smaller than physical length, or above maxLogical.
        for badLogical in [8, GmWire.maxLogical + 1] {
            var raw = Data([0xFA])
            raw.append(contentsOf: GmWire.be24(badLogical))
            raw.append(contentsOf: [0x01, 0x01, 0x01])
            let sum = raw.reduce(0) { $0 + Int($1) } & 0xFFFF
            raw.append(UInt8((sum >> 8) & 0xFF))
            raw.append(UInt8(sum & 0xFF))
            XCTAssertNil(GmWire.parseFrame(raw))
        }
        // Non-zero-startIndex Data slices work safely in frames() and parseFrame().
        let paddedBody = Data([0xDE, 0xAD, 0xBE, 0xEF]) + GmCommands.brightness(5)!
        let bodySlice = paddedBody.dropFirst(4)
        let slicedFrames = GmWire.frames(event: 1, service: 1, command: 14, body: bodySlice)!
        XCTAssertEqual(slicedFrames[0].gmHex, "fa00000e01010e08000001050126")
        let paddedPacket = Data([0x00, 0x00, 0x00]) + slicedFrames[0]
        let parsed = GmWire.parseFrame(paddedPacket.dropFirst(3))
        XCTAssertEqual(parsed?.chunk, Data(gmHex: "0800000105"))
        // Oversized packet array (> 240) returns nil instead of trapping on UInt8 conversion.
        XCTAssertNil(GmWire.reassemble([]))
        XCTAssertNil(GmWire.reassemble(Array(repeating: slicedFrames[0], count: 260)))
        // Multiple trailing NULs on JSON TLV are tolerated.
        let nulJson = GmWire.tlv(GmWire.tlvJSON, Data("{\"ok\":true}\0\0".utf8))!
        XCTAssertEqual(GmWire.parseTLVs(nulJson)?.count, 1)
        let msg = GmWire.Inbound(event: 1, service: 1, command: 2, body: nulJson)
        XCTAssertEqual(msg.text, "{\"ok\":true}")
    }

    func testReceiverHandlesTrailingGarbageMultiFrameAndLargeNoise() {
        var receiver = GmReceiver()
        let heartbeat = Data(gmHex: "fa0000090101010106")
        // Complete single-frame packet followed immediately by non-frame trailing garbage.
        let withTrailing = receiver.ingest(heartbeat + Data([0x00, 0xFF]))
        XCTAssertEqual(withTrailing.count, 1)
        XCTAssertEqual(withTrailing[0].command, 1)
        // Multi-frame reassembly across split chunks.
        let body = GmWire.applicationBody(channel: 1, payload: Data(repeating: 0x41, count: 40))!
        let parts = GmWire.frames(event: 9, service: 0x0F, command: 0x28, body: body, frameBytes: 20)!
        XCTAssertTrue(receiver.ingest(parts[0]).isEmpty)
        var assembled: [GmWire.Inbound] = []
        for part in parts.dropFirst() {
            assembled.append(contentsOf: receiver.ingest(part))
        }
        XCTAssertEqual(assembled.count, 1)
        XCTAssertEqual(assembled[0].event, 9)
        XCTAssertEqual(assembled[0].body, body)
        // A new 0xFA frame replaces an incomplete partial message.
        XCTAssertTrue(receiver.ingest(parts[0]).isEmpty)
        let replaced = receiver.ingest(heartbeat)
        XCTAssertEqual(replaced.count, 1)
        XCTAssertEqual(replaced[0].command, 1)
        // Large garbage stream (> maxFrameBytes) does not stack-overflow or block a subsequent frame.
        let noise = Data(repeating: 0xFA, count: 2048)
        let recovered = receiver.ingest(noise + heartbeat)
        XCTAssertEqual(recovered.count, 1)
        XCTAssertEqual(recovered[0].command, 1)
    }

    func testTransferCorrelatesServiceAndCommandWhenProvided() {
        let body = GmWire.applicationBody(channel: 1, payload: Data(repeating: 0x41, count: 30))!
        let frames = GmWire.frames(event: 5, service: 0x0F, command: 0x28, body: body, frameBytes: 20)!
        var transfer = GmTransfer(event: 5, service: 0x0F, command: 0x28, frames: frames)
        _ = transfer.frameToWrite
        transfer.markWritten()
        // Firmware-initiated message reusing event 5 on another service/command must not fail or advance the transfer.
        let unsolicited = GmWire.Inbound(event: 5, service: 0x03, command: 0x16, body: Data(gmHex: "0800000100"))
        XCTAssertNil(transfer.advance(emptyNotification: false, message: unsolicited))
        XCTAssertEqual(transfer.phase, .needsFlow)
        // Walk flow credits to needsFinal.
        while transfer.phase == .needsFlow {
            XCTAssertNotNil(transfer.advance(emptyNotification: true, message: nil))
            transfer.markWritten()
        }
        XCTAssertEqual(transfer.phase, .needsFinal)
        // Same event ID on a different command must not complete the transfer.
        XCTAssertNil(transfer.advance(emptyNotification: false, message: unsolicited))
        XCTAssertEqual(transfer.phase, .needsFinal)
        // Matching event + service + command completes it.
        let ack = GmWire.Inbound(event: 5, service: 0x0F, command: 0x28, body: Data(gmHex: "0600000100"))
        XCTAssertNil(transfer.advance(emptyNotification: false, message: ack))
        XCTAssertEqual(transfer.phase, .done)
    }

    func testWebBridgeStatusReadsInt8AndGenericStatus() {
        // Normal Web Bridge delivery ACK uses INT8 status + INT32 next_offset (PROTOCOL.md / bluetooth_wire.py).
        let int8Ok = GmWire.Inbound(
            event: 1,
            service: GmCommands.webBridge,
            command: GmCommands.webBridgeMessage,
            body: Data(gmHex: "08000001000300000400000000")
        )
        XCTAssertEqual(int8Ok.status, 0)

        let int8Err = GmWire.Inbound(
            event: 2,
            service: GmCommands.webBridge,
            command: GmCommands.webBridgeMessage,
            body: Data(gmHex: "08000001020300000400000000")
        )
        XCTAssertEqual(int8Err.status, 2)

        // Early dispatch failures on Web Bridge can still return generic STATUS (0x06).
        let genericErr = GmWire.Inbound(
            event: 3,
            service: GmCommands.webBridge,
            command: GmCommands.webBridgeMessage,
            body: Data(gmHex: "0600000105")
        )
        XCTAssertEqual(genericErr.status, 5)

        // Non-Web-Bridge messages must not treat an INT8 payload TLV as a status code.
        let otherInt8 = GmWire.Inbound(
            event: 4,
            service: GmCommands.translation,
            command: 0x16,
            body: Data(gmHex: "0800000101")
        )
        XCTAssertNil(otherInt8.status)
    }

    private func item(_ id: String, paced: Bool, event: UInt8) -> GmSendQueue.Item {
        GmSendQueue.Item(id: id, paced: paced, event: event, service: 1, command: 1, frames: [Data([event])])
    }
}

private extension Data {
    init(gmHex: String) {
        var data = Data()
        var index = gmHex.startIndex
        while index < gmHex.endIndex {
            let next = gmHex.index(index, offsetBy: 2)
            data.append(UInt8(gmHex[index ..< next], radix: 16)!)
            index = next
        }
        self = data
    }

    var gmHex: String { map { String(format: "%02x", $0) }.joined() }
}
