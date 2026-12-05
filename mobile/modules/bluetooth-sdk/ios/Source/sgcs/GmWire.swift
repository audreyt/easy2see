import Foundation

/// MemoMind's public GM business framing.
///
/// Physical frames, TLV records, and the 512-byte write ceiling match
/// `GlassSDK/docs/examples/bluetooth_wire.py`. One complete physical frame is
/// one BLE characteristic write. `frameBytes` is that write limit, so a
/// 600-byte body at a 512-byte limit is the published 512+116 split, and the
/// same body at a 20-byte limit is the MTU fallback. This file does not build
/// `.gmp` installer transactions or the raw recording transport.
enum GmWire {
    static let maxLogical = 80 * 1024
    static let minFrameBytes = 10
    static let maxFrameBytes = 512
    static let headerAndChecksum = 9

    static let tlvBytes: UInt8 = 0x01
    static let tlvString: UInt8 = 0x02
    static let tlvInt32: UInt8 = 0x03
    static let tlvJSON: UInt8 = 0x05
    static let tlvStatus: UInt8 = 0x06
    static let tlvInt16: UInt8 = 0x07
    static let tlvInt8: UInt8 = 0x08

    /// System STATUS values. Plugin INT8 status is a different namespace.
    static let statusSuccess: UInt8 = 0
    static let statusRetry: UInt8 = 8

    struct TLV {
        let kind: UInt8
        let value: Data
    }

    struct Frame {
        let head: UInt8
        let logical: Int
        let event: UInt8
        let service: UInt8
        let command: UInt8
        let chunk: Data
        let raw: Data
    }

    struct Inbound {
        let event: UInt8
        let service: UInt8
        let command: UInt8
        let body: Data

        var tlvs: [TLV] {
            GmWire.parseTLVs(body) ?? []
        }

        var status: UInt8? {
            if let value = tlvs.first(where: { $0.kind == GmWire.tlvStatus })?.value.first {
                return value
            }
            if service == GmCommands.webBridge, command == GmCommands.webBridgeMessage {
                return tlvs.first(where: { $0.kind == GmWire.tlvInt8 })?.value.first
            }
            return nil
        }

        var text: String? {
            guard let value = tlvs.first(where: { $0.kind == GmWire.tlvString || $0.kind == GmWire.tlvJSON })?.value
            else { return nil }
            var trimmed = value[...]
            while trimmed.last == 0 { trimmed = trimmed.dropLast() }
            return String(data: Data(trimmed), encoding: .utf8)
        }
    }

    static func tlv(_ kind: UInt8, _ value: Data) -> Data? {
        guard value.count <= maxLogical - 13 else { return nil }
        var out = Data([kind])
        out.append(contentsOf: be24(value.count))
        out.append(value)
        return out
    }

    static func int8(_ value: Int) -> Data? {
        guard (0 ... 255).contains(value) else { return nil }
        return tlv(tlvInt8, Data([UInt8(value)]))
    }

    static func stringTLV(_ text: String) -> Data? {
        tlv(tlvString, Data(text.utf8))
    }

    static func jsonTLV(_ text: String) -> Data? {
        tlv(tlvJSON, Data(text.utf8))
    }

    /// Complete physical frames. `frameBytes` is the characteristic write limit.
    static func frames(event: UInt8, service: UInt8, command: UInt8, body: Data, frameBytes: Int = maxFrameBytes)
        -> [Data]?
    {
        guard (minFrameBytes ... maxFrameBytes).contains(frameBytes) else { return nil }
        guard body.count + headerAndChecksum <= maxLogical else { return nil }
        let capacity = frameBytes - headerAndChecksum
        var chunks: [Data] = []
        if body.isEmpty {
            chunks = [Data()]
        } else {
            var offset = 0
            while offset < body.count {
                let end = min(offset + capacity, body.count)
                let startIndex = body.index(body.startIndex, offsetBy: offset)
                let endIndex = body.index(body.startIndex, offsetBy: end)
                chunks.append(Data(body[startIndex ..< endIndex]))
                offset = end
            }
        }
        guard chunks.count <= 239 else { return nil }
        let logical = body.count + headerAndChecksum
        return chunks.enumerated().map { index, chunk in
            var raw = Data([index == 0 ? 0xFA : UInt8(index)])
            raw.append(contentsOf: be24(logical))
            raw.append(contentsOf: [event, service, command])
            raw.append(chunk)
            let sum = raw.reduce(0) { $0 + Int($1) } & 0xFFFF
            raw.append(UInt8((sum >> 8) & 0xFF))
            raw.append(UInt8(sum & 0xFF))
            return raw
        }
    }

