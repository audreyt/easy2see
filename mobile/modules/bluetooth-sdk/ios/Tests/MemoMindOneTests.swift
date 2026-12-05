@testable import MentraBluetoothSDK
import XCTest

final class MemoMindOneTests: XCTestCase {
    private let pairA = "11111111-2222-3333-4444-555555555555"
    private let pairB = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"

    // MARK: - Connect target

    func testNamedSelectionReusesOnlyThePeripheralSavedUnderThatName() {
        XCTAssertEqual(MemoMindTarget.cachedUUID(searchID: "MemoMind A", lastUUID: pairA), UUID(uuidString: pairA))
        XCTAssertTrue(MemoMindTarget.reuses(searchID: "MemoMind A", savedName: "MemoMind A", peripheralName: nil))
        XCTAssertTrue(MemoMindTarget.reuses(searchID: "memomind a", savedName: "MemoMind A", peripheralName: nil))
        XCTAssertFalse(
            MemoMindTarget.reuses(searchID: "MemoMind B", savedName: "MemoMind A", peripheralName: "MemoMind B"),
            "the saved name decides, so pair A's cached UUID is not reused for pair B"
        )
        XCTAssertTrue(MemoMindTarget.reuses(searchID: "MemoMind A", savedName: nil, peripheralName: "MemoMind A"))
        XCTAssertFalse(MemoMindTarget.reuses(searchID: "MemoMind B", savedName: nil, peripheralName: "MemoMind A"))
        XCTAssertFalse(MemoMindTarget.reuses(searchID: "MemoMind A", savedName: nil, peripheralName: nil))
    }

    func testNoSearchMeansNoCachedPeripheral() {
        XCTAssertNil(MemoMindTarget.cachedUUID(searchID: "MemoMind A", lastUUID: nil))
        XCTAssertNil(MemoMindTarget.cachedUUID(searchID: "NOT_SET", lastUUID: pairA))
        XCTAssertNil(MemoMindTarget.cachedUUID(searchID: "", lastUUID: pairA))
        XCTAssertFalse(MemoMindTarget.reuses(searchID: "NOT_SET", savedName: "NOT_SET", peripheralName: nil))
    }

    func testExplicitUuidIsUsedAsGiven() {
        XCTAssertEqual(MemoMindTarget.cachedUUID(searchID: pairB, lastUUID: pairA), UUID(uuidString: pairB))
        XCTAssertEqual(MemoMindTarget.cachedUUID(searchID: pairB.lowercased(), lastUUID: nil), UUID(uuidString: pairB))
        XCTAssertTrue(MemoMindTarget.reuses(searchID: pairB, savedName: "MemoMind A", peripheralName: nil))
    }

    func testDiscoverySelectsByNameOrExplicitUuid() {
        XCTAssertTrue(MemoMindTarget.selects(searchID: "MemoMind B", name: "memomind b", identifier: pairB))
        XCTAssertFalse(MemoMindTarget.selects(searchID: "MemoMind B", name: "MemoMind A", identifier: pairA))
        XCTAssertTrue(MemoMindTarget.selects(searchID: pairB.lowercased(), name: "", identifier: pairB))
        XCTAssertFalse(MemoMindTarget.selects(searchID: pairB, name: pairB, identifier: pairA))
        XCTAssertFalse(MemoMindTarget.selects(searchID: "NOT_SET", name: "NOT_SET", identifier: pairA))
        XCTAssertFalse(MemoMindTarget.selects(searchID: "", name: "", identifier: pairA))
    }

    func testConnectRequestForTheCurrentPeripheral() {
        XCTAssertEqual(MemoMindTarget.connectRequest(onTarget: true, awaitingReturn: false), .keepLink)
        XCTAssertEqual(
            MemoMindTarget.connectRequest(onTarget: true, awaitingReturn: true), .watchPendingConnect,
            "a user connect while waiting for the glasses to return becomes a watched attempt"
        )
        XCTAssertEqual(MemoMindTarget.connectRequest(onTarget: false, awaitingReturn: false), .startOver)
        XCTAssertEqual(MemoMindTarget.connectRequest(onTarget: false, awaitingReturn: true), .startOver)
    }

    // MARK: - HUD content

