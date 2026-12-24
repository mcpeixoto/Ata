#if os(macOS)
import SwiftUI

/// One page of the settings window. General keeps the README screenshot name.
enum SettingsPane: String, CaseIterable, Hashable, Identifiable {
    case general
    case recording
    case transcription
    case storage
    case pro
    /// The Ata account. Only in the sidebar of a build with `AtaCloudURL`.
    case cloud
    case agent
    case advanced
    case about

    var id: String { rawValue }

    /// What the sidebar (`SettingsView`) calls the `agent` pane, in English: also the key
    /// for `L()`. "Connect AI" is the account's pane once a build has one. Text that sends
    /// someone to this pane asks here, so it names the one they will find.
    static func agentTitle(showsCloud: Bool) -> String {
        showsCloud ? "AI apps on this Mac" : "Connect AI"
    }

    /// `settings` is the old full-window shot. It now shows General; the other
    /// panes are `settings-<name>`.
    var snapshotName: String {
        self == .general ? "settings" : "settings-\(rawValue)"
    }
}

extension View {
    /// Grouped form and the app's switch. The detail column scrolls this,
    /// so a pane taller than the window is still reachable.
    func settingsForm() -> some View {
        formStyle(.grouped)
            .toggleStyle(AppSwitchStyle())
    }
}
#endif
