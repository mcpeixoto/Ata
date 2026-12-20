import AuthenticationServices
import SwiftUI

/// Connect AI: from nothing to "Claude can read my meetings". An account, what is sent to
/// it, and the AI app, one at a time. The Mac and the iPhone draw the same screen, in
/// Settings and in setup. It takes the width it is given and needs no scroll view of its own.
///
/// In a build without `AtaCloudURL` only `localOption` is left.
struct ConnectAIView: View {
    enum Style {
        case settings
        /// Inside a step that has its own title bar: no step count, and the account is
        /// managed in Settings.
        case onboarding
    }

    var style: Style
    /// Goes to the AI apps on this Mac, which need no account.
    var localOption: (() -> Void)?
    private var fixture: ConnectAIState.Fixture?

    @ObservedObject private var account: AtaAccount = .shared
    @ObservedObject private var upload: CloudUpload = .shared
    @StateObject private var model = ConnectionsModel()
    @AppStorage(Pref.cloudSync) private var syncOn = false
    @State private var changing = false
    @State private var deleted = false

    init(style: Style, localOption: (() -> Void)? = nil) {
        self.style = style
        self.localOption = localOption
    }

    /// For screenshots.
    init(fixture: ConnectAIState.Fixture, style: Style = .settings, localOption: (() -> Void)? = nil) {
        self.init(style: style, localOption: localOption)
        self.fixture = fixture
    }

    var body: some View {
        if let fixture {
            ConnectAIContent(state: fixture.state, style: style, localOption: localOption, opened: fixture.opened)
        } else if AtaCloud.isConfigured {
            ConnectAIContent(state: state, style: style, localOption: localOption, act: act)
                .task(id: account.user?.id) {
                    guard account.user != nil, !Snapshots.rendering else { return }
                    await model.watch()
                }
                .onChange(of: account.user?.id) { _, user in
                    changing = false
                    if user != nil { deleted = false }
                }
        } else if let localOption {
            LocalOnly(action: localOption)
        }
    }

    private var state: ConnectAIState {
        var s = ConnectAIState()
        s.stage = .now(user: account.user, pendingEmail: account.pendingEmail, syncOn: syncOn, changing: changing)
        s.apple = AtaAccount.appleSignInEntitled
        s.busy = account.busy
        s.notice = account.notice
        s.deleted = deleted
        s.user = account.user
        s.changing = changing && syncOn
        s.choice = .init(scope: Pref.d.string(forKey: Pref.cloudScope) ?? CloudScope.all,
                         categories: Pref.d.stringArray(forKey: Pref.cloudCategories) ?? [])
        s.sync = sync
        s.synced = upload.syncedCount
        s.connections = model.connections
        s.disconnecting = model.disconnecting
        s.unreachable = model.unreachable
        s.connector = AtaCloud.connectorURL
        return s
    }

    private var sync: ConnectAIState.Sync {
        if upload.accountFull { return .full }
        if upload.waiting { return .waiting }
        if let progress = upload.progress { return .sending(done: progress.done, total: progress.total) }
        return .idle(failed: upload.failedCount)
    }

    private func act(_ action: ConnectAIAction) {
        switch action {
        case .appleRequest(let request): account.prepare(request)
        case .appleResult(let result): Task { await account.finishApple(result) }
        case .sendCode(let email): Task { await account.startEmail(email) }
        case .verify(let code): Task { await account.verify(code: code) }
        case .otherEmail: account.cancelEmail()
        case .change: changing = true
        case .keep: changing = false
        case .choose(let choice):
            Pref.d.set(choice.scope, forKey: Pref.cloudScope)
            Pref.d.set(choice.categories, forKey: Pref.cloudCategories)
            syncOn = true
            changing = false
            upload.backfill()
        case .disconnect(let id): Task { await model.disconnect(id) }
        case .signOut: Task { await account.signOut() }
        case .delete: Task { deleted = await account.deleteAccount() }
        }
    }
}

/// What the person did, for `ConnectAIView` to carry out.
enum ConnectAIAction {
    case appleRequest(ASAuthorizationAppleIDRequest)
    case appleResult(Result<ASAuthorization, Error>)
    case sendCode(String)
    case verify(String)
    case otherEmail
    case change
    case keep
    case choose(ConnectAIState.Choice)
    case disconnect(String)
    case signOut
    case delete
}