    static func parseFrame(_ packet: Data) -> Frame? {
        guard (headerAndChecksum ... maxFrameBytes).contains(packet.count) else { return nil }
        let logical = Int(packet[packet.startIndex + 1]) << 16
            | Int(packet[packet.startIndex + 2]) << 8
            | Int(packet[packet.startIndex + 3])
        guard packet.count <= logical, logical <= maxLogical else { return nil }
        let head = packet[packet.startIndex]
        guard head == 0xFA || (1 ... 239).contains(head) else { return nil }
        let covered = packet.dropLast(2)
        let sum = covered.reduce(0) { $0 + Int($1) } & 0xFFFF
        let checksumStart = packet.index(packet.endIndex, offsetBy: -2)
        let checksumLast = packet.index(before: packet.endIndex)
        let found = Int(packet[checksumStart]) << 8 | Int(packet[checksumLast])
        guard sum == found else { return nil }
        let chunkStart = packet.index(packet.startIndex, offsetBy: 7)
        return Frame(
            head: head, logical: logical, event: packet[packet.startIndex + 4],
            service: packet[packet.startIndex + 5], command: packet[packet.startIndex + 6],
            chunk: Data(packet[chunkStart ..< checksumStart]), raw: Data(packet)
        )
    }

    /// Reassemble a supplied sequence of complete, ordered physical frames.
    static func reassemble(_ packets: [Data]) -> Data? {
        guard !packets.isEmpty, packets.count <= 240 else { return nil }
        var body = Data()
        var identity: (Int, UInt8, UInt8, UInt8)?
        for (index, packet) in packets.enumerated() {
            guard let frame = parseFrame(packet) else { return nil }
            let expected: UInt8 = index == 0 ? 0xFA : UInt8(index)
            guard frame.head == expected else { return nil }
            let current = (frame.logical, frame.event, frame.service, frame.command)
            if identity == nil { identity = current }
            guard identity! == current else { return nil }
            body.append(frame.chunk)
            if index < packets.count - 1, body.count >= frame.logical - headerAndChecksum { return nil }
        }
        guard let identity, body.count == identity.0 - headerAndChecksum else { return nil }
        return body
    }

    static func parseTLVs(_ body: Data) -> [TLV]? {
        var result: [TLV] = []
        var pos = 0
        let bytes = [UInt8](body)
        while pos < bytes.count {
            guard bytes.count - pos >= 4 else { return nil }
            let kind = bytes[pos]
            let size = Int(bytes[pos + 1]) << 16 | Int(bytes[pos + 2]) << 8 | Int(bytes[pos + 3])
            pos += 4
            guard size >= 0, pos + size <= bytes.count else { return nil }
            let value = Data(bytes[pos ..< pos + size])
            let fixed: [UInt8: Int] = [tlvInt32: 4, tlvStatus: 1, tlvInt16: 2, tlvInt8: 1]
            if let width = fixed[kind], size != width { return nil }
            if kind == tlvString || kind == tlvJSON {
                guard String(data: value, encoding: .utf8) != nil else { return nil }
            }
            if kind == tlvJSON {
                var trimmed = value[...]
                while trimmed.last == 0 { trimmed = trimmed.dropLast() }
                guard (try? JSONSerialization.jsonObject(with: Data(trimmed), options: [.fragmentsAllowed])) != nil
                else { return nil }
            }
            result.append(TLV(kind: kind, value: value))
            pos += size
        }
        return result
    }

    static func applicationBody(channel: Int, payload: Data) -> Data? {
        guard !payload.isEmpty, (0 ... 0xFFFF).contains(channel) else { return nil }
        let channelBytes = Data([UInt8((channel >> 8) & 0xFF), UInt8(channel & 0xFF)])
        guard let channelTLV = tlv(tlvInt16, channelBytes), let payloadTLV = tlv(tlvBytes, payload) else { return nil }
        return channelTLV + payloadTLV
    }

    /// GRAY_4 rows: high nibble is the left pixel, 0 black through 15 white.
    /// `samples` are 8-bit luminances, one per pixel, row-major.
    static func gray4(width: Int, height: Int, samples: [UInt8]) -> Data? {
        guard width > 0, height > 0, samples.count == width * height else { return nil }
        let stride = (width + 1) / 2
        var rows = [UInt8](repeating: 0, count: stride * height)
        for y in 0 ..< height {
            for x in 0 ..< width {
                let level = samples[y * width + x] >> 4
                let index = y * stride + x / 2
                if x % 2 == 0 {
                    rows[index] = level << 4
                } else {
                    rows[index] |= level
                }
            }
        }
        return Data(rows)
    }

