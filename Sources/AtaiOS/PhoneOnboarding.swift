import AVFoundation
import StoreKit
import SwiftUI
import UIKit
import UserNotifications

/// First launch, in six steps. The step is remembered, so leaving and coming
/// back continues there. A later recording with the microphone denied opens
/// on the permissions step and closes there once the person is already set up.
struct PhoneOnboarding: View {
    typealias Step = OnboardingFlow.Step

    /// Where this presentation opened. A return visit for the microphone
    /// starts on permissions and closes there once the person is already set up.
    private let openedAt: Step

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var pro = ProStore.shared
    @AppStorage(Pref.language) private var language = "auto"
    @AppStorage(Pref.shareUsage) private var shareUsage = true
    @StateObject private var trial = OnboardingTrial()
    @State private var step: Step
    /// Which way the next change slides. Set before `step`, so the step that
    /// leaves and the one that arrives move as one gesture.
    @State private var forward = true
    @State private var mic = AVAudioApplication.shared.recordPermission
    @State private var notifications = UNAuthorizationStatus.notDetermined

    init(start: Step = .welcome) {
        openedAt = start
        _step = State(initialValue: Self.opening(start))
    }

    /// Permissions re-entry stays on permissions. A screenshot launch shows the
    /// step it asked for. Anyone else continues from the furthest step reached.
    private static func opening(_ start: Step) -> Step {
        if Snapshots.rendering || start == .permissions { return start }
        guard let raw = Pref.d.object(forKey: Pref.onboardingStep) as? Int,
              let saved = Step(rawValue: raw) else { return start }
        return saved.rawValue >= start.rawValue ? saved : start
    }

    /// The flow test pretends the microphone is granted so it can walk the
    /// try-it step without the system prompt. A real launch uses the system.
    private var micGranted: Bool {
        if Snapshots.rendering, ProcessInfo.processInfo.arguments.contains("-AtaOnboardingMicGranted") {
            return true
        }
        return mic == .granted
    }

    /// Connecting an AI needs an Ata account, so a build without `AtaCloudURL`
    /// skips that step. The flow test and the screenshots can ask for it.
    private var accountAvailable: Bool {
        if Snapshots.rendering {
            return Snapshots.screen == .onboardingConnect
                || ProcessInfo.processInfo.arguments.contains("-AtaOnboardingAccount")
        }
        return AtaCloud.isConfigured
    }

    /// The yearly plan, once it has loaded. A screenshot of the last step
    /// shows a stand-in: StoreKit does not answer a UI-test launch.
    private var proPlan: OnboardingProPlan? {
        if Snapshots.rendering, Snapshots.screen == .onboardingPro { return .snapshot }
        guard let product = OnboardingYearly.product else { return nil }
        return OnboardingYearly.plan(for: product)
    }

    var body: some View {
        OnboardingScaffold(
            step: step.rawValue,
            count: Step.allCases.count,
            back: step == .welcome ? nil : { goBack() }
        ) {
            ZStack {
                page(step)
                    .id(step)
                    .transition(.asymmetric(
                        insertion: .move(edge: forward ? .trailing : .leading),
                        removal: .move(edge: forward ? .leading : .trailing)))
            }
            .animation(.easeInOut(duration: 0.28), value: step)
        } footer: {
            stepFooter
        }
        .background(Color(.systemBackground))
        .interactiveDismissDisabled()
        .presentationSizing(.page)
        .task { await refresh() }
        .task {
            guard !Snapshots.rendering, pro.product == nil else { return }
            await pro.load()
        }
        .onAppear { note(step) }
        .onChange(of: step) { _, new in note(new) }
        .onChange(of: scenePhase) { _, phase in
            // Coming back from Settings is how a denied microphone becomes granted.
            if phase == .active { Task { await refresh() } }
        }
        .onChange(of: pro.isPro) { _, isPro in
            if isPro { finish() }
        }
    }

    @ViewBuilder
    private func page(_ item: Step) -> some View {
        switch item {
        case .welcome: welcome
        case .useCase: useCase
        case .permissions: permissions
        case .tryIt: tryIt
        case .connect: connect
        case .pro: proStep
        }
    }