/// The screen itself, drawn from a `ConnectAIState`.
struct ConnectAIContent: View {
    var state: ConnectAIState
    var style: ConnectAIView.Style = .settings
    var localOption: (() -> Void)?
    /// For screenshots: the AI app whose steps are open.
    var opened: RemoteAI?
    var act: (ConnectAIAction) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            if style == .settings, state.connections.isEmpty, !state.changing {
                Text(verbatim: L("Step %d of 3", state.stage.step)).connectCaption()
            }
            if state.deleted, state.user == nil {
                Banner(kind: .success, mark: .symbol("checkmark.circle.fill"),
                       title: Text("Your Ata account was deleted."),
                       detail: Text("The meetings on this device are still here."))
            }
            switch state.stage {
            case .signIn:
                SignInStep(state: state, localOption: localOption, act: act)
            case .code(let email):
                CodeStep(state: state, email: email, act: act)
            case .choose:
                ChooseStep(state: state, choice: state.choice, act: act)
            case .connect:
                ConnectStep(state: state, opened: opened, act: act)
            }
            if style == .settings, state.user != nil, !state.changing {
                AccountSection(state: state, act: act)
            }
        }
        .frame(maxWidth: 560, alignment: .leading) // a readable line; narrower windows win
        .frame(maxWidth: .infinity, alignment: style == .settings ? .leading : .center)
    }
}

// MARK: - 1. The account

private struct SignInStep: View {
    var state: ConnectAIState
    var localOption: (() -> Void)?
    var act: (ConnectAIAction) -> Void
    @State private var email = ""

    var body: some View {
        Heading(title: L("Connect your AI"),
                detail: L("Ask Claude or ChatGPT about any meeting. Ata keeps the text of your meetings in your Ata account, and your AI reads it from there."))
        AudioPromise()
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            if state.apple {
                AppleButton(act: act)
                Text("or").connectCaption().frame(maxWidth: .infinity)
            }
            InputField(title: L("Your email"), text: $email, kind: .email, submit: send)
            NoticeBanner(notice: state.notice)
            if state.apple {
                sendButton.buttonStyle(SecondaryButtonStyle())
            } else {
                sendButton.buttonStyle(PrimaryButtonStyle())
            }
            Text("No password needed. Ata emails you a 6-digit code.").connectCaption()
        }
        .disabled(state.busy)
        if let localOption {
            LinkButton(title: L("Don't want an account? Connect an AI app on this Mac instead."), action: localOption)
        }
    }

    private var sendButton: some View {
        Button(action: send) { BusyLabel(text: L("Continue with email"), busy: state.busy) }
            .dimmed(email.isEmpty && !Snapshots.rendering)
    }

    private func send() {
        guard !email.isEmpty else { return }
        act(.sendCode(email))
    }
}

private struct AppleButton: View {
    var act: (ConnectAIAction) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if Snapshots.rendering {
            // Apple's own button stays blank in an offscreen window.
            Label("Continue with Apple", systemImage: "apple.logo")
                .connectHeadline()
                .foregroundStyle(scheme == .dark ? Color.black : Color.white)
                .frame(maxWidth: .infinity, minHeight: PrimaryButtonStyle.height)
                .background(Capsule().fill(scheme == .dark ? Color.white : Color.black))
        } else {
            SignInWithAppleButton(.continue) { act(.appleRequest($0)) } onCompletion: { act(.appleResult($0)) }
                .signInWithAppleButtonStyle(scheme == .dark ? .white : .black)
                .frame(height: PrimaryButtonStyle.height)
                .clipShape(Capsule())
                // The button keeps the colours it was made with.
                .id(scheme)
        }
    }
}

private struct CodeStep: View {
    var state: ConnectAIState
    var email: String
    var act: (ConnectAIAction) -> Void
    @State private var code = ""

    var body: some View {
        Heading(title: L("Check your email"), detail: L("We sent a 6-digit code to %@.", email))
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            InputField(title: L("Code"), text: $code, kind: .code, submit: verify)
            NoticeBanner(notice: state.notice)
            Button(action: verify) { BusyLabel(text: L("Continue"), busy: state.busy) }
                .buttonStyle(PrimaryButtonStyle())
                .dimmed(code.isEmpty && !Snapshots.rendering)
            Text("It can take a minute, and it may land in spam. The code works for 10 minutes.").connectCaption()
            LinkButton(title: L("Send a new code")) {
                code = ""
                act(.sendCode(email))
            }
            LinkButton(title: L("Use another email")) { act(.otherEmail) }
        }
        .disabled(state.busy)
        // Pasted or filled in from the message: nothing left to press.
        .onChange(of: code) { old, new in
            if new.count == 6, old.count < 6, new.allSatisfy(\.isNumber) { verify() }
        }
    }

    private func verify() {
        guard !code.isEmpty, !state.busy else { return }
        act(.verify(code))
    }
}

