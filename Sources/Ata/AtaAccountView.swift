import AuthenticationServices
import SwiftUI

/// The Ata account on its own: sign in with Apple or an emailed code, then who is signed
/// in, what syncs, signing out and deleting. `ConnectAIView` draws these same pieces as
/// its first step and its footer. Empty in a build without `AtaCloudURL`.
struct AtaAccountView: View {
    var localOption: (() -> Void)?

    var body: some View {
        ConnectAIView(style: .account, localOption: localOption)
    }
}

// MARK: - Signing in

struct AccountSignIn: View {
    /// Claude takes a connector on every plan; ChatGPT only on work plans, so it is not promised here.
    /// The Mac onboarding titles this step "Connect your AI" beside the panel; saying it
    /// twice reads as a glitch. The iPhone step has no title of its own, so it keeps this one.
    static func stepHasItsOwnTitle(_ style: ConnectAIView.Style) -> Bool {
        #if os(macOS)
        style == .onboarding
        #else
        false
        #endif
    }

    static var detail: String {
        L("Ask Claude about any meeting. Ata keeps the text of your meetings in your Ata account, and your AI reads it from there.")
    }


    var state: ConnectAIState
    var style: ConnectAIView.Style = .settings
    var localOption: (() -> Void)?
    var act: (ConnectAIAction) -> Void
    @State private var email = ""

    var body: some View {
        if AccountSignIn.stepHasItsOwnTitle(style) {
            Text(verbatim: AccountSignIn.detail).connectBody().foregroundStyle(.secondary)
        } else {
            ConnectHeading(title: L("Connect your AI"), detail: AccountSignIn.detail)
        }
        AudioPromise()
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            if state.apple {
                AccountAppleButton(act: act)
                Text("or").connectCaption().frame(maxWidth: .infinity)
            }
            ConnectField(title: L("Your email"), text: $email, kind: .email, submit: send)
            AccountNoticeBanner(notice: state.notice)
            if state.apple {
                sendButton.buttonStyle(SecondaryButtonStyle())
            } else {
                sendButton.buttonStyle(PrimaryButtonStyle())
            }
            Text("No password needed. Ata emails you a 6-digit code.").connectCaption()
        }
        .disabled(state.busy)
        if let localOption {
            ConnectLink(title: L("Don't want an account? Connect an AI app on this Mac instead."), action: localOption)
        }
    }

    private var sendButton: some View {
        Button(action: send) { ConnectBusyLabel(text: L("Continue with email"), busy: state.busy) }
            .dimmed(email.isEmpty && !Snapshots.rendering)
    }

    private func send() {
        guard !email.isEmpty else { return }
        act(.sendCode(email))
    }
}

private struct AccountAppleButton: View {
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

struct AccountCode: View {
    var state: ConnectAIState
    var email: String
    var act: (ConnectAIAction) -> Void
    @State private var code = ""

    var body: some View {
        ConnectHeading(title: L("Check your email"), detail: L("We sent a 6-digit code to %@.", email))
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            ConnectField(title: L("Code"), text: $code, kind: .code, submit: verify)
            AccountNoticeBanner(notice: state.notice)
            Button(action: verify) { ConnectBusyLabel(text: L("Continue"), busy: state.busy) }
                .buttonStyle(PrimaryButtonStyle())
                .dimmed(code.isEmpty && !Snapshots.rendering)
            Text("It can take a minute, and it may land in spam. The code works for 10 minutes.").connectCaption()
            ConnectLink(title: L("Send a new code")) {
                code = ""
                act(.sendCode(email))
            }
            ConnectLink(title: L("Use another email")) { act(.otherEmail) }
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

// MARK: - Signed in

struct AccountManage: View {
    var state: ConnectAIState
    var act: (ConnectAIAction) -> Void
    @State private var confirmingDelete = false

    var body: some View {
        Divider()
        if state.stage == .connect {
            row(L("What syncs"), choice) { ConnectLink(title: L("Change")) { act(.change) } }
        }
        row(state.user?.emailHint.map { L("Signed in as %@", $0) } ?? L("Signed in with Apple"),
            L("Signing out stops syncing on this device. What is already in your account stays, and your AI can still read it.")) {
            ConnectLink(title: L("Sign out")) { act(.signOut) }
        }
        AccountNoticeBanner(notice: state.notice)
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
