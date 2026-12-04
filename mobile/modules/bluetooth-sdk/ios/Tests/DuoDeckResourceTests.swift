import Foundation
@testable import MentraBluetoothSDK
import XCTest

final class DuoDeckResourceTests: XCTestCase {
    private var root: URL!
    private var ui: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        ui = root.appendingPathComponent("bundle/ui", isDirectory: true)
        try FileManager.default.createDirectory(at: ui, withIntermediateDirectories: true)
        try Data("<html>synthetic deck</html>".utf8).write(to: ui.appendingPathComponent("deck.html"))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testPackagedHTMLUsesCanonicalSiblingReadScope() throws {
        let file = ui.appendingPathComponent("deck.html")
        let result = try DuoDeckResource.resolve(file.absoluteString)
        XCTAssertEqual(result.htmlURL, file.resolvingSymlinksInPath())
        XCTAssertEqual(result.readAccessURL, ui.resolvingSymlinksInPath())
        XCTAssertTrue(DuoDeckResource.contains(ui.appendingPathComponent("assets/slide.png"), in: result.readAccessURL))
        XCTAssertFalse(DuoDeckResource.contains(root.appendingPathComponent("private.html"), in: result.readAccessURL))
    }

    func testRejectsRemoteTraversalAndNonHTMLResources() {
        let rejected = [
            "https://com.example.deck.miniapp.invalid/ui/deck.html",
            "https://example.invalid/deck.html",
            ui.absoluteString + "../ui/deck.html",
            ui.absoluteString + "%2e%2e/ui/deck.html",
            ui.absoluteString + "deck.html?key=synthetic",
            ui.absoluteString + "deck.html#fragment",
            ui.absoluteString + "deck.js",
            ui.absoluteString + "deck..html",
            ui.absoluteString + "non%20ascii.html",
        ]
        for raw in rejected {
            XCTAssertThrowsError(try DuoDeckResource.resolve(raw))
        }
    }

    func testRejectsHTMLSymlinkEscapingUI() throws {
        let outside = root.appendingPathComponent("outside.html")
        try Data("synthetic".utf8).write(to: outside)
        let link = ui.appendingPathComponent("linked.html")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertThrowsError(try DuoDeckResource.resolve(link.absoluteString))
    }

    func testRejectsSiblingAssetSymlinkEscapingUI() throws {
        try FileManager.default.createSymbolicLink(
            at: ui.appendingPathComponent("assets"),
            withDestinationURL: root
        )
        XCTAssertThrowsError(try DuoDeckResource.resolve(ui.appendingPathComponent("deck.html").absoluteString))
    }

    func testRejectsRedirectedUIDirectory() throws {
        let bundle = root.appendingPathComponent("other-bundle")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: bundle.appendingPathComponent("ui"), withDestinationURL: ui)
        XCTAssertThrowsError(try DuoDeckResource.resolve(bundle.appendingPathComponent("ui/deck.html").absoluteString))
    }
}
