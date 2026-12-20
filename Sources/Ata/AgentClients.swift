#if os(macOS)
import AppKit
import SwiftUI

/// Which AI apps on this Mac can read the meetings, and connecting one. The
/// Connect AI settings and the last step of the welcome window share it.
@MainActor
final class AgentConnections: ObservableObject {
    @Published private(set) var states: [AgentClient: ConnectionState]
    @Published private(set) var busy: AgentClient?
    /// Connected just now, so the app has to be opened again to notice.
    @Published private(set) var reopen: Set<AgentClient> = []
    @Published private(set) var failures: [AgentClient: String] = [:]

    /// The screenshots must not depend on the apps of the Mac that draws them.
    static let snapshotStates: [AgentClient: ConnectionState] = [
        .claudeDesktop: .connected, .claudeCode: .notConnected, .cursor: .notInstalled,
    ]

    /// `preview` is for the screenshots.
    init(preview: [AgentClient: ConnectionState]? = nil) {
        states = preview ?? (Snapshots.requested ? Self.snapshotStates : [:])
    }

    var anyConnected: Bool { states.values.contains(.connected) }

    /// Nothing to connect on this Mac. False until the first look is over.
    var noneInstalled: Bool {
        !states.isEmpty && states.values.allSatisfy { $0 == .notInstalled }
    }

    /// What is wrong with an app's connection: the last attempt, or its file.
    func problem(_ client: AgentClient) -> String? {
        if let failure = failures[client] { return failure }
        if case .unreadable(let message) = states[client] { return message }
        return nil
    }

    func refresh() async {
        guard !Snapshots.requested else { return }
        let env = AgentEnvironment.live
        let found = try? await Blocking.run {
            Dictionary(uniqueKeysWithValues: AgentClient.shipped.map { ($0, AgentInstall.state(of: $0, in: env)) })
        }
        if let found { states = found }
    }

    func change(_ client: AgentClient, connect: Bool) {
        busy = client
        failures[client] = nil
        reopen.remove(client)
        Task {
            let env = AgentEnvironment.live
            do {
                try await Blocking.run {
                    if connect { try AgentInstall.connect(client, in: env) } else { try AgentInstall.disconnect(client, in: env) }
                }
                if connect {
                    Pref.d.set(true, forKey: Pref.agentAccess)
                    // Claude Code reads its file on every start.
                    if client != .claudeCode { reopen.insert(client) }
                }
            } catch {
                failures[client] = error.localizedDescription
            }
            await refresh()
            busy = nil
        }
    }
}

/// Looks again when Ata comes forward: back from installing an app, or from
/// mending its file.
struct AgentConnectionsRefresh: ViewModifier {
    let connections: AgentConnections

    func body(content: Content) -> some View {
        content
            .task { await connections.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await connections.refresh() }
            }
    }
}

/// One AI app: its name, whether it is connected, and the button that changes
/// that. A second row under it says what is wrong or what is left to do.
struct AgentClientRow: View {
    let client: AgentClient
    @ObservedObject var connections: AgentConnections
    /// Connecting is what the welcome window's step is for, so there it stands out.
    var prominent = false

    var body: some View {
        LabeledContent {
            control
        } label: {
            Text(verbatim: client.title)
        }
        if let problem = connections.problem(client) {
            AgentFailureRow(message: problem)
        } else if case .stale = connections.states[client] {
            SettingsNote(L("Points to an old copy of Ata"))
        } else if connections.reopen.contains(client) {
            SettingsNote(L("Quit %@ and open it again to finish.", client.title))
        }
    }

    private var connect: some View {
        Button("Connect") { connections.change(client, connect: true) }
            .accessibilityLabel(Text(verbatim: L("Connect") + " " + client.title))
    }

    @ViewBuilder
    private var control: some View {
        if connections.busy == client {
            ProgressView().controlSize(.small)
        } else {
            HStack(spacing: Theme.Space.s) {
                switch connections.states[client] {
                case .connected:
                    Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Disconnect") { connections.change(client, connect: false) }
                        .accessibilityLabel(Text(verbatim: L("Disconnect") + " " + client.title))
                case .notConnected:
                    if prominent {
                        connect.buttonStyle(.borderedProminent)
                    } else {
                        connect
                    }
                case .stale:
                    Button("Repair") { connections.change(client, connect: true) }
                        .accessibilityLabel(Text(verbatim: L("Repair") + " " + client.title))
                case .notInstalled:
                    Text("Not installed").foregroundStyle(.secondary)
                case .unreadable:
                    Button("Try again") { Task { await connections.refresh() } }
                case nil:
                    EmptyView()
                }
            }
            .disabled(connections.busy != nil)
        }
    }
}

struct AgentFailureRow: View {
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.xs) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(verbatim: message).ataCaption().textSelection(.enabled)
        }
        .foregroundStyle(Theme.danger)
    }
}
#endif