// MARK: - 2. What is sent

private struct ChooseStep: View {
    var state: ConnectAIState
    var act: (ConnectAIAction) -> Void
    @State private var choice: ConnectAIState.Choice

    init(state: ConnectAIState, choice: ConnectAIState.Choice, act: @escaping (ConnectAIAction) -> Void) {
        self.state = state
        self.act = act
        _choice = State(initialValue: choice)
    }

    var body: some View {
        Heading(title: L("Choose what your AI can read"), detail: nil)
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            option(CloudScope.all, L("All meetings"), L("The ones you have and every new one."))
            option(CloudScope.categories, L("Only these categories"), nil)
            option(CloudScope.chosen, L("Only meetings I choose"),
                   L("Nothing is sent until you open a meeting and pick “Sync to my Ata account” in its ••• menu."))
        }
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Fact(symbol: "text.alignleft",
                 text: L("What is sent: transcripts, summaries, your notes and people's names. Never audio, never voice fingerprints."))
            Fact(symbol: "lock.fill",
                 text: L("Where it goes: your Ata account, stored in the European Union. Only the AI apps you allow can read it."))
            Fact(symbol: "arrow.uturn.backward",
                 text: L("Changed your mind? Change this or delete it all in Settings. Meetings you leave out are removed from your account."))
        }
        Button { act(.choose(choice)) } label: {
            Text(verbatim: state.changing ? L("Save") : L("Start syncing")).connectHeadline()
        }
        .buttonStyle(PrimaryButtonStyle())
        .dimmed(!choice.isComplete)
        if state.changing {
            LinkButton(title: L("Cancel")) { act(.keep) }
        }
    }

    private func option(_ scope: String, _ title: String, _ detail: String?) -> some View {
        let selected = choice.scope == scope
        return Card {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                Button { choice.scope = scope } label: {
                    HStack(alignment: .top, spacing: Theme.Space.s) {
                        Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                            .connectBody()
                            .foregroundStyle(selected ? Theme.accent : Color.secondary)
                        VStack(alignment: .leading, spacing: Theme.Space.xs) {
                            Text(verbatim: title).connectHeadline()
                            if let detail { Text(verbatim: detail).connectCaption() }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                if selected, scope == CloudScope.categories {
                    VStack(spacing: Theme.Space.s) {
                        ForEach(MeetingCategory.allCases) { category in toggle(category.name, category.rawValue) }
                        toggle(L("No category"), "")
                    }
                    .padding(.leading, Theme.Space.xl)
                }
            }
        }
    }

    private func toggle(_ name: String, _ value: String) -> some View {
        Toggle(isOn: Binding(
            get: { choice.categories.contains(value) },
            set: { on in
                choice.categories.removeAll { $0 == value }
                if on { choice.categories.append(value) }
            })) { Text(verbatim: name).connectBody() }
            .toggleStyle(AppSwitchStyle())
    }
}

// MARK: - 3. The AI app

private struct ConnectStep: View {
    var state: ConnectAIState
    var act: (ConnectAIAction) -> Void
    @State private var opened: RemoteAI?
    @State private var addingAnother = false
    @State private var copiedQuestion = false

    init(state: ConnectAIState, opened: RemoteAI?, act: @escaping (ConnectAIAction) -> Void) {
        self.state = state
        self.act = act
        _opened = State(initialValue: opened)
    }

    var body: some View {
        if state.connections.isEmpty {
            Heading(title: L("Which AI do you use?"), detail: nil)
            status
            apps
            if opened != nil {
                Text("This screen changes by itself once your AI is connected.").connectCaption()
            }
        } else {
            connected
        }
    }

    /// Offline is said once, even when sending meetings and asking for the apps both failed.
    @ViewBuilder private var status: some View {
        if state.unreachable {
            Banner(kind: .warning, mark: .symbol("wifi.exclamationmark"),
                   title: Text(verbatim: AccountNotice.unreachable.message))
        }
        if !state.unreachable || state.sync != .waiting { SyncLine(state: state) }
    }

    private var apps: some View {
        VStack(spacing: Theme.Space.s) {
            ForEach(RemoteAI.allCases) { app in
                AppCard(app: app, connector: state.connector, open: opened == app,
                        usesApple: state.user?.emailHint == nil) {
                    opened = opened == app ? nil : app
                }
            }
        }
    }

    @ViewBuilder private var connected: some View {
        Heading(title: state.connections.count == 1
                    ? L("%@ is connected", state.connections[0].clientName) : L("Your AI apps are connected"),
                detail: nil)
        status
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Text("Try it: ask this in a new chat").connectCaption()
                Text("What did I commit to this week?").connectHeadline()
                Button {
                    Platform.actions.copy(L("What did I commit to this week?"))
                    copiedQuestion = true
                } label: {
                    Text(verbatim: copiedQuestion ? L("Copied.") : L("Copy the question")).connectHeadline()
                }
                .buttonStyle(SecondaryButtonStyle())
                .forget($copiedQuestion)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        Card {
            VStack(spacing: Theme.Space.m) {
                ForEach(state.connections) { connection in
                    HStack(spacing: Theme.Space.s) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
                        Text(verbatim: connection.clientName).connectBody().lineLimit(1)
                        Spacer(minLength: Theme.Space.s)
                        if state.disconnecting == connection.id {
                            ProgressView().controlSize(.small)
                        } else {
                            LinkButton(title: L("Disconnect")) { act(.disconnect(connection.id)) }
                                .accessibilityLabel(Text(verbatim: L("Disconnect") + " " + connection.clientName))
                                .disabled(state.disconnecting != nil)
                        }
                    }
                }
            }
        }
        if addingAnother {
            apps
        } else {
            LinkButton(title: L("Connect another AI")) { addingAnother = true }
        }
    }
}

