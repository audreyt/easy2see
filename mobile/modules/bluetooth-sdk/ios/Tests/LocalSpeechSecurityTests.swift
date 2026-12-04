import Foundation
@testable import MentraBluetoothSDK
import XCTest

final class LocalSpeechSecurityTests: XCTestCase {
    func testCapabilityAdvertisesEngineSelectionAndMissingSelectionStaysLocal() {
        XCTAssertEqual(TranslationEngineMode.capabilities, ["translationEngineSelection": true])
        XCTAssertEqual(TranslationEngineMode(wireValue: nil), .local)
        XCTAssertEqual(TranslationEngineMode(wireValue: "unknown"), .local)
        XCTAssertEqual(TranslationEngineMode(wireValue: "local"), .local)
        XCTAssertEqual(TranslationEngineMode(wireValue: "auto"), .auto)
        XCTAssertEqual(TranslationEngineMode(wireValue: "tibetan_in"), .tibetanIn)
    }

    func testProviderAuthenticationUsesHeaderWithoutCredentialsInEndpoint() throws {
        for endpoint in [
            GeminiTranslationConfig.liveEndpointHost,
            GeminiTranslationConfig.restEndpointBase + "/synthetic:generateContent",
        ] {
            let url = try XCTUnwrap(URL(string: endpoint))
            let request = GeminiTranslationConfig.authorizedRequest(url: url, apiKey: "synthetic-runtime-key")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "synthetic-runtime-key")
            XCTAssertNil(request.url?.query)
            XCTAssertFalse(request.url?.absoluteString.contains("synthetic-runtime-key") ?? true)
        }
    }
}
