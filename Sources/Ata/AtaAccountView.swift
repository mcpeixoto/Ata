import AuthenticationServices
import SwiftUI

/// Sign in to an Ata account, or see who is signed in and leave. Drawn on the Mac and the
/// iPhone, and empty in a build without `AtaCloudURL`.
struct AtaAccountView: View {
    @ObservedObject var account: AtaAccount = .shared

    var body: some View {
        if AtaCloud.isConfigured {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                if let notice = account.notice {
                    Banner(kind: .danger, mark: .symbol("exclamationmark.triangle.fill"),
                           title: Text(verbatim: notice.message))
                }
                if let user = account.user {
                    SignedInView(account: account, user: user)
                } else {
                    SignInView(account: account)
                }
            }
        }
    }
}

private struct SignInView: View {
    @ObservedObject var account: AtaAccount
    @State private var email = ""
    @State private var code = ""

    var body: some View {
        Text("Create your Ata account").ataHeadline()
        if let address = account.pendingEmail {
            Text(L("We sent a 6-digit code to %@.", address)).ataCallout()
            TextField("Code", text: $code)
                .textFieldStyle(.roundedBorder)
                #if os(iOS)
                .textContentType(.oneTimeCode)
                .keyboardType(.numberPad)
                #endif
                .onSubmit(verify)
            Button(action: verify) { Text("Sign in") }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(account.busy || code.isEmpty)
            Button("Use another email") {
                code = ""
                account.cancelEmail()
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.accent)
        } else {
            if AtaAccount.appleSignInEntitled {
                SignInWithAppleButton(.continue) { account.prepare($0) } onCompletion: { result in
                    Task { await account.finishApple(result) }
                }
                .frame(height: PrimaryButtonStyle.height)
                .disabled(account.busy)
            }
            TextField("Your email", text: $email)
                .textFieldStyle(.roundedBorder)
                #if os(iOS)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .onSubmit(start)
            Button(action: start) { Text("Continue with email") }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(account.busy || email.isEmpty)
        }
    }

    private func start() {
        code = ""
        Task { await account.startEmail(email) }
    }

    private func verify() { Task { await account.verify(code: code) } }
}

private struct SignedInView: View {
    @ObservedObject var account: AtaAccount
    @ObservedObject private var upload: CloudUpload = .shared
    var user: CloudUser
    @State private var confirmingDelete = false

    var body: some View {
        Text(user.emailHint.map { L("Signed in as %@", $0) } ?? L("Signed in with Apple")).ataCallout()
        if let status = upload.status {
            Text(verbatim: status).ataCaption().foregroundStyle(.secondary)
        }
        HStack(spacing: Theme.Space.m) {
            Button("Sign out") { Task { await account.signOut() } }
            Button("Delete account…", role: .destructive) { confirmingDelete = true }
        }
        .disabled(account.busy)
        .confirmationDialog(Text("Delete your Ata account?"), isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { _ = await account.deleteAccount() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes your account and every meeting text on Ata's server, and disconnects your AI. Meetings on this device are not touched.")
        }
    }
}
