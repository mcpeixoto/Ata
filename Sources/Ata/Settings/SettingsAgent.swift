#if os(macOS)
import AppKit
import SwiftUI

/// Connect AI: the AI apps on this Mac that can read meetings, over MCP.
struct SettingsAgentPane: View {
    @AppStorage(Pref.agentAccess) private var agentAccess = false
    @State private var agentCopied = false
    @StateObject private var connections = AgentConnections()
    @State private var testing = false
    @State private var outcome: AgentSelfTest.Outcome?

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
        .modifier(AgentConnectionsRefresh(connections: connections))
        // What the last test said is about the connections as they were.
        .onChange(of: connections.busy) { _, _ in outcome = nil }
    }

    // MARK: Apps

    private var appsSection: some View {
        Section("Your AI apps") {
            if !Snapshots.requested, !InstallLocation.isSettled(Bundle.main.bundlePath, home: NSHomeDirectory()) {
                SettingsNote(L("Move Ata to the Applications folder first. This path stops working if the app moves."),
                             tone: .warning)
            }
            ForEach(AgentClient.shipped) { client in
                AgentClientRow(client: client, connections: connections)
            }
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
                AgentFailureRow(message: L("The test failed: %@", message))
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