/// One AI app. Closed it is a name; open it is the steps, with one button.
private struct AppCard: View {
    var app: RemoteAI
    var connector: URL?
    var open: Bool
    /// Signed in with Apple and no address to name.
    var usesApple: Bool
    var toggle: () -> Void
    @Environment(\.openURL) private var openURL
    @State private var copied = false

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                Button(action: toggle) {
                    HStack(spacing: Theme.Space.s) {
                        Text(verbatim: name).connectHeadline()
                        Spacer(minLength: Theme.Space.s)
                        Image(systemName: open ? "chevron.up" : "chevron.down")
                            .connectCaption()
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if open, let connector { steps(connector) }
            }
        }
    }

    private var name: String {
        switch app {
        case .claude: return "Claude"
        case .chatGPT: return "ChatGPT"
        case .other: return L("Another AI app")
        }
    }

    @ViewBuilder
    private func steps(_ connector: URL) -> some View {
        switch app {
        case .claude:
            Numbered(1, L("Open Claude with the button below. It asks if you want to add Ata."))
            Numbered(2, L("Say yes: Continue if you see it, then Add. If Claude shows Connect, choose that too."))
            Numbered(3, signIn)
            openButton(L("Open Claude"), connector, copying: false)
            #if os(iOS)
            Text("If Claude doesn't ask about Ata on your iPhone, do this once on a computer. Claude on your iPhone can use it afterwards.")
                .connectCaption()
            #endif
            Text("A free Claude plan takes one added app like this. On a work plan, an owner may have to add it first.")
                .connectCaption()
            copyButton(connector, prominent: false)
        case .chatGPT:
            Text("OpenAI offers this on ChatGPT Business, Enterprise and Edu, in a web browser on a computer. On other plans the option may be missing.")
                .connectCaption()
            #if os(iOS)
            Numbered(1, L("On your computer, open chatgpt.com/plugins, press + and choose “Add custom MCP server”."))
            #else
            Numbered(1, L("On the page that opens, press + and choose “Add custom MCP server”."))
            #endif
            Numbered(2, L("Call it Ata, paste the link and choose OAuth if it asks. Tick “I understand and want to continue”, then “Create as a plugin”."))
            Numbered(3, signIn)
            #if os(iOS)
            ShareLink(item: connector) { Text("Send the link to your computer").connectHeadline() }
                .buttonStyle(PrimaryButtonStyle())
            copyButton(connector, prominent: false)
            #else
            openButton(L("Copy the link and open ChatGPT"), connector, copying: true)
            #endif
        case .other:
            Numbered(1, L("In your AI app, look for “Connectors” or “MCP servers” and add a new one."))
            Numbered(2, L("Paste this link as its address."))
            Numbered(3, signIn)
            Text(verbatim: connector.absoluteString).connectCaption().textSelection(.enabled)
            copyButton(connector, prominent: true)
        }
    }

    private var signIn: String {
        usesApple ? L("Sign in with Apple, as you did here, and choose Allow.")
            : L("Sign in with the same email you used here and choose Allow.")
    }

    private func openButton(_ title: String, _ connector: URL, copying: Bool) -> some View {
        Button {
            if copying {
                Platform.actions.copy(connector.absoluteString)
                copied = true
            }
            if let page = app.page(connector: connector) { openURL(page) }
        } label: {
            Text(verbatim: copied && copying ? L("Copied.") : title).connectHeadline()
        }
        .buttonStyle(PrimaryButtonStyle())
        .forget($copied)
    }

    @ViewBuilder
    private func copyButton(_ connector: URL, prominent: Bool) -> some View {
        let title = copied ? L("Copied.") : L("Copy the link")
        let copy = {
            Platform.actions.copy(connector.absoluteString)
            copied = true
        }
        if prominent {
            Button(action: copy) { Text(verbatim: title).connectHeadline() }
                .buttonStyle(PrimaryButtonStyle())
                .forget($copied)
        } else {
            LinkButton(title: title, action: copy).forget($copied)
        }
    }
}

