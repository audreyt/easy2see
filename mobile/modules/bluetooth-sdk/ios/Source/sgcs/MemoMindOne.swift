import CoreBluetooth
import CoreGraphics
import Foundation
import ImageIO

/// MemoMind One over the public GM BLE protocol.
///
/// Captions and the teleprompter use the native teleprompter and translation
/// services, which run on stock firmware. Web Bridge bitmap draws are encoded
/// but only presented while a plugin is running, so they are not the caption
/// path. The glasses microphone stream and HOGP ring input are not opened.
/// Speech stays on the iPhone microphone (`hasMic` stays false).
@MainActor
class MemoMindOne: NSObject, SGCManager {
    var type: String = DeviceTypes.MEMOMIND_ONE
    /// The hardware has a microphone. This milestone does not open its BLE
    /// stream, so the phone microphone remains the capture source.
    let hasMic = false
    let showBrightnessConfirmation = false
    let showConnectionConfirmation = false
    let sceneHandoffRequiresClear = false

    private enum BLE {
        static let legacyService = CBUUID(string: "FB349B5F-8000-0080-0010-002020000000")
        static let write = CBUUID(string: "00002021-0000-1000-8000-00805F9B34FB")
        static let notify = CBUUID(string: "00002022-0000-1000-8000-00805F9B34FB")
        static let legacyWrite = CBUUID(string: "00002001-0000-1000-8000-00805F9B34FB")
        static let legacyNotify = CBUUID(string: "00002002-0000-1000-8000-00805F9B34FB")
        static let nimoService = CBUUID(string: "00007033-0000-1000-8000-00805F9B34FB")
    }

    private enum Hud {
        case idle
        case teleprompter
        case translation
    }

    private struct Job {
        let id: String
        let paced: Bool
        let bringUp: Bool
        let required: Bool
        let event: UInt8
        let service: UInt8
        let command: UInt8
        let body: Data
        let frames: [Data]
        var retried = false
    }

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var notifyReady = false
    private var commandsLive = false
    private var heartbeatOK = false
    private var bringUpLeft = 0
    private var userDisconnect = false
    private var recovering = false
    private var reconnects = 0
    private var scanWanted = false
    private var searchID = "NOT_SET"
    private var hud = Hud.idle
    private var hudOpening = false
    private var latestLines: [String]?
    private var latestPair: (String, String)?
    private var stashedBrightness: (Int, Bool)?
    private var usingLegacyCharacteristics = false
    private var pendingServices = 0
    private var foundWrite: CBCharacteristic?
    private var foundNotify: CBCharacteristic?
    private var foundLegacyWrite: CBCharacteristic?
    private var foundLegacyNotify: CBCharacteristic?

    private var events = GmEventIds()
    private var queue = GmSendQueue()
    private var receiver = GmReceiver()
    private var active: Job?
    private var transfer: GmTransfer?
    private var fragmentTimeout: DispatchWorkItem?
    private var stallWatchdog: DispatchWorkItem?
    private var paceTimer: DispatchWorkItem?
    private var batteryTimer: DispatchWorkItem?
    private var seenDevices = Set<String>()

    private var lastDeviceUUID: String? {
        get { UserDefaults.standard.string(forKey: "memomind_one_uuid") }
        set { UserDefaults.standard.set(newValue, forKey: "memomind_one_uuid") }
    }

    // MARK: - Connection

    func findCompatibleDevices() {
        Bridge.log("MemoMind: findCompatibleDevices()")
        searchID = "NOT_SET"
        seenDevices.removeAll()
        userDisconnect = false
        scanWanted = true
        DeviceStore.shared.apply("glasses", "connectionState", ConnTypes.SCANNING)
        startRadio()
    }

    func connectById(_ id: String) {
        Bridge.log("MemoMind: connectById(\(id))")
        searchID = id
        userDisconnect = false
        recovering = false
        reconnects = 0
        scanWanted = true
        DeviceStore.shared.apply("glasses", "connectionState", ConnTypes.CONNECTING)
        startRadio()
    }

    func stopScan() {
        scanWanted = false
        central?.stopScan()
    }

