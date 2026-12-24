#if os(macOS)
import SwiftUI

/// The right side of the welcome window, one view per step.

/// One line of a transcript: who, when, what. Same colours and sizes as the
/// meeting window.
private struct SpokenLine: View {
    var time: String?
    var name: String
    var mine: Bool
    var text: String
    var large = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            if let time {
                Text(verbatim: time)
                    .ataFont(11, design: .monospaced)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) { // 2 pt, as in the meeting's transcript
                Text(verbatim: name)
                    .ataFont(11, weight: .semibold)
                    .foregroundStyle(mine ? Theme.meTint : Theme.othersTint)
                Group {
                    if large { Text(verbatim: text).ataLargeTitle() } else { Text(verbatim: text).ataBody() }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Welcome

/// The example meeting, written up, and a question about it answered. It is the
/// same meeting that is waiting in the library at the end.
struct WelcomeProof: View {
    var sample: SampleMeeting.Preview
    /// False on a Mac without Apple Intelligence: the card must not promise a
    /// summary that will never be written.
    var writesSummaries: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The meeting, then the question, then the answer.
    @State private var shown = 0

    private var still: Bool { reduceMotion || Snapshots.rendering }
    private var visible: Int { still ? 3 : shown }

    var body: some View {
        VStack(spacing: Theme.Space.m) {
            meeting.modifier(Arriving(there: visible >= 1))
            question.modifier(Arriving(there: visible >= 2))
            answer.modifier(Arriving(there: visible >= 3))
        }
        .task { await play() }
    }

    private func play() async {
        guard !still else { return }
        for (next, wait) in [(1, 0.15), (2, 0.9), (3, 0.8)] {
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.4)) { shown = next }
        }
    }

    private var meeting: some View {
        Card(padding: Theme.Space.l, raised: true) {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(verbatim: sample.title).ataTitle()
                    Text(verbatim: sample.people.joined(separator: " · "))
                        .ataCaption().foregroundStyle(.secondary)
                }
                if writesSummaries {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        SectionLabel(L("Summary"))
                        Text(verbatim: sample.summary).ataBody()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Divider()
                ForEach(sample.lines.prefix(writesSummaries ? 2 : 3)) { line in
                    SpokenLine(time: Transcriber.timestamp(line.start), name: line.name, mine: line.mine, text: line.text)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var question: some View {
        HStack {
            Spacer(minLength: Theme.Space.xl)
            Text("What did we agree about the launch?")
                .ataBody()
                .foregroundStyle(Theme.accentInk)
                .padding(.horizontal, Theme.Space.m)
                .padding(.vertical, Theme.Space.s)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous).fill(Theme.accent))
        }
    }

    private var answer: some View {
        Card(raised: true) {
            HStack(alignment: .top, spacing: Theme.Space.s) {
                Image(systemName: "sparkles")
                    .ataHeadline()
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Text("Your AI")
                        .ataFont(11, weight: .semibold) // the speaker names' size, in `SpokenLine`
                        .foregroundStyle(Theme.accent)
                    Text("Launch is on Friday. Rita finishes the onboarding copy by Wednesday, and QA gets two days.")
                        .ataBody()
                        .fixedSize(horizontal: false, vertical: true)
                    // Drawn like the citations under a real answer (`AskView`).
                    Text(verbatim: sample.title + AskCitations.separator + Transcriber.timestamp(sample.answeredAt))
                        .ataCaption()
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, Theme.Space.s)
                        .padding(.vertical, Theme.Space.xs)
                        .background(Capsule().fill(Theme.accent.opacity(0.12)))
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.trailing, Theme.Space.xl)
    }
}

/// Fades up into place.
private struct Arriving: ViewModifier {
    var there: Bool

    func body(content: Content) -> some View {
        content
            .opacity(there ? 1 : 0)
            .offset(y: there ? 0 : Theme.Space.s)
    }
}

// MARK: - Permissions

/// What Ata needs, in the order it asks, and what is only nice to have.
struct PermissionList: View {
    @ObservedObject var setup: SetupModel
    var micDenied: Bool
    /// Mac audio was just allowed, so only the two ticks matter now.
    var restarting: Bool

    var body: some View {
        VStack(spacing: Theme.Space.l) {
            Card(raised: true) {
                VStack(spacing: Theme.Space.xs) {
                    CheckRow(ok: setup.mic || restarting, title: L("Microphone"),
                             detail: micDenied ? L("Turn on Ata under Microphone in the settings that open.")
                                               : L("Your side of the call."),
                             symbol: "mic.fill", next: !setup.mic) { EmptyView() }
                    Divider()
                    CheckRow(ok: !setup.systemAudioMissing || restarting, title: L("Mac audio"),
                             detail: audioDetail,
                             symbol: "speaker.wave.2.fill", next: setup.mic) { EmptyView() }
                }
            }
            if !restarting {
                Card(raised: true) {
                    VStack(spacing: Theme.Space.xs) {
                        CheckRow(ok: setup.notifications, title: L("Notifications"),
                                 detail: L("Optional. Ata tells you when it notices a meeting."),
                                 symbol: "bell.fill") {
                            Button("Allow") { setup.requestNotifications() }
                        }
                        Divider()
                        CheckRow(ok: setup.launchAtLogin, title: L("Open at login"),
                                 detail: L("Optional. Ata is ready when a meeting starts."),
                                 symbol: "power") {
                            Button("Turn on") { setup.setLaunchAtLogin(true) }
                        }
                    }
                }
            }
        }
    }

    private var audioDetail: String {
        if restarting { return L("Allowed. It works once Ata has restarted.") }
        if setup.systemAudioStatus == .denied {
            return L("Turn on Ata under \"System Audio Recording Only\" in the settings that open.")
        }
        return L("The others, from whichever app the call is in.")
    }
}

// MARK: - Try it

/// Something to read aloud, then the levels while it records, then the words.
struct TrialProof: View {
    @ObservedObject var trial: TrialRecording
    var store: AppStore
    /// How much of Whisper Large is here; nil when it isn't downloading.
    var downloaded: Double?
    var micOnly: Bool
    @ObservedObject private var live = LiveValues.shared
    @State private var began = Date()

    var body: some View {
        VStack(spacing: Theme.Space.xl) {
            Card(padding: Theme.Space.xl, raised: true) {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            recordButton
        }
        .onChange(of: trial.phase) { _, phase in
            if phase == .recording { began = Date() }
        }
    }

    /// The same button as in the menu, so it is already familiar at the first
    /// real meeting. It does what the one on the left does.
    @ViewBuilder private var recordButton: some View {
        switch trial.phase {
        case .idle:
            HeroRecordButton(size: 64, state: .idle) { trial.start(store) }
                .accessibilityLabel(Text("Record"))
        case .recording:
            HeroRecordButton(size: 64, state: .recording) { trial.stop() }
                .accessibilityLabel(Text("Stop recording"))
        case .writing, .waiting, .done, .failed:
            EmptyView()
        }
    }

    @ViewBuilder private var content: some View {
        switch trial.phase {
        case .idle:
            prompt
        case .recording:
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                HStack(spacing: Theme.Space.s) {
                    PulsingDot()
                    Text("Recording").ataHeadline()
                    Spacer()
                    Text(verbatim: String(format: "0:%02d", remaining))
                        .ataHeadline().monospacedDigit().foregroundStyle(.secondary)
                }
                prompt
                meters
            }
        case .writing:
            working(L("Writing down what you said…"), progress: nil)
        case .waiting:
            working(L("Ata heard you. Your words appear here when the download finishes (%d%%).",
                      Int((downloaded ?? 0) * 100)), progress: downloaded)
        case .done(let heard, let lines):
            if lines.isEmpty { nothing(heard) } else { written(lines) }
        case .failed(let message):
            notice(message)
        }
    }

    /// Nobody knows what to say to a microphone, so here is a sentence. It is
    /// about a meeting, so what comes back looks like one.
    private var prompt: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionLabel(L("Read this aloud, or say anything"))
            Text(verbatim: "“" + L("The launch is on Friday. I'll send the copy on Wednesday, and we look at the numbers on Thursday.") + "”")
                .ataLargeTitle()
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var remaining: Int {
        guard !Snapshots.rendering else { return 6 }
        return max(0, Int((TrialRecording.limit - live.now.timeIntervalSince(began)).rounded(.up)))
    }

    private var meters: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            LevelBar(title: L("Microphone"), level: live.micLevel, tint: Theme.me)
            if !micOnly {
                LevelBar(title: L("This Mac"), level: live.systemLevel, tint: Theme.others)
            }
        }
    }