    private var welcome: some View {
        VStack(spacing: Theme.Space.xl) {
            WelcomeStory()
            VStack(spacing: Theme.Space.xs) {
                Text("Every meeting, remembered.")
                // Only true once there is an account to connect an AI to.
                if accountAvailable {
                    Text("Ask your AI about any of them.").foregroundStyle(Theme.accent)
                }
            }
            .font(.largeTitle.bold()) // 34 pt bold; ataLargeTitle is 20 pt
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                Feature(symbol: "lock.iphone",
                        title: L("Records with the screen locked"),
                        detail: L("A meeting, a lecture, a doctor's visit. Tap once and put the iPhone down."))
                Feature(symbol: "person.2.wave.2",
                        title: L("Knows who said what"),
                        detail: L("Ata tells the voices apart. Name a voice once and it is recognised next time."))
                Feature(symbol: "hand.raised",
                        title: L("Made on this iPhone"),
                        detail: L("Transcripts are written on this iPhone. Your audio is never sent to Ata's servers."))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text("Ask the people you record first. In many places it is the law.")
                .ataBody()
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var useCase: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            Text("What will you record most?")
                .font(.title.bold()) // 28 pt bold; ataLargeTitle is 20 pt
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: Theme.Space.s) {
                ForEach(UseCase.allCases, id: \.self) { item in
                    Button { choose(item) } label: {
                        Card {
                            HStack(spacing: Theme.Space.m) {
                                Image(systemName: item.symbol)
                                    .foregroundStyle(Theme.accent)
                                    .frame(width: 28) // icon column, not a Space step
                                    .accessibilityHidden(true)
                                Text(verbatim: useCaseTitle(item))
                                    .font(.headline) // 17 pt semibold; ataHeadline is 13 pt
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Image(systemName: "chevron.right")
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("onboarding-usecase-\(item.rawValue)")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            Text("Let Ata hear the room")
                .font(.title.bold()) // 28 pt bold; ataLargeTitle is 20 pt
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: Theme.Space.m) {
                PermissionCard(ok: micGranted, title: L("Microphone"),
                               detail: L("To record. Your audio is never sent to Ata's servers.")) {
                    // App Review rejects "Allow" before the system prompt (5.1.1(iv)):
                    // the choice is the system's, this button only leads to it.
                    Button(mic == .denied ? L("Open Settings") : L("Continue")) { requestMic() }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("microphone-permission")
                }
                PermissionCard(ok: notifications == .authorized || notifications == .provisional,
                               title: L("Notifications"), detail: L("When a transcript is ready."), optional: true) {
                    Button(L("Continue")) { requestNotifications() }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("notifications-permission")
                        .disabled(notifications == .denied)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tryIt: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            Text("Try it: say a sentence")
                .font(.title.bold()) // 28 pt bold; ataLargeTitle is 20 pt
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: Theme.Space.m) {
                HeroRecordButton(size: 64, state: trial.phase == .recording ? .recording : .idle) {
                    trial.tap(language: language)
                }
                .accessibilityIdentifier("onboarding-record")
                if trial.phase == .idle {
                    Text("Tap to record a sentence")
                        .ataBody()
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(verbatim: clock(trial.seconds))
                        .font(.headline.monospacedDigit()) // 17 pt semibold digits; no ata style is monospaced
                }
            }
            .frame(maxWidth: .infinity)
            if trial.phase != .idle {
                LevelMeter(level: trial.level, tint: Theme.recordingSolid)
            }
            trialResult
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            if Snapshots.rendering { trial.applySnapshotFixture() }
        }
    }

    /// What the ten seconds came to. Nothing until they are over.
    @ViewBuilder
    private var trialResult: some View {
        switch trial.outcome {
        case .silent:
            Label(L("Ata didn't hear anything. Check the microphone isn't covered, then tap to try again."),
                  systemImage: "exclamationmark.triangle.fill")
                .ataBody()
                .foregroundStyle(Theme.warning)
                .fixedSize(horizontal: false, vertical: true)
        case .noModel:
            Text("Ata heard you. The speech model for your language isn't on this iPhone yet, so your words appear with your first recording.")
                .ataBody()
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .transcript(let text):
            Text(verbatim: text)
                .ataBody()
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            heardYou
        case .noWords:
            heardYou
        case nil:
            if trial.phase == .done, trial.heard {
                Text(verbatim: L("…your words appear here"))
                    .ataBody()
                    .foregroundStyle(.secondary)
                heardYou
            }
        }
    }

    private var heardYou: some View {
        Label("Ata heard you", systemImage: "checkmark.circle.fill")
            .ataHeadline()
            .foregroundStyle(Theme.accent)
    }

    /// The account and the AI app, the same screen as in Settings. Only shown
    /// when the build has an Ata account to connect to.
    @ViewBuilder
    private var connect: some View {
        if Snapshots.rendering {
            ConnectAIView(fixture: .signIn, style: .onboarding)
        } else {
            ConnectAIView(style: .onboarding)
        }
    }

    private var proStep: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            Text("You're set")
                .font(.title.bold()) // 28 pt bold; ataLargeTitle is 20 pt
                .fixedSize(horizontal: false, vertical: true)
            Text(L("%d minutes a month are free. Ata Pro removes the limit.", FreeQuota.limitMinutes))
                .ataCallout()
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let plan = proPlan {
                PlanCard(title: plan.title, price: plan.price, detail: plan.detail,
                         badge: plan.badge, selected: true) { buy() }
                VStack(spacing: Theme.Space.s) {
                    Text(verbatim: plan.renewal)
                        .ataCaption()
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("onboarding-renewal")
                    StoreLinks()
                }
                .frame(maxWidth: .infinity)
                if let message = pro.message {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .ataCallout()
                        .foregroundStyle(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if plan.offersTrial, notifications == .denied {
                    VStack(alignment: .leading, spacing: Theme.Space.s) {
                        Text("Notifications are off, so Ata can't remind you before the trial ends. Turn them on in Settings.")
                            .ataCallout()
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(L("Open Settings")) { openSettings() }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("onboarding-notifications-settings")
                    }
                }
            }
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Toggle(isOn: $shareUsage) {
                    Text("Share anonymous usage stats")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .ataFont(15, weight: .semibold) // 15 pt semibold; ataTitle is bold rounded
                .accessibilityIdentifier("onboarding-share-usage")
                Text("Once a day: the app version, your country, the minutes you recorded, and counts of steps in the app, such as setup, the Pro screen and a purchase. Also which of our ads brought you, if one did. Never your audio, transcripts or names.")
                    .ataBody()
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { pro.message = nil }
    }

    @ViewBuilder
    private var stepFooter: some View {
        switch step {
        case .welcome:
            bottomButton(L("Continue"), prominent: true, identifier: "onboarding-next") { advance() }
        case .useCase:
            EmptyView()
        case .permissions:
            // Without the microphone, Continue is the one thing to press; a second
            // filled button saying "Not now" would compete with it.
            // A grant does not move the step on, even when notifications were
            // already answered: the person presses Next.
            bottomButton(micGranted ? L("Next") : L("Not now"),
                         prominent: micGranted,
                         identifier: "onboarding-next") {
                leavePermissions()
            }
        case .tryIt:
            // One way on, whether or not anything was recorded.
            bottomButton(L("Continue"), prominent: true, identifier: "onboarding-next") {
                trial.abandon()
                advance()
            }
        case .connect:
            VStack(spacing: Theme.Space.s) {
                bottomButton(L("Continue"), prominent: true, identifier: "onboarding-next") { advance() }
                bottomButton(L("Not now"), prominent: false, identifier: "onboarding-connect-skip") { advance() }
            }
        case .pro:
            if let plan = proPlan {
                VStack(spacing: Theme.Space.s) {
                    Button { buy() } label: {
                        Text(verbatim: plan.offersTrial
                             ? L("Try 7 days free")
                             : L("Subscribe for %@", plan.price))
                            .font(.headline) // 17 pt semibold; ataHeadline is 13 pt
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(pro.purchasing)
                    .accessibilityIdentifier("onboarding-trial")
                    Button { finish() } label: {
                        Text("Continue free")
                            .font(.headline) // 17 pt semibold; ataHeadline is 13 pt
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .accessibilityIdentifier("onboarding-finish")
                }
            } else {
                bottomButton(L("Start using Ata"), prominent: true, identifier: "onboarding-finish") {
                    finish()
                }
            }
        }
    }

    private func bottomButton(_ title: String, prominent: Bool, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.headline) // 17 pt semibold; ataHeadline is 13 pt
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .modifier(FinishStyle(primary: prominent))
        .accessibilityIdentifier(identifier)
    }

    private struct FinishStyle: ViewModifier {
        let primary: Bool

        func body(content: Content) -> some View {
            if primary {
                content.buttonStyle(PrimaryButtonStyle())
            } else {
                content.buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    private func useCaseTitle(_ useCase: UseCase) -> String {
        switch useCase {
        case .work: return L("Work meetings")
        case .classes: return L("Classes")
        case .interviews: return L("Interviews")
        case .personal: return L("Personal")
        }
    }

    private func choose(_ useCase: UseCase) {
        // A screenshot launch must not write the simulator's defaults: the
        // settings shot is taken in the same simulator afterwards.
        if !Snapshots.rendering {
            let choice = useCase.defaults
            Pref.d.set(useCase.rawValue, forKey: Pref.useCase)
            Pref.d.set(choice.category, forKey: Pref.defaultCategory)
            if let mode = choice.mode, let parsed = RecordingMode(rawValue: mode) {
                PhoneStore.shared.mode = parsed
            }
        }
        advance()
    }

    private func note(_ step: Step) {
        guard !Snapshots.rendering else { return }
        let stored = (Pref.d.object(forKey: Pref.onboardingStep) as? Int) ?? -1
        if step.rawValue > stored {
            Pref.d.set(step.rawValue, forKey: Pref.onboardingStep)
        }
        Funnel.count(.onboardingStep(step.rawValue))
    }

    private func go(to next: Step) {
        forward = next.rawValue > step.rawValue
        withAnimation(.easeInOut(duration: 0.28)) { step = next }
    }

    private func goBack() {
        guard let previous = OnboardingFlow.previous(from: step, micGranted: micGranted,
                                                     accountAvailable: accountAvailable) else { return }
        go(to: previous)
    }

    private func advance() {
        guard let next = OnboardingFlow.next(from: step, micGranted: micGranted, accountAvailable: accountAvailable) else {
            finish()
            return
        }
        go(to: next)
    }

    private func leavePermissions() {
        // Already finished setup and came back because recording was refused.
        if openedAt == .permissions && Pref.d.bool(forKey: Pref.onboarded) {
            dismiss()
            return
        }
        advance()
    }

    private func finish() {
        trial.abandon()
        if !Snapshots.rendering {
            // Leaving the last step is the answer to the switch on it, whichever
            // way it is set. A purchase that lands earlier has not shown it.
            if step == .pro { Metrics.choose(shareUsage) }
            Pref.d.set(true, forKey: Pref.onboarded)
            Funnel.countOnce(.onboardingDone)
        }
        dismiss()
    }

    private func buy() {
        Task {
            await OnboardingYearly.purchase()
            if pro.isPro { finish() }
        }
    }

    private func clock(_ seconds: Int) -> String {
        String(format: "%d:%02d", max(seconds, 0) / 60, max(seconds, 0) % 60)
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }

    private func requestMic() {
        if mic == .denied {
            openSettings()
            return
        }
        Task {
            _ = await PhoneRecorder.requestPermission()
            await refresh()
        }
    }

    private func requestNotifications() {
        Task {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            await refresh()
        }
    }

    private func refresh() async {
        mic = AVAudioApplication.shared.recordPermission
        notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
}

/// The yearly subscription, when ProStore has one. The monthly product is not
/// offered here. Until the yearly product loads this stays empty and the
/// last step only offers the free minutes.
@MainActor
enum OnboardingYearly {
    static var product: Product? {
        guard let product = ProStore.shared.yearly, isYearly(product) else { return nil }
        return product
    }

    static func isYearly(_ product: Product) -> Bool {
        product.subscription?.subscriptionPeriod.unit == .year
    }

    static func plan(for product: Product) -> OnboardingProPlan {
        let trial = ProStore.shared.trialEligible && product.subscription?.introductoryOffer?.paymentMode == .freeTrial
        return OnboardingProPlan(title: product.displayName, amount: product.displayPrice, trial: trial)
    }

    /// Buys the yearly product only,
    /// so a monthly product can never be sold from this step.
    static func purchase() async {
        guard let product else { return }
        await ProStore.shared.purchase(product)
    }
}

/// What the last step's card shows. Built from StoreKit, or from `snapshot`
/// when the screenshot run cannot ask the App Store.
struct OnboardingProPlan: Equatable {
    var title: String
    var price: String
    var detail: String
    var badge: String?
    var offersTrial: Bool
    var renewal: String

    /// The one place that words it, so the screenshots show what a person sees.
    init(title: String, amount: String, trial: Bool) {
        self.title = title
        price = L("%@ / %@", amount, L("year"))
        detail = L("Unlimited meetings, including your Mac")
        badge = trial ? L("7 days free") : nil
        offersTrial = trial
        renewal = Paywall.renewalLine(amount: amount, period: L("year"), afterTrial: trial)
    }

    static var snapshot: OnboardingProPlan {
        OnboardingProPlan(title: L("Ata Pro"), amount: "€44.99", trial: true)
    }
}

/// Ten seconds into a temporary WAV, then thrown away. Never a meeting, so it
/// never joins the library and never counts toward the free minutes.
@MainActor
final class OnboardingTrial: ObservableObject {
    enum Phase: Equatable { case idle, recording, done }

    /// What the ten seconds came to: words, a voice without words, a voice in a
    /// language whose model is not on the phone yet, or nothing loud enough.
    enum Outcome: Equatable {
        case transcript(String)
        case noWords, noModel, silent
    }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var level: Float = 0
    @Published private(set) var seconds = 0
    @Published private(set) var heard = false
    @Published private(set) var outcome: Outcome?

    private let recorder = PhoneRecorder()
    private var clip: URL?
    private var peak: Float = 0
    private var sample: Task<Void, Never>?
    private var transcribe: Task<Void, Never>?

    /// The record button: starts, stops early, or after a result starts over.
    func tap(language: String) {
        switch phase {
        case .recording:
            judge(language: language)
        case .done:
            // Still writing the last one down: let it finish.
            guard transcribe == nil else { return }
            reset()
            begin(language: language)
        case .idle:
            begin(language: language)
        }
    }

    /// The screenshot: a sentence already heard and written down, so the shot
    /// and the flow test never open the microphone.
    func applySnapshotFixture() {
        level = 0.62
        seconds = 7
        heard = true
        phase = .done
        outcome = .transcript(L("Let's ship it on Friday."))
    }

    private func begin(language: String) {
        guard phase == .idle, sample == nil, !Snapshots.rendering else { return }
        guard AVAudioApplication.shared.recordPermission == .granted else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ata-onboarding-\(UUID().uuidString).wav")
        clip = url
        do {
            try recorder.startClip(at: url)
        } catch {
            deleteClip()
            return
        }
        phase = .recording
        let started = Date()
        sample = Task { await self.watch(started: started, language: language) }
    }

    private func reset() {
        phase = .idle
        peak = 0
        level = 0
        seconds = 0
        heard = false
        outcome = nil
    }

    func abandon() {
        sample?.cancel()
        sample = nil
        transcribe?.cancel()
        transcribe = nil
        recorder.stopClip()
        deleteClip()
        if phase == .recording { phase = .done }
    }

    private func watch(started: Date, language: String) async {
        while !Task.isCancelled {
            let elapsed = Date().timeIntervalSince(started)
            if elapsed >= 10 { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled { return }
            noteLevel()
            seconds = min(10, Int(elapsed))
        }
        guard !Task.isCancelled else { return }
        seconds = 10
        judge(language: language)
    }

    private func noteLevel() {
        level = recorder.level
        peak = max(peak, level)
        heard = TrialResult(peakMic: peak, peakMac: 0).heardMic
    }

    private func judge(language: String) {
        guard phase == .recording else { return }
        noteLevel()
        phase = .done
        recorder.stopClip()
        if !heard {
            outcome = .silent
            deleteClip()
        } else if let clip {
            transcribe = Task { await self.writeDown(clip, language: language) }
        } else {
            outcome = .noWords
        }
        sample?.cancel()
        sample = nil
    }

    /// Transcribes only a language whose model is already on the phone.
    /// Asking for one that is not would start a download during the try-out.
    private func writeDown(_ clip: URL, language: String) async {
        defer {
            // Only this clip: a cancelled run must not delete the next one.
            try? FileManager.default.removeItem(at: clip)
            if self.clip == clip { self.clip = nil }
            if !Task.isCancelled { transcribe = nil }
        }
        guard let code = await TrialTranscript.readyLanguages(language).first else {
            if !Task.isCancelled { outcome = .noModel }
            return
        }
        guard !Task.isCancelled else { return }
        let segments = try? await AppleSpeechEngine.transcribe(
            audio: clip, speaker: Pref.myNameOrDefault, language: code,
            plausible: [code], progress: { _ in })
        guard !Task.isCancelled else { return }
        let text = (segments ?? []).map(\.text).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        outcome = text.isEmpty ? .noWords : .transcript(text)
    }

    private func deleteClip() {
        if let clip { try? FileManager.default.removeItem(at: clip) }
        clip = nil
    }
}

/// Three cards — waveform, transcript, summary — cross-fading. Each holds for
/// 3 seconds. Reduce Motion and screenshot runs stay on the summary, the last frame.
private struct WelcomeStory: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frame = 0

    private var animates: Bool { !reduceMotion && !Snapshots.rendering }
    private var index: Int { animates ? frame : 2 }

    /// Shared height so the crossfade does not jump. The bars need the room.
    private let cardHeight: CGFloat = 132

    var body: some View {
        ZStack {
            if animates || index == 0 { waveform.opacity(index == 0 ? 1 : 0) }
            if animates || index == 1 { transcript.opacity(index == 1 ? 1 : 0) }
            if animates || index == 2 { summary.opacity(index == 2 ? 1 : 0) }
        }
        .frame(maxWidth: .infinity, minHeight: cardHeight)
        .accessibilityHidden(true)
        .task { await play() }
    }

    private func play() async {
        guard animates else { return }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.45)) { frame = (frame + 1) % 3 }
        }
    }

    /// Gaps stay under Space.xs so twenty bars read as one waveform, not a row of pills.
    private var waveform: some View {
        Card {
            HStack(alignment: .center, spacing: 3) { // 3 pt; Space.xs (4) would split the bars apart
                ForEach(Array(Self.bars.enumerated()), id: \.offset) { _, height in
                    Capsule()
                        .fill(Theme.recordingSolid)
                        .frame(width: 4, height: height)
                }
            }
            .frame(maxWidth: .infinity, minHeight: cardHeight - Theme.Space.xl)
        }
    }

    private var transcript: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Text(L("Alex: Let's ship it on Friday."))
                    .ataBody()
                Text(L("Sam: I'll send the notes."))
                    .ataBody()
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: cardHeight - Theme.Space.xl, alignment: .leading)
        }
    }

    private var summary: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                line(L("Ship on Friday"))
                line(L("Notes go out today"))
                line(L("Recorded on this iPhone"))
            }
            .frame(maxWidth: .infinity, minHeight: cardHeight - Theme.Space.xl, alignment: .leading)
        }
    }

    private func line(_ text: String) -> some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: "checkmark")
                .foregroundStyle(Theme.accent)
            Text(verbatim: text)
                .ataBody()
        }
    }

    private static let bars: [CGFloat] = [
        14, 28, 18, 44, 32, 64, 40, 72, 48, 80,
        36, 68, 24, 52, 18, 40, 22, 48, 16, 30,
    ]
}