    func disconnect() {
        Bridge.log("MemoMind: disconnect()")
        userDisconnect = true
        scanWanted = false
        tearDownLink()
        publishDisconnected()
    }

    func forget() {
        Bridge.log("MemoMind: forget()")
        lastDeviceUUID = nil
        disconnect()
        searchID = "NOT_SET"
    }

    func cleanup() {
        disconnect()
    }

    func getConnectedBluetoothName() -> String? {
        peripheral?.name
    }

    func ping() {
        enqueue(id: "heartbeat", service: GmCommands.system, command: GmCommands.heartbeat, body: Data(), paced: false)
    }

    func dbg1() {}
    func dbg2() {}
    func connectController() {}
    func disconnectController() {}

    // MARK: - Audio

    func setMicEnabled(_ enabled: Bool) {
        Bridge.log("MemoMind: setMicEnabled(\(enabled)) deferred; iPhone microphone stays the capture source")
    }

    func sortMicRanking(list: [String]) -> [String] {
        list
    }

    func sendJson(_: [String: Any], wakeUp _: Bool, requireAck _: Bool) {
        Bridge.log("MemoMind: sendJson is not a GM display command")
    }

    // MARK: - Unsupported hardware

    func uploadPhoto(_: PhotoRequest) {
        Bridge.log("MemoMind: no camera")
    }

    func startStream(_: [String: Any]) {}
    func stopStream() {}
    func startVideoRecording(requestId _: String, save _: Bool, sound _: Bool) {}
    func stopVideoRecording(requestId _: String) {}
    func sendButtonPhotoSettings() {}
    func sendButtonVideoRecordingSettings() {}
    func sendButtonMaxRecordingTime() {}
    func sendCameraFovSetting() {}
    func requestWifiScan(scanId _: String?) {}
    func sendWifiCredentials(_: String, _: String) {}
    func forgetWifiNetwork(_: String) {}
    func sendHotspotState(_: Bool) {}
    func sendUserEmailToGlasses(_: String) {}
    func sendOtaStart(otaVersionUrl _: String?) {
        Bridge.log("MemoMind: OTA is not available on the public GM link")
    }

    func sendOtaQueryStatus() {}
    func queryGalleryStatus() {}
    func sendGalleryMode() {}
    func sendIncidentId(_: String, apiBaseUrl _: String?) {}
    func setSilentMode(_: Bool) {}
    func exit() {}
    func sendShutdown() {}
    func sendReboot() {}
    func sendRgbLedControl(
        requestId _: String, packageName _: String?, action _: String, color _: String?, onDurationMs _: Int,
        offDurationMs _: Int, count _: Int
    ) {}
    func showDashboard() {}

    func requestVersionInfo() {
        enqueue(id: "device-info", service: GmCommands.system, command: GmCommands.deviceInfo, body: Data(), paced: false)
    }

    // MARK: - Display

    func setBrightness(_ level: Int, autoMode: Bool) {
        Bridge.log("MemoMind: setBrightness(\(level), auto=\(autoMode))")
        guard commandsLive else {
            stashedBrightness = (level, autoMode)
            return
        }
        enqueue(
            id: "auto-brightness", service: GmCommands.system, command: GmCommands.autoBrightness,
            body: GmCommands.autoBrightness(autoMode) ?? Data(), paced: false
        )
        guard !autoMode else { return }
        enqueue(
            id: "brightness", service: GmCommands.system, command: GmCommands.brightness,
            body: GmCommands.brightness(GmLevels.brightness(percent: level)) ?? Data(), paced: false
        )
    }

    func setDashboardPosition(_ height: Int, _ depth: Int) {
        let heightLevel = GmLevels.optic(height)
        let depthLevel = GmLevels.optic(depth)
        Bridge.log("MemoMind: height \(heightLevel) optical distance \(depthLevel)")
        guard commandsLive else { return }
        enqueue(
            id: "height", service: GmCommands.system, command: GmCommands.screenHeight,
            body: GmCommands.screenHeight(heightLevel) ?? Data(), paced: false
        )
        enqueue(
            id: "depth", service: GmCommands.system, command: GmCommands.opticalDistance,
            body: GmCommands.opticalDistance(depthLevel) ?? Data(), paced: false
        )
    }

