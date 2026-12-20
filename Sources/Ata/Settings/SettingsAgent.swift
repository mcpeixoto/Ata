#if os(macOS)
import AppKit
import SwiftUI

/// Connect AI: the AI apps on this Mac that can read meetings, over MCP.
struct SettingsAgentPane: View {
    @AppStorage(Pref.agentAccess) private var agentAccess = false
    @State private var agentCopied = false
    @State private var states: [AgentClient: ConnectionState] = Snapshots.requested ? Self.snapshotStates : [:]
    @State private var busy: AgentClient?
    /// Connected just now, so the app has to be opened again to notice.
    @State private var reopen: Set<AgentClient> = []
    @State private var failures: [AgentClient: String] = [:]
    @State private var testing = false
    @State private var outcome: AgentSelfTest.Outcome?

    /// The screenshots must not depend on the apps of the Mac that draws them.
    private static let snapshotStates: [AgentClient: ConnectionState] = [
        .claudeDesktop: .connected, .claudeCode: .notConnected, .cursor: .notInstalled,
    ]

    private var agentExecutable: String {
        Bundle.main.executablePath ?? "Ata"
    }

    var body: some View {
        Form {
            appsSection
            Section {
                Toggle("Let AI agents on this Mac read your meetings", isOn: $agentAccess)
                SettingsNote(L("Claude, Cursor and other agents that speak MCP can list, search and read your meetings. Ata itself sends nothing. What an agent reads, it may send to its own AI provider. Agents cannot change or delete anything."))
            }
            testSection
            Section {
                DisclosureGroup { manual } label: { Text("Set up another app by hand") }
            }
        }
        .settingsForm()
        .task { await refresh() }
        // Back from installing an app, or from mending its file.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    // MARK: Apps

    private var appsSection: some View {
        Section("Your AI apps") {
            if !Snapshots.requested, !InstallLocation.isSettled(Bundle.main.bundlePath, home: NSHomeDirectory()) {
                SettingsNote(L("Move Ata to the Applications folder first. This path stops working if the app moves."),
                             tone: .warning)
            }
            ForEach(AgentClient.shipped) { client in
                LabeledContent {
                    control(client)
                } label: {
                    Text(verbatim: client.title)
                }
                if let problem = failures[client] ?? unreadable(client) {
                    failureRow(problem)
                } else if case .stale = states[client] {
                    SettingsNote(L("Points to an old copy of Ata"))
                } else if reopen.contains(client) {
                    SettingsNote(L("Quit %@ and open it again to finish.", client.title))
                }
            }
        }
    }

    @ViewBuilder
    private func control(_ client: AgentClient) -> some View {
        if busy == client {
            ProgressView().controlSize(.small)
        } else {
            HStack(spacing: Theme.Space.s) {
                switch states[client] {
                case .connected:
                    Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Disconnect") { change(client, connect: false) }
                        .accessibilityLabel(Text(verbatim: L("Disconnect") + " " + client.title))
                case .notConnected:
                    Button("Connect") { change(client, connect: true) }
                        .accessibilityLabel(Text(verbatim: L("Connect") + " " + client.title))
                case .stale:
                    Button("Repair") { change(client, connect: true) }
                        .accessibilityLabel(Text(verbatim: L("Repair") + " " + client.title))
                case .notInstalled:
                    Text("Not installed").foregroundStyle(.secondary)
                case .unreadable:
                    Button("Try again") { Task { await refresh() } }
                case nil:
                    EmptyView()
                }
            }
            .disabled(busy != nil)
        }
    }

    private func unreadable(_ client: AgentClient) -> String? {
        if case .unreadable(let message) = states[client] { return message }
        return nil
    }

    private func failureRow(_ message: String) -> some View {
        HStack(alignment: .top, spacing: Theme.Space.xs) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(verbatim: message).ataCaption().textSelection(.enabled)
        }
        .foregroundStyle(Theme.danger)
    }

    private func refresh() async {
        guard !Snapshots.requested else { return }
        let env = AgentEnvironment.live
        let found = try? await Blocking.run {
            Dictionary(uniqueKeysWithValues: AgentClient.shipped.map { ($0, AgentInstall.state(of: $0, in: env)) })
        }
        if let found { states = found }
    }

    private func change(_ client: AgentClient, connect: Bool) {
        busy = client
        failures[client] = nil
        reopen.remove(client)
        outcome = nil
        Task {
            let env = AgentEnvironment.live
            do {
                try await Blocking.run {
                    if connect { try AgentInstall.connect(client, in: env) } else { try AgentInstall.disconnect(client, in: env) }
                }
                if connect {
                    agentAccess = true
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

    // MARK: Test

    private var testSection: some View {
        Section {
            HStack(spacing: Theme.Space.s) {
                Button("Test the connection") { test() }
                    .disabled(testing || !agentAccess)
                if testing {
                    ProgressView().controlSize(.small)
                    Text("Testing…").ataCaption().foregroundStyle(.secondary)
                }
            }
            switch outcome {
            case .failed(let message):
                failureRow(L("The test failed: %@", message))
            case .empty:
                passed(L("It works. No meetings recorded yet."))
            case .meetings(let count):
                passed(count >= AgentSelfTest.limit
                       ? L("It works. Meetings visible: 100 or more")
                       : L("It works. Meetings visible: %d", count))
            case nil:
                EmptyView()
            }
        }
    }

    private func passed(_ text: String) -> some View {
        Label { Text(verbatim: text) } icon: { Image(systemName: "checkmark.circle.fill") }
            .ataCaption()
            .foregroundStyle(.green)
    }

    private func test() {
        testing = true
        outcome = nil
        Task {
            outcome = await AgentSelfTest.run(executable: agentExecutable)
            testing = false
        }
    }

    // MARK: By hand

    @ViewBuilder
    private var manual: some View {
        Text(verbatim: AgentConfiguration.json(executable: agentExecutable))
            .ataFont(11, design: .monospaced)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(Theme.Space.s)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous)
                .fill(Color.primary.opacity(0.05)))
        Button("Copy configuration") {
            Platform.actions.copy(AgentConfiguration.json(executable: agentExecutable))
            agentCopied = true
        }
        if agentCopied {
            Label("Copied.", systemImage: "checkmark.circle.fill")
                .ataCaption()
                .foregroundStyle(.green)
                .task {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    agentCopied = false
                }
        }
        SettingsNote(L("Paste it into your agent's MCP settings. For Claude Code: %@",
                       AgentConfiguration.claudeCode(executable: agentExecutable)))
    }
}
#endif
