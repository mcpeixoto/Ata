import XCTest

/// Apple compares the manifest with the App Store privacy label. 5.0 added an account
/// and nobody added its data here.
final class PrivacyManifestTests: XCTestCase {
    private func plist(_ path: String) throws -> [String: Any] {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: repo.appendingPathComponent(path)), format: nil) as? [String: Any])
    }

    func testTheManifestDeclaresWhatTheAccountKeeps() throws {
        let server = try XCTUnwrap(plist("Resources/iOS/Info.plist")["AtaCloudURL"] as? String)
        let declared = try XCTUnwrap(plist("Resources/iOS/PrivacyInfo.xcprivacy")["NSPrivacyCollectedDataTypes"] as? [[String: Any]])
        let linked = declared.filter { $0["NSPrivacyCollectedDataTypeLinked"] as? Bool == true }
            .compactMap { ($0["NSPrivacyCollectedDataType"] as? String)?.replacingOccurrences(of: "NSPrivacyCollectedDataType", with: "") }
        XCTAssertEqual(Set(linked), server.isEmpty ? [] : ["EmailAddress", "UserID", "OtherUserContent"])
        XCTAssertFalse(declared.contains { $0["NSPrivacyCollectedDataTypeTracking"] as? Bool != false })
    }
}