    func setHeadUpAngle(_ angle: Int) {
        let level = GmLevels.angle(angle)
        Bridge.log("MemoMind: head-up angle \(level)")
        guard commandsLive else { return }
        enqueue(
            id: "angle", service: GmCommands.system, command: GmCommands.headUpAngle,
            body: GmCommands.headUpAngle(level) ?? Data(), paced: false
        )
    }

    func getBatteryStatus() {
        enqueue(id: "status", service: GmCommands.system, command: GmCommands.deviceStatus, body: Data(), paced: false)
    }

    func sendText(_ text: String) async {
        await sendTextWall(text)
    }

    func sendTextWall(_ text: String) async {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        latestPair = nil
        latestLines = lines.allSatisfy(\.isEmpty) ? nil : lines
        guard commandsLive else { return }
        driveHud()
    }

    func sendDoubleTextWall(_ top: String, _ bottom: String) async {
        if top.isEmpty || bottom.isEmpty {
            await sendTextWall(top.isEmpty ? bottom : top)
            return
        }
        latestLines = nil
        latestPair = (top, bottom)
        guard commandsLive else { return }
        driveHud()
    }

    func sendPositionedText(
        _ text: String, x _: Int32, y _: Int32, width _: Int32, height _: Int32, borderWidth _: Int32,
        borderRadius _: Int32
    ) async {
        await sendTextWall(text)
    }

    func drawLayoutText(
        _ text: String, x _: Int32, y _: Int32, width _: Int32, height _: Int32, borderWidth _: Int32,
        borderRadius _: Int32, elementId _: String, layoutId _: String?
    ) async {
        await sendTextWall(text)
    }

    func drawLayoutRichText(
        _ text: String, spokenChars _: Int, upcoming: String, secondary: String, layout: String?,
        dimLevel _: Int?, fontSize _: Int?, x _: Int32, y _: Int32, width _: Int32, height _: Int32,
        elementId _: String, layoutId _: String?, forceDirty _: Bool
    ) async -> Bool {
        if layout == "split_bilingual", !text.isEmpty, !secondary.isEmpty {
            await sendDoubleTextWall(text, secondary)
        } else {
            let combined = [text, upcoming, secondary].filter { !$0.isEmpty }.joined(separator: "\n")
            await sendTextWall(combined)
        }
        return true
    }

    func displayBitmap(base64ImageData: String, x: Int32?, y: Int32?, width _: Int32?, height _: Int32?) async -> Bool {
        guard let image = GmBitmap.decode(base64ImageData) else {
            Bridge.log("MemoMind: bitmap could not be decoded")
            return false
        }
        guard let body = GmWire.webBridgeBitmap(x: Int(x ?? 0), y: Int(y ?? 0), width: image.width, height: image.height, samples: image.samples)
        else { return false }
        Bridge.log("MemoMind: queued GRAY_4 \(image.width)x\(image.height); stock firmware shows it only while a Web Bridge plugin is running")
        guard commandsLive else { return false }
        enqueue(id: "bitmap", service: GmCommands.webBridge, command: GmCommands.webBridgeMessage, body: body, paced: true)
        return true
    }

    func clearDisplay() {
        latestLines = nil
        latestPair = nil
        guard commandsLive, hud != .idle, !hudOpening else { return }
        stopHud()
    }

    func sendPhoneNotification(_ notification: [String: Any]) throws {
        let title = stringValue(notification, "title") ?? ""
        let body = stringValue(notification, "body") ?? stringValue(notification, "text") ?? ""
        let app = stringValue(notification, "appName") ?? stringValue(notification, "app") ?? "Easy2See"
        let packageName = stringValue(notification, "packageName") ?? "app.easy2see"
        let timestampMs = intValue(notification["timestampMs"]) ?? intValue(notification["timestamp"]) ?? 0
        let seconds = timestampMs > 10_000_000_000 ? timestampMs / 1000 : timestampMs
        let id = intValue(notification["id"]) ?? stableId(title + body)
        guard let payload = GmCommands.notification(
            id: id, app: app, title: title, body: body, timestampSeconds: seconds, packageName: packageName
        ) else { return }
        enqueue(id: "notify-\(id)", service: GmCommands.notification, command: 0x01, body: payload, paced: false)
    }

