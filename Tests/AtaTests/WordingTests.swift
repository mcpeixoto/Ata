@testable import Ata
import XCTest

/// What the Mac tells people about Pro, about where their meetings go, and which
/// settings pane to open. Each of these was wrong in 5.0.0.
@MainActor
final class WordingTests: XCTestCase {
    private static let repo = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func source(_ path: String) throws -> String {
        try String(contentsOf: Self.repo.appending(path: path), encoding: .utf8)
    }

    private func table(_ language: String) throws -> [String: String] {
        let url = Self.repo.appending(path: "Resources/\(language).lproj/Localizable.strings")
        return try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
    }

    // MARK: The Mac paywall

    /// A licence bought here unlocks a Mac, not an iPhone.
    func testOnlyTheIPhoneCardMentionsTheIPhone() throws {
        let paywall = try source("Sources/Ata/MacPaywall.swift")
        let card = try XCTUnwrap(paywall.range(of: "private var iphoneCard"))
        let after = try XCTUnwrap(paywall.range(of: "private var purchase"))
        let around = String(paywall[..<card.lowerBound]) + String(paywall[after.lowerBound...])
        let shown = around.matches(of: #/Text\("([^"]*)"\)/#).map { String($0.output.1) }
        XCTAssertTrue(shown.contains("Unlimited meetings on this Mac"), "\(shown)")
        // The question before deactivating says an iPhone subscription still counts.
        for text in shown where !text.hasPrefix("This Mac goes back to the free minutes") {
            XCTAssertFalse(text.contains("iPhone") || text.contains("both"), text)
        }
        XCTAssertTrue(paywall[card.lowerBound..<after.lowerBound].contains("both are unlocked"))
    }

    func testThePricePeriodIsTranslated() throws {
        let year = try XCTUnwrap(try table("pt")["%@/year"])
        XCTAssertEqual(MacProOffer.localised("€44.99/year", format: year), "€44.99/ano")
        XCTAssertEqual(MacProOffer.localised("$44.99/year", format: "%@/year"), "$44.99/year")
        XCTAssertEqual(MacProOffer.localised("€99", format: year), "€99")

        // A price written any other way would go to the button in English.
        let info = try XCTUnwrap(NSDictionary(contentsOf: Self.repo.appending(path: "Resources/Info.plist")))
        let prices = try XCTUnwrap(info["AtaProPrice"] as? [String: String])
        XCTAssertFalse(prices.isEmpty)
        for (currency, price) in prices {
            XCTAssertNotEqual(MacProOffer.localised(price, format: year), price, currency)
        }
        XCTAssertTrue(try source("Sources/Ata/MacPaywall.swift").contains("MacProOffer.localised(price)"))
    }

    func testAnActivePaywallIsClosedWithDone() {
        XCTAssertEqual(MacPaywall.closeTitle(isActive: true), "Done")
        XCTAssertEqual(MacPaywall.closeTitle(isActive: false), "Not now")
    }

    /// Both Deactivate buttons go through the one that asks first.
    func testDeactivatingALicenceAsksFirst() throws {
        let paywall = try source("Sources/Ata/MacPaywall.swift")
        let pane = try source("Sources/Ata/Settings/SettingsPro.swift")
        XCTAssertEqual((paywall + pane).components(separatedBy: ".deactivate()").count - 1, 1)
        XCTAssertTrue(paywall.contains(#"Button("Deactivate", role: .destructive) { Task { await LicenceStore.shared.deactivate() } }"#))
        XCTAssertTrue(pane.contains("DeactivateLicenceButton"))
    }

    // MARK: Claims that an Ata account makes false

    /// With an account, the text of a meeting is sent: only the audio never is.
    func testNoStringSaysNothingLeavesTheDevice() throws {
        let claims = ["en": ["nothing leaves", "everything runs on", "nothing you record is uploaded"],
                      "pt": ["nada sai", "tudo corre", "nada do que gravas é enviado"]]
        for (language, phrases) in claims {
            for (key, value) in try table(language) {
                for phrase in phrases {
                    XCTAssertFalse(value.lowercased().contains(phrase), "\(language): \(key)")
                }
            }
        }
    }

    /// The licence and account servers are sent the device's name; the policy has to say so.
    func testThePrivacyPolicySaysTheDeviceNameIsSent() throws {
        XCTAssertTrue(try source("Sources/Ata/Licence.swift").contains("instance_name"))
        XCTAssertTrue(try source("Sources/Ata/AtaCloudAPI.swift").contains("device_name"))
        let policy = try source("docs/privacy.md")
        for heading in ["## Ata account (optional)", "## What leaves your device"] {
            let start = try XCTUnwrap(policy.range(of: heading), heading)
            let section = policy[start.upperBound...].components(separatedBy: "\n## ")[0]
            XCTAssertTrue(section.contains("name of your") && section.contains("computer name"), heading)
        }
    }

    // MARK: Settings panes

    /// The sidebar, the agent's error and the welcome window name the same pane.
    func testTheAgentPaneIsNamedAsTheSidebarNamesIt() throws {
        let sidebar = try source("Sources/Ata/Settings/SettingsView.swift")
        for showsCloud in [true, false] {
            let title = SettingsPane.agentTitle(showsCloud: showsCloud)
            XCTAssertTrue(sidebar.contains("Label(\"\(title)\", systemImage: \"link\").tag(SettingsPane.agent)"), title)
            XCTAssertEqual(AgentMCP.accessOff(showsCloud: showsCloud),
                           "Agent access is off. Turn it on in Ata's Settings, under \(title).")
        }
        XCTAssertEqual(SettingsPane.agentTitle(showsCloud: true), "AI apps on this Mac")
        XCTAssertTrue(try source("Sources/Ata/OnboardingProof.swift").contains("SettingsPane.agentTitle(showsCloud:"))
        XCTAssertTrue(try source("README.md").contains("Open Settings, AI apps on this Mac,"))
    }

    /// "Recording" is a pane in one place and what Ata is doing in every other.
    func testTheRecordingPaneIsNotCalledARecordingInProgress() throws {
        let pt = try table("pt")
        XCTAssertEqual(pt["Recording (settings)"], "Gravação")
        XCTAssertEqual(pt["Recording"], "A gravar")
        XCTAssertEqual(try table("en")["Recording (settings)"], "Recording")
        XCTAssertTrue(try source("Sources/Ata/Settings/SettingsView.swift").contains(#"Label("Recording (settings)""#))
        XCTAssertTrue(try source("Sources/Ata/Settings/SettingsRecording.swift").contains(#"Section("Recording (settings)")"#))
    }
}