    /// Web Bridge channel 6 bitmap. Stock firmware presents it only while a
    /// Web Bridge plugin is running; the caption path does not depend on it.
    static func webBridgeBitmap(x: Int, y: Int, width: Int, height: Int, samples: [UInt8]) -> Data? {
        guard let pixels = gray4(width: width, height: height, samples: samples) else { return nil }
        let stride = (width + 1) / 2
        var payload = Data()
        for value in [x, y, width, height, stride] {
            guard (0 ... 0xFFFF).contains(value) else { return nil }
            payload.append(UInt8((value >> 8) & 0xFF))
            payload.append(UInt8(value & 0xFF))
        }
        payload.append(pixels)
        return applicationBody(channel: 6, payload: payload)
    }

    static func be24(_ value: Int) -> [UInt8] {
        [UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }
}

enum GmJSON {
    /// Compact UTF-8 JSON. Strings keep their Unicode scalars; separators match
    /// the published examples (`[600,350,3,1,1,2,0]`, `["Hello","Hi"]`).
    static func string(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x00 ... 0x1F:
                out += String(format: "\\u%04x", scalar.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }

    static func ints(_ values: [Int]) -> String {
        "[" + values.map(String.init).joined(separator: ",") + "]"
    }

    static func strings(_ values: [String]) -> String {
        "[" + values.map(string).joined(separator: ",") + "]"
    }

    static func object(_ pairs: [(String, String)]) -> String {
        "{" + pairs.map { string($0.0) + ":" + $0.1 }.joined(separator: ",") + "}"
    }
}

enum GmCommands {
    static let system: UInt8 = 0x01
    static let translation: UInt8 = 0x03
    static let teleprompter: UInt8 = 0x04
    static let notification: UInt8 = 0x05
    static let webBridge: UInt8 = 0x0F

    static let heartbeat: UInt8 = 0x01
    static let deviceInfo: UInt8 = 0x02
    static let deviceStatus: UInt8 = 0x06
    static let screenHeight: UInt8 = 0x0A
    static let opticalDistance: UInt8 = 0x0B
    static let headUpAngle: UInt8 = 0x0C
    static let brightness: UInt8 = 0x0E
    static let autoBrightness: UInt8 = 0x0F
    static let webBridgeMessage: UInt8 = 0x28

    static func heartbeatBody() -> Data { Data() }

    static func brightness(_ level: Int) -> Data? { GmWire.int8(level) }

    static func autoBrightness(_ enabled: Bool) -> Data? { GmWire.int8(enabled ? 1 : 0) }

    static func screenHeight(_ level: Int) -> Data? { GmWire.int8(level) }

    static func opticalDistance(_ level: Int) -> Data? { GmWire.int8(level) }

    static func headUpAngle(_ degrees: Int) -> Data? { GmWire.int8(degrees) }

    /// Native teleprompter geometry. Levels are the firmware's, not pixels.
    static func teleprompterStart(
        width: Int = 600, height: Int = 350, cachePages: Int = 3, mode: Int = 1, fontSize: Int = 1,
        lineWidth: Int = 2, scene: Int = 0
    ) -> Data? {
        GmWire.jsonTLV(GmJSON.ints([width, height, cachePages, mode, fontSize, lineWidth, scene]))
    }

    /// `contentMode` 1 replaces the page, 2 prepends, 3 appends.
    static func teleprompterText(_ lines: [String], contentMode: Int = 1) -> Data? {
        guard let mode = GmWire.int8(contentMode),
              let json = GmWire.jsonTLV(GmJSON.strings(lines))
        else { return nil }
        return mode + json
    }

    static func translationStart(_ label: String = "Easy2See") -> Data? {
        GmWire.stringTLV(label)
    }

    /// Translated text first, source second, matching the native translation UI.
    static func translationFinal(translated: String, source: String) -> Data? {
        GmWire.jsonTLV(GmJSON.strings([translated, source]))
    }

