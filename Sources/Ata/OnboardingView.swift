import AppKit
import Combine
import SwiftUI

/// The welcome window, in four steps: what Ata gives you, the permissions it
/// takes, ten seconds to try it, and connecting an AI app.
///
/// Every step has the same shape. On the left, one sentence and one button. On
/// the right, the thing itself: the example meeting, the checklist, your own
/// words written down, your AI apps. Whisper Large downloads from the second
/// step on. Everything else has a default and lives in Settings.
struct OnboardingView: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var setup: SetupModel
    @AppStorage(Pref.onboarded) private var onboarded = false
    @AppStorage(Pref.shareUsage) private var shareUsage = true
    @State private var moveError: String?
    @State private var current: OnboardingStep?
    @StateObject private var trial: TrialRecording
    @StateObject private var connections: AgentConnections

    /// Where to open, when it is not where setup was left.
    private let startStep: OnboardingStep?
    /// Only the snapshot renderer sets these.
    private let previewStep: OnboardingStep?
    private let previewRestart: Bool
    private let previewCloud: ConnectAIState.Fixture?
    /// With an account on offer, the AI apps on this Mac are its alternative.
    @State private var showsLocalApps = false

    static let size = NSSize(width: 840, height: 560)
    private static let sideWidth: CGFloat = 320
    /// The right half, where a step shows its picture or its panel.
    static let panelWidth: CGFloat = size.width - sideWidth

    private let poll = Timer.publish(every: 1.5, on: .main, in: .common)
    @State private var pollConnection: AnyCancellable?

    init(startStep: OnboardingStep? = nil, previewStep: OnboardingStep? = nil,
         previewTrial: TrialRecording.Phase = .idle, previewRestart: Bool = false,
         previewClients: [AgentClient: ConnectionState]? = nil,
         previewCloud: ConnectAIState.Fixture? = nil) {
        self.startStep = startStep
        self.previewStep = previewStep
        self.previewRestart = previewRestart
        self.previewCloud = previewCloud
        _trial = StateObject(wrappedValue: TrialRecording(phase: previewTrial))
        _connections = StateObject(wrappedValue: AgentConnections(preview: previewClients))
    }

    private var step: OnboardingStep {
        previewStep ?? current ?? .welcome
    }

    /// Mac audio was just allowed. Whatever step is open, this comes first: a
    /// recording made before the restart would miss the other side.
    private var asksForRestart: Bool {
        previewRestart || (setup.restartNeeded && trial.phase != .recording)
    }

    var body: some View {
        HStack(spacing: 0) { // flush halves; the panel's own fill is the divider
            side
                .frame(width: Self.sideWidth)
                .frame(maxHeight: .infinity)
            panel
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.brand.opacity(0.14))
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .tint(Theme.accent)
        .onAppear(perform: open)
        .onDisappear(perform: leave)
        .onReceive(poll) { _ in setup.refresh() }
        .modifier(AgentConnectionsRefresh(connections: connections))
    }

    // MARK: Navigation

    private func open() {
        guard !Snapshots.rendering, previewStep == nil else { return }
        setup.holdsRestart = true
        setup.refresh()
        if current == nil {
            let stored = Pref.d.object(forKey: Pref.onboardingStep) as? Int
            show(startStep ?? OnboardingStep.shown(persisted: stored, onboarded: onboarded, mic: setup.mic,
                                                   systemAudioMissing: setup.systemAudioMissing))
        }
        guard pollConnection == nil else { return }
        // Held so disappearing can stop it. Not autoconnected: a closed window
        // must not keep asking.
        let connection = poll.connect()
        pollConnection = AnyCancellable { connection.cancel() }
    }

    private func leave() {
        pollConnection?.cancel()
        pollConnection = nil
        trial.abandon()
        guard !Snapshots.rendering, previewStep == nil else { return }
        // Nobody is left to press the button, so a restart still owed happens now.
        setup.holdsRestart = false
        setup.refresh()
    }

    private func go(to next: OnboardingStep?) {
        guard let next else { return }
        withAnimation(.easeInOut(duration: 0.25)) { show(next) }
    }

    /// Remembers the furthest step reached, so a restart comes back to it, and
    /// counts it for the anonymous funnel.
    private func show(_ next: OnboardingStep) {
        current = next
        guard !Snapshots.rendering else { return }
        let stored = Pref.d.object(forKey: Pref.onboardingStep) as? Int ?? -1
        if next.rawValue > stored { Pref.d.set(next.rawValue, forKey: Pref.onboardingStep) }
        Funnel.count(.onboardingStep(next.rawValue))
        // From here it has the whole setup to arrive in. A restart on the way
        // keeps what came down; see `keepDownloadForLater`.
        if next == .permissions, !setup.model { setup.downloadModels() }
    }

    private func advance() { go(to: step.next(mic: setup.mic)) }

    /// The last button. The answer about usage stats is written first: closing
    /// the window is what sends the first count.
    private func finish() {
        Metrics.choose(shareUsage)
        onboarded = true
        Funnel.countOnce(.onboardingDone)
        store.setupChanged()
        WindowManager.shared.closeOnboarding()
        WindowManager.shared.showMain(pane: .meetings)
        if Library.load(SampleMeeting.folderID) != nil {
            WindowManager.shared.showMeeting(SampleMeeting.folderID)
        }
    }

    // MARK: The left side

    private var side: some View {
        VStack(alignment: .leading, spacing: 0) { // each gap below is its own
            backButton
            Spacer(minLength: Theme.Space.m)
                .frame(maxHeight: Theme.Space.xl * 2)
            AppGlyph(size: 44) // the window's one mark, larger than the menu's 30
                .accessibilityHidden(true)
                .padding(.bottom, Theme.Space.l)
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(verbatim: heading)
                if step == .welcome, !asksForRestart {
                    Text("Ask your AI about any of them.").foregroundStyle(Theme.accent)
                }
            }
            .ataDisplay()
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .padding(.bottom, Theme.Space.m)
            Text(verbatim: explanation)
                .ataBody().foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Theme.Space.l)
            if step == .connect, !asksForRestart { usageChoice }
            actions
            StepDots(count: OnboardingStep.allCases.count, current: step.rawValue)
                .frame(maxWidth: .infinity)
                .padding(.top, Theme.Space.l)
        }
        .padding(Theme.Space.xl)
    }

    private var backButton: some View {
        let previous = asksForRestart ? nil : step.previous(mic: setup.mic)
        return Button { go(to: previous) } label: {
            Label("Back", systemImage: "chevron.left").ataCallout()
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .opacity(previous == nil ? 0 : 1)
        .accessibilityHidden(previous == nil)
        .disabled(previous == nil || trial.phase == .recording)
    }

    private var heading: String {
        if asksForRestart { return L("Ata will restart now") }
        switch step {
        case .welcome: return L("Every meeting, remembered.")
        case .permissions: return L("Let Ata record your meetings")
        case .tryIt:
            if case .done(_, let lines) = trial.phase, !lines.isEmpty { return L("Your words, written down") }
            return L("Try it with your own voice")
        case .connect: return L("Connect your AI")
        }
    }

    private var explanation: String {
        if asksForRestart {
            return L("macOS only lets Ata hear your Mac after a restart. It takes a second, and this window comes back.")
        }
        switch step {
        case .welcome:
            return L("Ata records your calls in Zoom, Meet, Teams or any other app, and writes them up on this Mac.")
        case .permissions:
            return L("Ata records your microphone and the sound your Mac plays, never your screen.")
        case .tryIt:
            if case .done(_, let lines) = trial.phase, !lines.isEmpty {
                return L("Your meetings are written down the same way, with everyone's name. This test was not saved.")
            }
            return setup.systemAudioMissing
                ? L("Say a few words. Ata records only your microphone, because Mac audio is off. Nothing is saved.")
                : L("Say a few words, or play something on your Mac. Nothing is saved.")
        case .connect:
            return L("Then ask it about any meeting, in your own words.")
        }
    }

    // MARK: The one button

    private var actions: some View {
        // As tall with a link under the button as without one, so the button
        // stays put from step to step.
        ZStack(alignment: .top) {
            VStack(spacing: Theme.Space.s) {
                Color.clear.frame(height: PrimaryButtonStyle.height)
                Text(verbatim: " ").ataCallout()
            }
            .accessibilityHidden(true)
            currentActions
        }
    }

    private var currentActions: some View {
        VStack(spacing: Theme.Space.s) {
            if asksForRestart {
                // Never disabled: while a transcript is being written, the press
                // is kept and Ata restarts when it finishes, as the line below says.
                primary(L("Restart Ata")) { setup.restartNow() }
                if !previewRestart, !setup.canRestartNow {
                    Text("Ata restarts as soon as it finishes the transcript it is writing.")
                        .ataCaption().foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                switch step {
                case .welcome: primary(L("Get started")) { advance() }
                case .permissions: permissionActions
                case .tryIt: trialActions
                case .connect: connectActions
                }
            }
        }
    }

    /// The button is always the next thing to allow, the microphone before Mac
    /// audio: allowing Mac audio restarts Ata, and a capture started before it
    /// hears nothing.
    @ViewBuilder private var permissionActions: some View {
        if !setup.mic {
            primary(micDenied ? L("Open Settings") : L("Allow microphone")) { setup.requestMic() }
            if micDenied { link(L("Skip")) { advance() } }
        } else if setup.systemAudioMissing {
            primary(setup.systemAudioStatus == .denied ? L("Open Settings") : L("Allow Mac audio")) {
                setup.requestSystemAudio()
            }
            link(L("Continue without Mac audio")) { advance() }
        } else {
            primary(L("Continue")) { advance() }
        }
    }

    @ViewBuilder private var trialActions: some View {
        switch trial.phase {
        case .idle, .failed:
            primary(L("Record 10 seconds"), enabled: store.phase == .idle) { trial.start(store) }
            link(L("Skip")) { advance() }
        case .recording:
            primary(L("Stop")) { trial.stop() }
        case .writing, .waiting:
            primary(L("Continue")) { advance() }
        case .done(_, let lines):
            if lines.isEmpty {
                primary(L("Try again"), enabled: store.phase == .idle) { trial.start(store) }
                link(L("Skip")) { advance() }
            } else {
                primary(L("Continue")) { advance() }
                link(L("Try again")) { trial.start(store) }
            }
        }
    }

    /// Connecting is the action of this step, and its buttons are in the panel.
    /// So the way on is quiet until there is a connection, or nothing to connect.
    @ViewBuilder private var connectActions: some View {
        if connections.anyConnected || connections.noneInstalled {
            primary(L("Start")) { finish() }
        } else {
            Button { finish() } label: { Text("Start without connecting").ataHeadline() }
                .buttonStyle(SecondaryButtonStyle())
                .keyboardShortcut(.defaultAction)
        }
    }

    private func primary(_ title: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title).ataHeadline()
        }
        .buttonStyle(PrimaryButtonStyle())
        .keyboardShortcut(.defaultAction)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }

    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title).ataCallout()
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }

    private var usageChoice: some View {
        Toggle(isOn: Snapshots.rendering ? .constant(true) : $shareUsage) {
            VStack(alignment: .leading, spacing: 2) { // 2 pt under the toggle title; Space.xs is 4
                Text("Share anonymous usage stats").ataCallout()
                Text("Once a day: the app version, your country, the minutes you recorded, and counts of steps in the app, such as setup, the Pro screen and a purchase. Also which of our ads brought you, if one did. Never your audio, transcripts or names.")
                    .ataCaption().foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(AppSwitchStyle())
        .padding(.bottom, Theme.Space.l)
    }

    // MARK: The right side

    private var panel: some View {
        VStack(spacing: 0) { // the scroll area runs edge to edge, so shadows are not cut
            if !settled, step != .welcome {
                moveNotice.padding([.horizontal, .top], Theme.Space.xl)
            }
            // Centred when it fits, scrolling when it doesn't.
            GeometryReader { space in
                ScrollView {
                    proof
                        .padding(Theme.Space.xl)
                        .frame(maxWidth: .infinity, minHeight: space.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            if step != .welcome {
                modelStatus.padding([.horizontal, .bottom], Theme.Space.xl)
            }
        }
    }

    @ViewBuilder private var proof: some View {
        if asksForRestart {
            PermissionList(setup: setup, micDenied: false, restarting: true)
        } else {
            switch step {
            case .welcome: WelcomeProof(sample: SampleMeeting.preview, writesSummaries: writesSummaries)
            case .permissions: PermissionList(setup: setup, micDenied: micDenied, restarting: false)
            case .tryIt:
                TrialProof(trial: trial, store: store, downloaded: setup.downloadProgress,
                           micOnly: setup.systemAudioMissing)
            case .connect: connectProof
            }
        }
    }

    /// With an Ata account on offer, its screen comes first and the AI apps on
    /// this Mac are the "no account" alternative. A build without `AtaCloudURL`
    /// only has the local apps.
    @ViewBuilder private var connectProof: some View {
        let showLocal = { showsLocalApps = true }
        if showsLocalApps {
            LocalAgentsProof(connections: connections)
        } else if let previewCloud {
            ConnectAIView(fixture: previewCloud, style: .onboarding, localOption: showLocal)
        } else if AtaCloud.isConfigured, previewStep == nil {
            ConnectAIView(style: .onboarding, localOption: showLocal)
        } else {
            LocalAgentsProof(connections: connections)
        }
    }

    private var writesSummaries: Bool {
        Snapshots.rendering || AppleModel.state != .unsupported
    }

    private var micDenied: Bool {
        !setup.mic && !AVAuthorization.micUndetermined
    }

    /// One line at the bottom, the same on every step from the second on.
    @ViewBuilder private var modelStatus: some View {
        if setup.model {
            EmptyView() // nothing to wait for, so nothing to say
        } else if let progress = setup.downloadProgress {
            HStack(spacing: Theme.Space.m) {
                Text(L("Downloading Ata's transcription model, %d%%", Int(progress * 100)))
                    .ataCaption().foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize()
                ThinBar(fraction: progress)
            }
        } else if let error = setup.downloadError {
            Banner(kind: .danger, mark: .symbol("exclamationmark.triangle.fill"), title: Text(verbatim: error)) {
                Button("Try again") { setup.downloadModels() }
            }
        }
    }

    // MARK: Moving to Applications

    private var settled: Bool {
        Paths.overridden || Snapshots.rendering || InstallLocation.isSettled(Bundle.main.bundlePath, home: NSHomeDirectory())
    }

    private var moveNotice: some View {
        Banner(kind: moveError == nil ? .warning : .danger,
               mark: .symbol("exclamationmark.triangle.fill"),
               title: Text(verbatim: moveError ?? L("Ata needs to be in Applications to open at login and to update itself."))) {
            Button("Move to Applications") { moveToApplications() }
        }
    }

    private func moveToApplications() {
        let target = URL(fileURLWithPath: "/Applications/Ata.app")
        do {
            if FileManager.default.fileExists(atPath: target.path) {
                moveError = L("There is already an Ata in Applications. Open that one, or replace it in the Finder.")
                return
            }
            try FileManager.default.copyItem(at: Bundle.main.bundleURL, to: target)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "sleep 1; /usr/bin/open \"\(target.path)\""]
            try p.run()
            NSApp.terminate(nil)
        } catch {
            NSLog("Ata: could not move to Applications: \(error)")
            moveError = L("Ata could not move itself. Drag it into Applications in the Finder, and open it from there.")
        }
    }
}
