import SwiftUI

/// What "Send recap" sends: the overview, the key points and the next steps of a
/// summary Ata already wrote, as plain text for any app on the share sheet.
enum Recap {
    /// The only campaign on the link, so the site can count visits from recaps.
    /// It says nothing about who sent it or which meeting it was.
    static var signature: String { L("Written with Ata · https://ata.peixotolabs.com/app/?c=recap") }

    /// Empty when the summary has nothing in it to send.
    static func body(summary: String, title: String) -> String {
        let overview = FollowUp.sectionText(summary, heading: L("Overview"))
        let points = FollowUp.sectionBullets(summary, heading: L("Key points"))
        let actions = FollowUp.sectionBullets(summary, heading: L("Action items"))
        guard !overview.isEmpty || !points.isEmpty || !actions.isEmpty else { return "" }
        var blocks = [title]
        if !overview.isEmpty { blocks.append(overview) }
        if !points.isEmpty { blocks.append(([L("Key points") + ":"] + points.map { "- " + $0 }).joined(separator: "\n")) }
        if !actions.isEmpty { blocks.append(([L("Next steps:")] + actions.map { "- " + $0 }).joined(separator: "\n")) }
        return blocks.joined(separator: "\n\n")
    }

    static func message(_ body: String, signed: Bool) -> String {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return signed ? text + "\n\n" + signature : text
    }
}

/// The recap before it goes anywhere: read it, change it, then pick the app.
/// Nothing is sent from here, only handed to the system's share sheet.
struct RecapSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Pref.signRecap) private var signed = true
    @State private var text: String

    init(text: String) { _text = State(initialValue: text) }

    private var message: String { Recap.message(text, signed: signed) }
    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack {
                Text("Check it before you send").ataHeadline()
                Spacer()
                Button("Cancel") { dismiss() }
            }
            TextEditor(text: $text)
                .ataBody()
                .scrollContentBackground(.hidden)
                .padding(Theme.Space.s)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: Theme.Radius.medium))
                .accessibilityLabel(L("Recap"))
                .accessibilityIdentifier("recap-text")
            Toggle(isOn: $signed) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add “Written with Ata”").ataBody()
                    Text(verbatim: Recap.signature).ataCaption().foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("recap-signature")
            HStack {
                Text("Only this text is sent. No audio.").ataCaption().foregroundStyle(.secondary)
                Spacer()
                ShareLink(item: message) { Text("Send recap") }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .disabled(isEmpty)
                    .accessibilityIdentifier("recap-share")
            }
        }
        .padding(Theme.Space.l)
        #if os(macOS)
        .frame(width: 460, height: 440)
        #endif
    }
}