    // MARK: - HUD session

    private func driveHud() {
        guard commandsLive, active == nil else { return }
        if latestPair == nil, latestLines == nil {
            guard hud != .idle, !hudOpening else { return }
            stopHud()
            return
        }
        if latestPair != nil {
            switch hud {
            case .translation:
                sendTranslationText()
            case .teleprompter:
                guard !hudOpening else { return }
                stopHud()
            case .idle:
                guard !hudOpening else { return }
                hudOpening = true
                enqueue(
                    id: "tr-start", service: GmCommands.translation, command: 0x01,
                    body: GmCommands.translationStart() ?? Data(), paced: false, opens: .translation
                )
            }
            return
        }
        switch hud {
        case .teleprompter:
            sendTeleprompterText()
        case .translation:
            guard !hudOpening else { return }
            stopHud()
        case .idle:
            guard !hudOpening else { return }
            hudOpening = true
            enqueue(
                id: "tp-start", service: GmCommands.teleprompter, command: 0x01,
                body: GmCommands.teleprompterStart() ?? Data(), paced: false, opens: .teleprompter
            )
        }
    }

    private func stopHud() {
        hudOpening = true
        let service: UInt8 = hud == .teleprompter ? GmCommands.teleprompter : GmCommands.translation
        enqueue(id: "hud-stop", service: service, command: 0x02, body: Data(), paced: false, kindStop: true)
    }

    private func sendTeleprompterText() {
        guard let lines = latestLines, let body = GmCommands.teleprompterText(lines) else { return }
        enqueue(id: "hud-text", service: GmCommands.teleprompter, command: 0x05, body: body, paced: true)
    }

    private func sendTranslationText() {
        guard let pair = latestPair,
              let body = GmCommands.translationFinal(translated: pair.0, source: pair.1)
        else { return }
        enqueue(id: "hud-text", service: GmCommands.translation, command: 0x04, body: body, paced: true)
    }

    // MARK: - GM queue

    private func enqueue(
        id: String, service: UInt8, command: UInt8, body: Data, paced: Bool, bringUp: Bool = false,
        required: Bool = false, opens: Hud? = nil, kindStop: Bool = false
    ) {
        guard let event = events.allocate(),
              let frames = GmWire.frames(event: event, service: service, command: command, body: body, frameBytes: writeLimit)
        else {
            Bridge.log("MemoMind: could not frame \(id)")
            return
        }
        if let old = pendingMeta.first(where: { $0.value.job.id == id && $0.key != event }) {
            events.release(old.key)
            pendingMeta.removeValue(forKey: old.key)
        }
        if bringUp { bringUpLeft += 1 }
        let job = Job(
            id: id, paced: paced, bringUp: bringUp, required: required, event: event, service: service,
            command: command, body: body, frames: frames
        )
        pendingMeta[event] = JobMeta(job: job, opens: opens, kindStop: kindStop)
        queue.enqueue(
            GmSendQueue.Item(id: id, paced: paced, event: event, service: service, command: command, frames: frames)
        )
        pump()
    }

    private struct JobMeta {
        var job: Job
        var opens: Hud?
        var kindStop: Bool
    }

    private var pendingMeta: [UInt8: JobMeta] = [:]

    private var writeLimit: Int {
        let negotiated = peripheral?.maximumWriteValueLength(for: .withResponse) ?? 0
        if negotiated < GmWire.minFrameBytes { return 20 }
        return min(GmWire.maxFrameBytes, negotiated)
    }

    private func pump() {
        guard notifyReady, active == nil else { return }
        guard let item = queue.next(now: Date()) else {
            schedulePace()
            considerReady()
            return
        }
        guard let meta = pendingMeta.removeValue(forKey: item.event) else {
            queue.finished()
            pump()
            return
        }
        active = meta.job
        transfer = GmTransfer(event: item.event, frames: item.frames)
        activeOpens = meta.opens
        activeStop = meta.kindStop
        writeActiveFrame()
    }

