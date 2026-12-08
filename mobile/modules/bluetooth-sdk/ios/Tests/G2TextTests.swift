import Foundation
@testable import MentraBluetoothSDK
import XCTest

final class G2TextTests: XCTestCase {
    func testBlankRowsAreEncodedOnlyAtTheDeviceBoundary() {
        XCTAssertEqual(G2Text.containerContent("hello\n\nworld\n"), "hello\n\u{200B}\nworld\n\u{200B}")
        XCTAssertEqual(G2Text.containerContent(""), " ")
        XCTAssertEqual(G2Text.containerContent("hello\nworld"), "hello\nworld")
    }

    func testEvenBleTransportPacketsStayWithin244ByteAttMtuAtBoundaryLengths() {
        let cases: [(len: Int, expectedPackets: Int)] = [
            (0, 1),
            (1, 1),
            (234, 1), // 8B header + 234B payload + 2B CRC = 244B
            (235, 2), // 235B needs a separate 2B CRC packet so last packet doesn't hit 245B
            (236, 2),
            (237, 2),
            (470, 2), // 236 + 234 -> 244B + 244B
            (471, 3), // 236 + 235 -> 244B + 243B + 10B CRC
            (472, 3),
        ]
        for (len, expectedPackets) in cases {
            let payload = Data((0 ..< len).map { UInt8($0 & 0xFF) })
            let packets = EvenBLETransport.buildPackets(
                syncId: 7, serviceId: 0xE0, payload: payload, reserveFlag: true
            )
            XCTAssertEqual(packets.count, expectedPackets, "len=\(len)")
            var reassembled = Data()
            for (idx, packet) in packets.enumerated() {
                XCTAssertLessThanOrEqual(packet.count, 244, "len=\(len) pkt=\(idx) count=\(packet.count)")
                XCTAssertEqual(Int(packet[3]), packet.count - 8, "len=\(len) pkt=\(idx) payloadLen")
                XCTAssertEqual(Int(packet[4]), packets.count, "len=\(len) pkt=\(idx) totalPackets")
                XCTAssertEqual(Int(packet[5]), idx + 1, "len=\(len) pkt=\(idx) serialNum")
                let isLast = idx == packets.count - 1
                let chunkEnd = isLast ? packet.count - 2 : packet.count
                reassembled.append(packet[8 ..< chunkEnd])
            }
            XCTAssertEqual(reassembled, payload, "len=\(len) reassembled payload")
        }
    }
}