    private func working(_ text: String, progress: Double?) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            if let progress {
                ThinBar(fraction: progress)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(verbatim: text).ataBody()
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func written(_ lines: [TrialRecording.Line]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            SectionLabel(L("Transcript"))
            ForEach(lines) { line in
                // As large as the sentence they were asked to read.
                SpokenLine(name: line.mine ? Pref.myNameOrDefault : L("This Mac"), mine: line.mine,
                           text: line.text, large: true)
            }
        }
    }

    private func nothing(_ heard: TrialResult) -> some View {
        notice(heard.heardMic
               ? L("Ata heard you, but could not make out any words. Try again, closer to the microphone.")
               : L("Ata didn't hear your microphone. Check it isn't muted, and try again."))
    }

    private func notice(_ text: String) -> some View {
        Label {
            Text(verbatim: text).ataBody()
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .foregroundStyle(Theme.danger)
    }
}

/// The thickness of `QuotaMeter` and `StepDots`.
struct ThinBar: View {
    var fraction: Double
    var tint: Color = Theme.accent

    var body: some View {
        Capsule()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 6)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule().fill(tint)
                        .frame(width: proxy.size.width * CGFloat(min(max(fraction, 0), 1)))
                }
            }
            .accessibilityHidden(true)
    }
}

/// One input's loudness during the test, in that side's colour.
private struct LevelBar: View {
    var title: String
    var level: Float
    var tint: Color

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            Text(verbatim: title).ataCaption().foregroundStyle(.secondary)
                .frame(width: 80, alignment: .leading)
            ThinBar(fraction: Double(level), tint: tint)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Connect

/// The AI apps on this Mac, and what to ask them once one is connected.
struct LocalAgentsProof: View {
    @ObservedObject var connections: AgentConnections
    @AppStorage(Pref.agentAccess) private var agentAccess = false