/// One permission on the permissions step. Granted replaces the symbol with a
/// check and hides the button. At the largest text sizes the button moves
/// under the title so nothing is clipped.
private struct PermissionCard<Trailing: View>: View {
    let ok: Bool
    let title: String
    let detail: String
    var optional = false
    @ViewBuilder var trailing: Trailing
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var tint: Color {
        if ok { return .green } // no success colour in Theme; system green is the granted state
        return optional ? Color.secondary : Theme.warning
    }

    private var symbol: String {
        if ok { return "checkmark" }
        return optional ? "bell" : "exclamationmark"
    }

    private var circleFill: Color {
        if ok { return Color.green.opacity(0.15) } // same granted green as the glyph
        if optional { return Color.secondary.opacity(0.12) }
        return Theme.warning.opacity(0.15)
    }

    var body: some View {
        Card(padding: Theme.Space.l) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: Theme.Space.m) {
                        summary
                        if !ok {
                            trailing.frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }
                } else {
                    HStack(alignment: .center, spacing: Theme.Space.m) {
                        summary
                        if !ok { trailing.fixedSize() }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .animation(.easeInOut(duration: 0.2), value: ok)
    }

    private var summary: some View {
        HStack(alignment: .top, spacing: Theme.Space.m) {
            Image(systemName: symbol)
                .font(.body.weight(.bold)) // 17 pt bold; ataTitle is 15 pt rounded
                .foregroundStyle(tint)
                .padding(Theme.Space.m)
                .background(Circle().fill(circleFill))
                .accessibilityLabel(L("Granted"))
                .accessibilityHidden(!ok)
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(title)
                    .font(.headline) // 17 pt semibold; ataHeadline is 13 pt
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .ataFont(15) // 15 pt; ataTitle is bold rounded
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