    private var activeOpens: Hud?
    private var activeStop = false

    private func writeActiveFrame() {
        guard var transfer, let frame = transfer.frameToWrite, let peripheral, let writeChar else { return }
        let limit = peripheral.maximumWriteValueLength(for: .withResponse)
        if limit >= GmWire.minFrameBytes, frame.count > limit {
            Bridge.log("MemoMind: frame \(frame.count) exceeds write limit \(limit)")
            finishActive(success: false)
            return
        }
        peripheral.writeValue(frame, for: writeChar, type: .withResponse)
        transfer.markWritten()
        self.transfer = transfer
        armFragmentTimeout()
    }

    private func armFragmentTimeout() {
        fragmentTimeout?.cancel()
        let event = active?.event
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.active?.event == event else { return }
            Bridge.log("MemoMind: no GM reply for event \(event ?? 0); a missing reply does not mean the command did not run")
            self.finishActive(success: false)
        }
        fragmentTimeout = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: item)
    }

    private func onCredit(empty: Bool, message: GmWire.Inbound?) {
        guard var transfer else { return }
        if let next = transfer.advance(emptyNotification: empty, message: message) {
            self.transfer = transfer
            guard let peripheral, let writeChar else { return }
            peripheral.writeValue(next, for: writeChar, type: .withResponse)
            transfer.markWritten()
            self.transfer = transfer
            armFragmentTimeout()
            return
        }
        self.transfer = transfer
        if transfer.phase == .done {
            let failed = message?.status != nil && message?.status != GmWire.statusSuccess
            if message?.status == GmWire.statusRetry, active?.retried == false {
                retryActive()
                return
            }
            finishActive(success: !failed)
        } else if transfer.phase == .failed {
            finishActive(success: false)
        }
    }

    private func retryActive() {
        guard var job = active else { return }
        fragmentTimeout?.cancel()
        events.release(job.event)
        guard let event = events.allocate(),
              let frames = GmWire.frames(
                event: event, service: job.service, command: job.command, body: job.body, frameBytes: writeLimit
              )
        else {
            finishActive(success: false)
            return
        }
        job = Job(
            id: job.id, paced: job.paced, bringUp: job.bringUp, required: job.required, event: event,
            service: job.service, command: job.command, body: job.body, frames: frames, retried: true
        )
        active = job
        transfer = GmTransfer(event: event, frames: frames)
        writeActiveFrame()
    }

    private func finishActive(success: Bool) {
        fragmentTimeout?.cancel()
        let job = active
        let opens = activeOpens
        let stopped = activeStop
        if let event = job?.event { events.release(event) }
        active = nil
        transfer = nil
        activeOpens = nil
        activeStop = false
        queue.finished()
        if job?.bringUp == true { bringUpLeft = max(0, bringUpLeft - 1) }
        if job?.required == true {
            heartbeatOK = success
            if !success {
                recoverStall()
                return
            }
            reconnects = 0
            stallWatchdog?.cancel()
        }
        if stopped {
            hud = .idle
            hudOpening = false
        } else if success, let opens {
            hud = opens
            hudOpening = false
        } else if !success, opens != nil {
            hudOpening = false
        }
        considerReady()
        driveHud()
        pump()
    }

    private func considerReady() {
        guard !commandsLive, heartbeatOK, bringUpLeft == 0, active == nil else { return }
        commandsLive = true
        Bridge.log("MemoMind: GM link ready\(usingLegacyCharacteristics ? " (legacy 0x2001/0x2002)" : "")")
        if let stashed = stashedBrightness {
            stashedBrightness = nil
            setBrightness(stashed.0, autoMode: stashed.1)
        } else {
            let level = intValue(DeviceStore.shared.get("bluetooth", "brightness")) ?? 50
            let auto = DeviceStore.shared.get("bluetooth", "auto_brightness") as? Bool ?? true
            setBrightness(level, autoMode: auto)
        }
        DeviceStore.shared.apply("glasses", "connected", true)
        DeviceStore.shared.apply("glasses", "connectionState", ConnTypes.CONNECTED)
        DeviceStore.shared.apply("glasses", "fullyBooted", true)
        driveHud()
        scheduleBatteryPoll()
    }

    // MARK: - Responses

    private func handleInbound(_ message: GmWire.Inbound) {
        if active?.event == message.event {
            onCredit(empty: false, message: message)
        }
        guard active?.event != message.event else {
            applyPayload(message)
            return
        }
        if message.service == GmCommands.translation, message.command == 0x16 {
            Bridge.log("MemoMind: translation pause/resume")
            return
        }
        if message.service == GmCommands.teleprompter, message.command == 0x03 {
            Bridge.log("MemoMind: teleprompter page request")
            return
        }
        applyPayload(message)
    }

    private func applyPayload(_ message: GmWire.Inbound) {
        guard let text = message.text, let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }
        if let level = intValue(object["bat"]) ?? intValue(object["battery"]) {
            let charging = (object["charging"] as? Bool) ?? (intValue(object["charging"]) == 1)
            DeviceStore.shared.apply("glasses", "batteryLevel", level)
            DeviceStore.shared.apply("glasses", "charging", charging)
            Bridge.sendBatteryStatus(level: level, charging: charging)
        }
        if let wear = object["wear_det"] {
            Bridge.log("MemoMind: wear \(wear)")
        }
        let version = stringValue(object, "fw", "firmware", "version", "ver")
        if let version, !version.isEmpty {
            DeviceStore.shared.apply("glasses", "firmwareVersion", version)
        }
        if let gesture = stringValue(object, "gesture", "button", "key") {
            Bridge.sendTouchEvent(
                deviceModel: DeviceTypes.MEMOMIND_ONE, gestureName: gesture,
                timestamp: Int64(Date().timeIntervalSince1970 * 1000)
            )
        }
    }

    // MARK: - Radio

    private func startRadio() {
        if central == nil {
            central = CBCentralManager(
                delegate: self, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: false]
            )
            return
        }
        guard central?.state == .poweredOn else { return }
        if searchID != "NOT_SET", connectSaved() { return }
        central?.scanForPeripherals(
            withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    @discardableResult
    private func connectSaved() -> Bool {
        let uuidString = UUID(uuidString: searchID) != nil ? searchID : lastDeviceUUID
        guard let uuidString, let uuid = UUID(uuidString: uuidString),
              let known = central?.retrievePeripherals(withIdentifiers: [uuid]).first
        else {
            if scanWanted {
                central?.scanForPeripherals(
                    withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
                )
            }
            return false
        }
        connect(known)
        return true
    }

    private func connect(_ peripheral: CBPeripheral) {
        stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        lastDeviceUUID = peripheral.identifier.uuidString
        armStallWatchdog()
        central?.connect(peripheral, options: nil)
    }

    private func armStallWatchdog() {
        stallWatchdog?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.heartbeatOK else { return }
            Bridge.log("MemoMind: bring-up stalled before a heartbeat reply")
            self.recoverStall()
        }
        stallWatchdog = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: item)
    }

    private func recoverStall() {
        guard !userDisconnect, !recovering else { return }
        reconnects += 1
        guard reconnects <= 3 else {
            Bridge.log("MemoMind: stopped retrying after a stalled reconnect")
            userDisconnect = true
            tearDownLink()
            publishDisconnected()
            return
        }
        recovering = true
        let delay = pow(2.0, Double(reconnects - 1))
        Bridge.log("MemoMind: retry \(reconnects) in \(Int(delay))s")
        tearDownLink()
        DeviceStore.shared.apply("glasses", "connectionState", ConnTypes.CONNECTING)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.userDisconnect else { return }
            self.recovering = false
            self.scanWanted = true
            self.startRadio()
        }
    }

    private func tearDownLink() {
        fragmentTimeout?.cancel()
        stallWatchdog?.cancel()
        paceTimer?.cancel()
        batteryTimer?.cancel()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        central?.stopScan()
        peripheral = nil
        writeChar = nil
        notifyChar = nil
        foundWrite = nil
        foundNotify = nil
        foundLegacyWrite = nil
        foundLegacyNotify = nil
        pendingServices = 0
        notifyReady = false
        commandsLive = false
        heartbeatOK = false
        bringUpLeft = 0
        hud = .idle
        hudOpening = false
        receiver.reset()
        queue = GmSendQueue()
        events = GmEventIds()
        pendingMeta.removeAll()
        active = nil
        transfer = nil
        let wasReady = fullyBooted
        if wasReady {
            DeviceStore.shared.apply("glasses", "fullyBooted", false)
        }
        DeviceStore.shared.apply("glasses", "connected", false)
    }

    private func publishDisconnected() {
        DeviceStore.shared.apply("glasses", "connected", false)
        DeviceStore.shared.apply("glasses", "fullyBooted", false)
        DeviceStore.shared.apply("glasses", "connectionState", ConnTypes.DISCONNECTED)
    }

    private func beginSession() {
        notifyReady = true
        receiver.reset()
        enqueue(
            id: "bringup-heartbeat", service: GmCommands.system, command: GmCommands.heartbeat, body: Data(),
            paced: false, bringUp: true, required: true
        )
        enqueue(
            id: "bringup-info", service: GmCommands.system, command: GmCommands.deviceInfo, body: Data(),
            paced: false, bringUp: true
        )
        enqueue(
            id: "bringup-status", service: GmCommands.system, command: GmCommands.deviceStatus, body: Data(),
            paced: false, bringUp: true
        )
    }

    private func schedulePace() {
        guard active == nil, !queue.isEmpty else { return }
        paceTimer?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.pump() }
        paceTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + queue.interval, execute: item)
    }

    private func scheduleBatteryPoll() {
        batteryTimer?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.commandsLive else { return }
            self.getBatteryStatus()
            self.ping()
            self.scheduleBatteryPoll()
        }
        batteryTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: item)
    }

    private func stableId(_ text: String) -> Int {
        var hash = 0
        for byte in text.utf8 {
            hash = (hash &* 33) &+ Int(byte)
        }
        return hash & 0x7FFFFFFF
    }
}