// MARK: - The account, once there is one

private struct AccountSection: View {
    var state: ConnectAIState
    var act: (ConnectAIAction) -> Void
    @State private var confirmingDelete = false

    var body: some View {
        Divider()
        if state.stage == .connect {
            row(L("What syncs"), choice) { LinkButton(title: L("Change")) { act(.change) } }
        }
        row(state.user?.emailHint.map { L("Signed in as %@", $0) } ?? L("Signed in with Apple"),
            L("Signing out stops syncing on this device. What is already in your account stays, and your AI can still read it.")) {
            LinkButton(title: L("Sign out")) { act(.signOut) }
        }
        NoticeBanner(notice: state.notice)
        Button("Delete account…", role: .destructive) { confirmingDelete = true }
            .buttonStyle(.plain)
            .connectBody()
            .foregroundStyle(Theme.danger)
            .disabled(state.busy)
            .confirmationDialog(Text("Delete your Ata account?"), isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { act(.delete) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes your account and every meeting text on Ata's server, and disconnects your AI. Backups are gone within 30 days. Meetings on this device are not touched.")
            }
    }

    private var choice: String {
        switch state.choice.scope {
        case CloudScope.all: return L("All meetings")
        case CloudScope.categories:
            let names = MeetingCategory.allCases.filter { state.choice.categories.contains($0.rawValue) }.map(\.name)
            return (names + (state.choice.categories.contains("") ? [L("No category")] : [])).joined(separator: ", ")
        default: return L("Only meetings I choose")
        }
    }

    private func row<Trailing: View>(_ title: String, _ detail: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.m) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(verbatim: title).connectBody()
                Text(verbatim: detail).connectCaption()
            }
            Spacer(minLength: Theme.Space.s)
            trailing().disabled(state.busy)
        }
    }
}