    func testHudTextIsWrittenOncePerRevision() {
        var hud = GmHudRevision()
        hud.changed()
        XCTAssertTrue(hud.needsWrite)
        hud.wrote()
        XCTAssertFalse(hud.needsWrite, "an acknowledgement must not rewrite the same content")
        hud.changed()
        XCTAssertTrue(hud.needsWrite)
        hud.wrote()
        XCTAssertFalse(hud.needsWrite)
    }

    func testReopeningTheHudReplaysTheLatestContent() {
        var hud = GmHudRevision()
        hud.changed()
        hud.wrote()
        hud.reset()
        XCTAssertTrue(hud.needsWrite)
        hud.wrote()
        XCTAssertFalse(hud.needsWrite)
    }

    func testUnansweredHudRebuildsTheLinkOnceThenAbandonsTheContent() {
        var hud = GmHudRevision()
        hud.changed()
        XCTAssertTrue(hud.unanswered(), "the first miss rebuilds the link")
        hud.reset() // link torn down; a bring-up heartbeat does not refill the budget
        XCTAssertFalse(hud.isAbandoned)
        XCTAssertFalse(hud.unanswered(), "the replayed miss does not reconnect again")
        XCTAssertTrue(hud.isAbandoned)
        hud.reset()
        XCTAssertTrue(hud.isAbandoned, "abandoned content is not replayed after another reconnect")

        hud.changed()
        XCTAssertFalse(hud.isAbandoned, "new content is tried")
        XCTAssertFalse(hud.unanswered(), "but a miss still does not reconnect without an answer")
        XCTAssertTrue(hud.isAbandoned)

        hud.changed()
        hud.answered()
        XCTAssertTrue(hud.unanswered(), "an answered HUD command refills the budget")
        XCTAssertFalse(hud.isAbandoned)
    }

    // MARK: - Link policy

    func testFramesFitOneAttPdu() {
        XCTAssertEqual(MemoMindLinkPolicy.frameBytes(withoutResponseLimit: 0), 20)
        XCTAssertEqual(MemoMindLinkPolicy.frameBytes(withoutResponseLimit: 20), 20)
        XCTAssertEqual(MemoMindLinkPolicy.frameBytes(withoutResponseLimit: 182), 182)
        XCTAssertEqual(MemoMindLinkPolicy.frameBytes(withoutResponseLimit: 524), 512)
    }

    func testWriteTypeFollowsCharacteristicProperties() {
        XCTAssertTrue(MemoMindLinkPolicy.writesWithResponse(write: true, writeWithoutResponse: true))
        XCTAssertTrue(MemoMindLinkPolicy.writesWithResponse(write: true, writeWithoutResponse: false))
        XCTAssertFalse(MemoMindLinkPolicy.writesWithResponse(write: false, writeWithoutResponse: true))
        XCTAssertTrue(MemoMindLinkPolicy.writesWithResponse(write: false, writeWithoutResponse: false))
    }

    func testOnlyStatefulCommandsRebuildTheLinkOnTimeout() {
        func recovers(_ service: UInt8, _ command: UInt8, frames: Int = 1, bringUp: Bool = false) -> Bool {
            MemoMindLinkPolicy.recoversOnTimeout(service: service, command: command, frameCount: frames, bringUp: bringUp)
        }
        XCTAssertTrue(recovers(GmCommands.teleprompter, 0x05), "HUD text")
        XCTAssertTrue(recovers(GmCommands.teleprompter, 0x01), "HUD open")
        XCTAssertTrue(recovers(GmCommands.translation, 0x04), "translation text")
        XCTAssertTrue(recovers(GmCommands.webBridge, GmCommands.webBridgeMessage))
        XCTAssertTrue(recovers(GmCommands.notification, 0x01, frames: 3), "partial multi-frame transaction")
        XCTAssertTrue(recovers(GmCommands.system, GmCommands.heartbeat), "keepalive")

        XCTAssertFalse(recovers(GmCommands.system, GmCommands.deviceStatus), "30 s status poll")
        XCTAssertFalse(recovers(GmCommands.system, GmCommands.deviceInfo))
        XCTAssertFalse(recovers(GmCommands.system, GmCommands.brightness))
        XCTAssertFalse(recovers(GmCommands.system, GmCommands.autoBrightness))
        XCTAssertFalse(recovers(GmCommands.system, GmCommands.headUpAngle))
        XCTAssertFalse(recovers(GmCommands.notification, 0x01))
        XCTAssertFalse(recovers(GmCommands.system, GmCommands.heartbeat, bringUp: true), "bring-up handles its own")
    }
}