    var body: some View {
        VStack(spacing: Theme.Space.l) {
            Card(padding: Theme.Space.l, raised: true) {
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    SectionLabel(L("Your AI apps"))
                    ForEach(AgentClient.shipped) { client in
                        if client != AgentClient.shipped.first { Divider() }
                        AgentClientRow(client: client, connections: connections, prominent: true)
                    }
                    // Connected by an earlier install, with reading turned off since.
                    if connections.anyConnected, !agentAccess, !Snapshots.rendering {
                        Toggle(isOn: $agentAccess) {
                            Text("Let AI agents on this Mac read your meetings").ataCallout()
                        }
                        .toggleStyle(AppSwitchStyle())
                    }
                    Text(verbatim: connections.noneInstalled
                         ? L("None of them is on this Mac yet. When one is, connect it in Settings, under “%@”.",
                             L(SettingsPane.agentTitle(showsCloud: AtaCloud.isConfigured)))
                         : L("Your AI reads the text on this Mac. What it reads, it may send to its own provider. It cannot change or delete anything."))
                        .ataCaption().foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .labeledContentStyle(AcrossStyle())
            }
            Card(padding: Theme.Space.l, raised: true) {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    SectionLabel(L("Then ask"))
                    ForEach(questions, id: \.self) { question in
                        Label {
                            Text(verbatim: question).ataBody()
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "bubble.left").foregroundStyle(Theme.accent)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var questions: [String] {
        [L("What did we agree about the launch?"), L("What are my open action items?"), L("What did the client ask for?")]
    }
}

/// A settings row outside a form: the name on the left, the button on the right.
private struct AcrossStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Theme.Space.s) {
            configuration.label.ataHeadline()
            Spacer(minLength: Theme.Space.s)
            configuration.content.ataCallout()
        }
    }
}
#endif