    static func notification(id: Int, app: String, title: String, body: String, timestampSeconds: Int, packageName: String)
        -> Data?
    {
        guard let style = GmWire.int8(1) else { return nil }
        let json = GmJSON.object([
            ("id", String(id)),
            ("a", GmJSON.string(app)),
            ("type", "0"),
            ("ts", String(timestampSeconds)),
            ("c", GmJSON.string(body)),
            ("ti", GmJSON.string(title)),
            ("pkg_name", GmJSON.string(packageName)),
        ])
        guard let encoded = GmWire.jsonTLV(json) else { return nil }
        return style + encoded
    }
}

enum GmLevels {
    /// Settings store brightness as 0...100 percent. Firmware brightness is 0...10.
    static func brightness(percent: Int) -> Int {
        let clamped = min(100, max(0, percent))
        return Int((Double(clamped) / 100.0 * 10.0).rounded())
    }

    /// Screen height and optical distance are firmware levels 0...8.
    /// The product describes that optical range as about 1–5 m; the wire value is the level.
    static func optic(_ level: Int) -> Int {
        min(8, max(0, level))
    }

    /// Head-up angle command is an unsigned level. 0...60 is the range this driver sends;
    /// firmware still validates the product's own limit.
    static func angle(_ degrees: Int) -> Int {
        min(60, max(0, degrees))
    }
}

/// Candidate scan filter. Retail advertisement names are not certified here.
/// A hit on the published legacy service UUID is the strong signal; name
/// substrings only cover devices that do not advertise that service.
enum GmScanFilter {
    static let legacyService = "fb349b5f-8000-0080-0010-002020000000"
    /// Nimo's UART service also exposes 0x2021/0x2022. It is not the GM service.
    static let nimoService = "00007033-0000-1000-8000-00805f9b34fb"

    static func matches(name: String?, advertisedServices: [String] = []) -> Bool {
        if advertisedServices.contains(where: { normalize($0) == legacyService }) { return true }
        guard let name else { return false }
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty, !lower.contains("nimo") else { return false }
        if lower.contains("memomind") || lower.contains("memo mind") || lower.contains("xgimi") { return true }
        return lower.hasPrefix("gm-") || lower.hasPrefix("gm_")
    }

    static func isRejectedService(_ uuid: String) -> Bool {
        normalize(uuid) == nimoService
    }