private enum GmBitmap {
    static func decode(_ base64: String) -> (width: Int, height: Int, samples: [UInt8])? {
        let cleaned = base64.replacingOccurrences(of: "\n", with: "")
        guard let data = Data(base64Encoded: cleaned),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        let scale = min(1, min(640.0 / Double(image.width), 350.0 / Double(image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        var samples = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(
                data: &samples, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
              )
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (width, height, samples)
    }
}

extension MemoMindOne: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let powered = central.state == .poweredOn
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            Bridge.log("MemoMind: Bluetooth state \(central.state.rawValue)")
            if powered, self.scanWanted { self.startRadio() }
        }
    }

    nonisolated func centralManager(
        _: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber
    ) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        let services = [CBAdvertisementDataServiceUUIDsKey, CBAdvertisementDataOverflowServiceUUIDsKey].flatMap {
            key -> [String] in
            (advertisementData[key] as? [CBUUID])?.map(\.uuidString) ?? []
        }
        let rssiValue = rssi.intValue
        DispatchQueue.main.async { [weak self] in
            self?.onDiscovered(peripheral, name: name, services: services, rssi: rssiValue)
        }
    }

    nonisolated func centralManager(_: CBCentralManager, didConnect peripheral: CBPeripheral) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.peripheral?.identifier == peripheral.identifier else { return }
            Bridge.log("MemoMind: GATT connected to \(peripheral.name ?? peripheral.identifier.uuidString)")
            peripheral.delegate = self
            peripheral.discoverServices(nil)
        }
    }

    nonisolated func centralManager(_: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        DispatchQueue.main.async { [weak self] in
            Bridge.log("MemoMind: connect failed \(error?.localizedDescription ?? "unknown")")
            guard let self, self.peripheral?.identifier == peripheral.identifier else { return }
            self.recoverStall()
        }
    }

    nonisolated func centralManager(_: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            Bridge.log("MemoMind: disconnected \(error?.localizedDescription ?? "clean")")
            guard self.peripheral?.identifier == peripheral.identifier || self.peripheral == nil else { return }
            let unexpected = !self.userDisconnect && !self.recovering && self.heartbeatOK
            self.tearDownLink()
            if unexpected {
                self.scanWanted = true
                self.recoverStall()
            } else if self.userDisconnect {
                self.publishDisconnected()
            }
        }
    }
}