/// A build without an account still has the AI apps on this Mac.
private struct LocalOnly: View {
    var action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            Heading(title: L("Connect your AI"),
                    detail: L("Let Claude and other AI apps on this Mac read your meetings."))
            Button(action: action) { Text("Choose an app").connectHeadline() }
                .buttonStyle(PrimaryButtonStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Pieces

private struct Heading: View {
    var title: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text(verbatim: title).connectTitle().accessibilityAddTraits(.isHeader)
            if let detail { Text(verbatim: detail).connectBody().foregroundStyle(.secondary) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct AudioPromise: View {
    var body: some View {
        Fact(symbol: "lock.fill", text: L("Your audio is never sent to Ata's servers."))
    }
}

private struct Fact: View {
    var symbol: String
    var text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            Image(systemName: symbol)
                .connectCaption()
                .frame(width: Theme.Space.l)
                .accessibilityHidden(true)
            Text(verbatim: text).connectCaption()
        }
    }
}

private struct Numbered: View {
    var number: Int
    var text: String

    init(_ number: Int, _ text: String) {
        self.number = number
        self.text = text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            Image(systemName: "\(number).circle.fill")
                .connectBody()
                .foregroundStyle(Theme.accent)
                .accessibilityLabel(Text(verbatim: "\(number)"))
            Text(verbatim: text).connectBody().fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// How the meetings are doing on their way to the account.
private struct SyncLine: View {
    var state: ConnectAIState

    var body: some View {
        switch state.sync {
        case .sending(let done, let total):
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                ProgressView(value: Double(min(done, total)), total: Double(max(total, 1)))
                    .tint(Theme.accent)
                Text(verbatim: L("Syncing %d of %d meetings…", min(done + 1, total), total)).connectCaption()
            }
        case .waiting:
            Fact(symbol: "wifi.slash", text: L("Waiting for a connection…"))
        case .full:
            Banner(kind: .warning, mark: .symbol("exclamationmark.triangle.fill"),
                   title: Text("Your Ata account is full. New meetings are not synced."))
        case .idle(let failed):
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Fact(symbol: state.synced == 0 ? "tray" : "checkmark.circle.fill", text: available)
                if failed > 0 {
                    Fact(symbol: "exclamationmark.triangle.fill",
                         text: failed == 1 ? L("1 meeting could not be synced. Ata will try again when it changes.")
                            : L("%d meetings could not be synced. Ata will try again when they change.", failed))
                }
            }
        }
    }

    private var available: String {
        switch state.synced {
        case 0: return state.choice.scope == CloudScope.chosen
            ? L("No meetings in your account yet. Open one and pick “Sync to my Ata account” in its ••• menu.")
            : L("No meetings in your account yet. They are sent once they are transcribed.")
        case 1: return L("1 meeting available to your AI")
        default: return L("%d meetings available to your AI", state.synced)
        }
    }
}

private struct NoticeBanner: View {
    var notice: AccountNotice?

    var body: some View {
        if let notice {
            Banner(kind: .danger, mark: .symbol("exclamationmark.triangle.fill"), title: Text(verbatim: notice.message))
        }
    }
}

private struct InputField: View {
    enum Kind { case email, code }

    var title: String
    @Binding var text: String
    var kind: Kind
    var submit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        TextField(text: $text, prompt: Text(verbatim: title).foregroundColor(.secondary)) { Text(verbatim: title) }
            .textFieldStyle(.plain)
            .connectBody()
            .focused($focused)
            .autocorrectionDisabled()
            #if os(iOS)
            .textContentType(kind == .email ? .emailAddress : .oneTimeCode)
            .keyboardType(kind == .email ? .emailAddress : .numberPad)
            .textInputAutocapitalization(.never)
            #endif
            .onSubmit(submit)
            .padding(.horizontal, Theme.Space.m)
            .frame(minHeight: PrimaryButtonStyle.height)
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.25)))
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            // The code is the only thing to do on its screen. An email is not.
            .onAppear { if kind == .code, !Snapshots.rendering { focused = true } }
    }
}

private struct LinkButton: View {
    var title: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .connectBody()
                .multilineTextAlignment(.leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.accent)
    }
}

private struct BusyLabel: View {
    var text: String
    var busy: Bool

    var body: some View {
        if busy {
            ProgressView().controlSize(.small)
        } else {
            Text(verbatim: text).connectHeadline()
        }
    }
}

private extension View {
    /// The capsule buttons do not show by themselves that they are off.
    func dimmed(_ off: Bool) -> some View { disabled(off).opacity(off ? 0.5 : 1) }

    /// "Copied." for three seconds.
    func forget(_ copied: Binding<Bool>) -> some View {
        task(id: copied.wrappedValue) {
            guard copied.wrappedValue else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { copied.wrappedValue = false }
        }
    }

    // The Mac's sizes on the Mac. On the iPhone this is a screen of its own, so it reads
    // at the system's sizes rather than the Mac's small ones.

    @ViewBuilder func connectTitle() -> some View {
        #if os(iOS)
        font(.title2.weight(.bold))
        #else
        ataLargeTitle()
        #endif
    }

    @ViewBuilder func connectHeadline() -> some View {
        #if os(iOS)
        font(.headline)
        #else
        ataHeadline()
        #endif
    }

    @ViewBuilder func connectBody() -> some View {
        #if os(iOS)
        font(.body)
        #else
        ataBody()
        #endif
    }

    /// Small print, always in the secondary colour.
    @ViewBuilder func connectCaption() -> some View {
        #if os(iOS)
        font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        #else
        ataCallout().foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        #endif
    }
}