    static func normalize(_ uuid: String) -> String {
        uuid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

struct GmEventIds {
    private var next: UInt8 = 1
    private var pending = Set<UInt8>()

    mutating func allocate() -> UInt8? {
        for _ in 0 ..< 255 {
            let id = next
            next = next == 255 ? 1 : next &+ 1
            if !pending.contains(id) {
                pending.insert(id)
                return id
            }
        }
        return nil
    }

    mutating func release(_ id: UInt8) {
        pending.remove(id)
    }

    var inUse: Int { pending.count }
}

/// Keeps one latest paced display update and does not start another until
/// `interval` has elapsed. MemoMind One refreshes at 30 Hz.
struct GmSendQueue {
    struct Item: Equatable {
        let id: String
        let paced: Bool
        let event: UInt8
        let service: UInt8
        let command: UInt8
        let frames: [Data]
    }

    var interval: TimeInterval = 1.0 / 30.0
    private(set) var queued: [Item] = []
    private var lastPacedStart = Date.distantPast
    private var busy = false

    mutating func enqueue(_ item: Item) {
        if let index = queued.firstIndex(where: { $0.id == item.id }) {
            queued[index] = item
        } else {
            queued.append(item)
        }
    }

    mutating func next(now: Date) -> Item? {
        guard !busy, !queued.isEmpty else { return nil }
        if queued[0].paced, now.timeIntervalSince(lastPacedStart) < interval { return nil }
        let item = queued.removeFirst()
        busy = true
        if item.paced { lastPacedStart = now }
        return item
    }

    mutating func finished() {
        busy = false
    }

    var isBusy: Bool { busy }
    var isEmpty: Bool { queued.isEmpty && !busy }
}

/// One logical GM message on the wire. Multi-frame messages wait for an empty
/// flow-control notification before the next fragment, then a nonempty response
/// after the last fragment. Messages are not interleaved.
struct GmTransfer {
    enum Phase: Equatable { case needsWrite, needsFlow, needsFinal, done, failed }

    let event: UInt8
    let service: UInt8?
    let command: UInt8?
    let frames: [Data]
    private(set) var index = 0
    private(set) var phase: Phase = .needsWrite

    init(event: UInt8, service: UInt8? = nil, command: UInt8? = nil, frames: [Data]) {
        self.event = event
        self.service = service
        self.command = command
        self.frames = frames
    }

    var frameToWrite: Data? {
        guard phase == .needsWrite, index < frames.count else { return nil }
        return frames[index]
    }

    mutating func markWritten() {
        guard phase == .needsWrite, index < frames.count else { return }
        phase = index >= frames.count - 1 ? .needsFinal : .needsFlow
    }

    private func matches(_ message: GmWire.Inbound) -> Bool {
        guard message.event == event else { return false }
        if let service, message.service != service { return false }
        if let command, message.command != command { return false }
        return true
    }

    /// `emptyNotification` is a zero-length GATT notification. `message` is a
    /// reassembled GM response, when one arrived.
    mutating func advance(emptyNotification: Bool, message: GmWire.Inbound?) -> Data? {
        switch phase {
        case .needsFlow:
            if let message, matches(message), !message.body.isEmpty {
                phase = .failed
                return nil
            }
            let credit = emptyNotification || (message.map { matches($0) && $0.body.isEmpty } ?? false)
            guard credit else { return nil }
            index += 1
            phase = .needsWrite
            return frames[index]
        case .needsFinal:
            if emptyNotification { return nil }
            guard let message, matches(message), !message.body.isEmpty else { return nil }
            phase = .done
            return nil
        default:
            return nil
        }
    }
}

/// Notification byte stream. A GATT value is usually one physical frame.
/// Partial values are buffered, values may contain more than one frame, and
/// leading bytes that cannot start a frame are discarded. A zero-length value
/// is flow control and is not fed here.
struct GmReceiver {
    private var buffer = Data()
    private var partial: [GmWire.Frame] = []

    mutating func reset() {
        buffer.removeAll()
        partial.removeAll()
    }

    mutating func ingest(_ chunk: Data) -> [GmWire.Inbound] {
        guard !chunk.isEmpty else { return [] }
        buffer.append(chunk)
        var inbound: [GmWire.Inbound] = []
        while !buffer.isEmpty {
            let head = buffer[buffer.startIndex]
            if head != 0xFA && !(1 ... 239).contains(head) {
                buffer.removeFirst()
                continue
            }
            guard let length = takeFrameLength() else { break }
            let raw = buffer.prefix(length)
            buffer.removeFirst(length)
            guard let frame = GmWire.parseFrame(Data(raw)) else { continue }
            if let message = push(frame) { inbound.append(message) }
        }
        if buffer.count > GmWire.maxLogical { reset() }
        return inbound
    }

    private mutating func takeFrameLength() -> Int? {
        while buffer.count >= GmWire.headerAndChecksum {
            let start = buffer.startIndex
            let head = buffer[start]
            if head != 0xFA && !(1 ... 239).contains(head) {
                buffer.removeFirst()
                continue
            }
            let logical = Int(buffer[buffer.index(start, offsetBy: 1)]) << 16
                | Int(buffer[buffer.index(start, offsetBy: 2)]) << 8
                | Int(buffer[buffer.index(start, offsetBy: 3)])
            guard (GmWire.headerAndChecksum ... GmWire.maxLogical).contains(logical) else {
                buffer.removeFirst()
                continue
            }
            let limit = min(GmWire.maxFrameBytes, logical)
            let upper = min(limit, buffer.count)
            if buffer.count <= limit, GmWire.parseFrame(buffer) != nil { return buffer.count }
            for length in GmWire.headerAndChecksum ... upper {
                let prefix = buffer.prefix(length)
                guard let frame = GmWire.parseFrame(prefix) else { continue }
                let rest = buffer.dropFirst(length)
                if rest.isEmpty || (frame.head == 0xFA && frame.logical == length) { return length }
                let next = rest[rest.startIndex]
                if next == 0xFA || (1 ... 239).contains(next) { return length }
            }
            if buffer.count >= limit {
                buffer.removeFirst()
                continue
            }
            return nil
        }
        return nil
    }

    private mutating func push(_ frame: GmWire.Frame) -> GmWire.Inbound? {
        if frame.head == 0xFA {
            partial = [frame]
        } else if partial.isEmpty || frame.head != UInt8(partial.count)
            || frame.logical != partial[0].logical || frame.event != partial[0].event
            || frame.service != partial[0].service || frame.command != partial[0].command
        {
            partial = []
            return nil
        } else {
            partial.append(frame)
        }
        let got = partial.reduce(0) { $0 + $1.chunk.count }
        let need = partial[0].logical - GmWire.headerAndChecksum
        if got == need {
            let body = partial.reduce(Data()) { $0 + $1.chunk }
            let message = GmWire.Inbound(
                event: partial[0].event, service: partial[0].service, command: partial[0].command, body: body
            )
            partial = []
            return message
        }
        if got > need { partial = [] }
        return nil
    }
}