extension MemoMindOne: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.peripheral?.identifier == peripheral.identifier else { return }
            if let error {
                Bridge.log("MemoMind: service discovery failed \(error.localizedDescription)")
                self.recoverStall()
                return
            }
            let services = (peripheral.services ?? []).filter { $0.uuid != BLE.nimoService }
            guard !services.isEmpty else {
                Bridge.log("MemoMind: no GM service after discovery")
                self.recoverStall()
                return
            }
            self.pendingServices = services.count
            for service in services {
                peripheral.discoverCharacteristics(nil, for: service)
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?
    ) {
        let chars = service.characteristics ?? []
        let uuids = chars.map(\.uuid)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.peripheral?.identifier == peripheral.identifier else { return }
            self.pendingServices = max(0, self.pendingServices - 1)
            if error == nil, !GmScanFilter.isRejectedService(service.uuid.uuidString) {
                if uuids.contains(BLE.write) { self.foundWrite = chars.first { $0.uuid == BLE.write } }
                if uuids.contains(BLE.notify) { self.foundNotify = chars.first { $0.uuid == BLE.notify } }
                if uuids.contains(BLE.legacyWrite) { self.foundLegacyWrite = chars.first { $0.uuid == BLE.legacyWrite } }
                if uuids.contains(BLE.legacyNotify) {
                    self.foundLegacyNotify = chars.first { $0.uuid == BLE.legacyNotify }
                }
            }
            guard self.pendingServices == 0, self.writeChar == nil else { return }
            let modern = self.foundWrite.flatMap { write in self.foundNotify.map { (write, $0) } }
            let legacy = self.foundLegacyWrite.flatMap { write in self.foundLegacyNotify.map { (write, $0) } }
            guard let (write, notify) = modern ?? legacy else {
                Bridge.log("MemoMind: GM write/notify characteristics were not discovered")
                self.recoverStall()
                return
            }
            self.usingLegacyCharacteristics = modern == nil
            self.writeChar = write
            self.notifyChar = notify
            Bridge.log("MemoMind: subscribed notify \(notify.uuid.uuidString) before any write")
            peripheral.setNotifyValue(true, for: notify)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.notifyChar?.uuid == characteristic.uuid else { return }
            if let error {
                Bridge.log("MemoMind: notify failed \(error.localizedDescription)")
                self.recoverStall()
                return
            }
            guard characteristic.isNotifying, !self.notifyReady else { return }
            self.beginSession()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let value = characteristic.value ?? Data()
        DispatchQueue.main.async { [weak self] in
            guard let self, error == nil, self.notifyChar?.uuid == characteristic.uuid else { return }
            if value.isEmpty {
                self.onCredit(empty: true, message: nil)
                return
            }
            for message in self.receiver.ingest(value) {
                self.handleInbound(message)
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.writeChar?.uuid == characteristic.uuid else { return }
            if let error {
                Bridge.log("MemoMind: write failed \(error.localizedDescription)")
                self.finishActive(success: false)
            }
        }
    }
}

extension MemoMindOne {
    fileprivate func onDiscovered(_ peripheral: CBPeripheral, name: String?, services: [String], rssi: Int) {
        let displayName = name ?? peripheral.name ?? ""
        let selected = searchID != "NOT_SET" && displayName.caseInsensitiveCompare(searchID) == .orderedSame
        guard GmScanFilter.matches(name: displayName, advertisedServices: services) || selected else { return }
        guard !displayName.isEmpty else { return }
        if seenDevices.insert(displayName).inserted {
            Bridge.log("MemoMind: found \(displayName)")
            Bridge.sendDiscoveredDevice(DeviceTypes.MEMOMIND_ONE, displayName, deviceAddress: peripheral.identifier.uuidString, rssi: rssi)
        }
        guard selected, self.peripheral == nil else { return }
        Bridge.log("MemoMind: connecting to \(displayName)")
        connect(peripheral)
    }
}
