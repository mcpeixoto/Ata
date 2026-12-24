import SwiftUI

/// One meeting in its own window: listen to it, read the notes and the
/// transcript, and name the people in it.
struct MeetingView: View {
    @EnvironmentObject var store: AppStore
    @StateObject private var model: MeetingModel
    @StateObject private var people = PeopleModel.shared
    @ObservedObject private var proAccess = ProAccess.shared
    @ObservedObject private var account = AtaAccount.shared
    @AppStorage(Pref.cloudSync) private var cloudSync = false

    enum Tab: Hashable { case notes, transcript, people }
    @State private var tab: Tab
    @State private var confirmDelete = false
    @State private var newName = ""
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #endif

    /// The window's height. Only the snapshot renderer asks for a fixed one.
    var height: CGFloat? = nil

    init(model: MeetingModel, tab: Tab? = nil, height: CGFloat? = nil) {
        _model = StateObject(wrappedValue: model)
        let hasNotes = model.summary != nil || !model.notes.isEmpty
        _tab = State(initialValue: tab ?? (hasNotes ? .notes : .transcript))
        self.height = height
    }

    var body: some View {
        Group {
            if let meeting = model.meeting {
                content(meeting)
            } else {
                EmptyState(icon: "trash", title: L("This meeting was deleted."), message: "")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, maxWidth: .infinity, minHeight: 520, maxHeight: .infinity)
        #else
        // A phone screen is narrower than the Mac window's minimum.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #endif
        .frame(height: height)
        .tint(Theme.accent)
        // Only when this meeting changed: a reload reads its whole transcript,
        // and the library changes every few seconds while another one transcribes.
        // The model compares, not a publisher built here: `body` would build a new
        // one each time, it would send the meeting again on subscribing, the
        // reload would change the model, and `body` would run again without end.
        // On iPhone that happened inside one layout pass and froze the app.
        .onReceive(store.$meetings) { all in model.libraryChanged(all.first { $0.id == model.id }) }
        // After the value is stored. `$voices` fires in willSet, so a reload there
        // still read the names from before the change.
        .onChange(of: people.voices) { _, _ in model.reload() }
        .onChange(of: people.redrawsDone) { _, _ in model.reload() }
    }

    private func content(_ meeting: Meeting) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            header(meeting)
            status(meeting)
            PlayerBar(player: model.player,
                      hasAudio: meeting.hasAudio || meeting.hasMergedAudio,
                      fallbackDuration: meeting.duration ?? 0,
                      sharedAudio: model.sharedAudio,
                      waveform: model.waveform,
                      marks: model.moments.map(\.bookmark.ms))
            if let message = model.message {
                Banner(kind: .danger, mark: .symbol("exclamationmark.triangle.fill"),
                       title: Text(verbatim: message),
                       dismiss: { model.message = nil },
                       dismissLabel: L("Dismiss"))
            }
            if let notice = model.notice {
                Banner(kind: .success, mark: .symbol("checkmark.circle.fill"),
                       title: Text(verbatim: notice))
                    .transition(.opacity)
            }
            if let healthWarning = model.healthWarning {
                // Not dismissable: it is a fact about this recording, and it is
                // at the top of its transcript.md too.
                Banner(kind: .warning, mark: .symbol("waveform.slash"),
                       title: Text(verbatim: healthWarning))
            }
            Picker("", selection: $tab) {
                Text("Notes").tag(Tab.notes)
                Text("Transcript").tag(Tab.transcript)
                Text("People").tag(Tab.people)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch tab {
            case .notes:
                ScrollView { NotesTab(model: model, meeting: meeting).padding(.bottom, 12) }
            case .transcript:
                TranscriptTab(model: model)
            case .people:
                ScrollView { PeopleTab(model: model, meeting: meeting).padding(.bottom, 12) }
            }
        }
        .padding(.horizontal, 20)
        #if os(macOS)
        // Room for the window's title bar, which the header sits under.
        .padding(.top, 34)
        #else
        .padding(.top, 4)
        #endif
        .padding(.bottom, 12)
        .animation(.easeInOut(duration: 0.2), value: model.notice)
        .onChange(of: model.renaming, initial: true) { _, on in
            if on { newName = meeting.ownName ?? "" }
        }
        .alert(Text("Name this meeting"), isPresented: $model.renaming) {
            TextField(L("Name"), text: $newName, prompt: Text(verbatim: meeting.defaultTitle))
            Button("Save") {
                model.rename(to: newName)
                store.reload()
                #if os(macOS)
                if let title = model.meeting?.title { WindowManager.shared.retitle(meeting.id, title) }
                #endif
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(verbatim: L("Leave it empty to call it “%@”.", meeting.defaultTitle))
        }
        .confirmationDialog(L("Delete this meeting?"), isPresented: $confirmDelete) {
            Button(Self.deleteButton, role: .destructive) {
                if store.delete(meeting) {
                    WindowManager.shared.closeMeeting(meeting.id)
                }
            }
        } message: {
            Text(Self.deleteMessage)
        }
    }

    /// The Mac moves the folder to the Finder's Trash, where you can get it back.
    /// An iPhone has no Trash you can open, so the same call just hides the folder
    /// inside Ata's own container — promising it back would be a lie. The list
    /// screen says it this way too.
    private static var deleteButton: String {
        #if os(iOS)
        return L("Delete")
        #else
        return L("Move to Trash")
        #endif
    }

    /// Two lines once the iPhone's text is large enough that one line is crushed
    /// by the buttons beside it. The Mac has no text-size setting.
    private var titleLines: Int {
        #if os(iOS)
        dynamicTypeSize.isAccessibilitySize ? 2 : 1
        #else
        1
        #endif
    }

    private static var deleteMessage: String {
        #if os(iOS)
        return CloudLibrary.isActive
            ? L("The recording, the transcript and your notes are deleted from iCloud, on every device.")
            : L("The recording, the transcript and your notes are deleted from this iPhone.")
        #else
        return L("The whole folder goes to the Trash, so you can still get it back from there.")
        #endif
    }

    // MARK: Header

    /// "Invited: Rita Alves, João Dias and 3 others", or nil when the meeting
    /// did not come from a calendar event.
    static func invited(_ event: MeetingEvent?) -> String? {
        guard let event else { return nil }
        let others = event.others
        guard !others.isEmpty else { return nil }
        let shown = others.prefix(4).map(\.name).joined(separator: ", ")
        // `attendeeTotal` counts everyone on the invitation, you included, and
        // only exists when the list was cut short.
        let total = (event.attendeeTotal ?? event.attendees.count) - (event.attendees.count - others.count)
        let hidden = max(0, total - min(4, others.count))
        guard hidden > 0 else { return L("Invited: %@", shown) }
        return L("Invited: %@ and %d others", shown, hidden)
    }

    private func header(_ meeting: Meeting) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                Button { model.renaming = true } label: {
                    Text(meeting.title).ataLargeTitle().lineLimit(titleLines).multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                .disabled(meeting.isPlaceholder)
                .help(L("Rename…"))
                .accessibilityAddTraits(.isHeader)
                .accessibilityHint(Text("Rename…"))
                Spacer(minLength: Theme.Space.s)
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                CategoryChip(category: meeting.categoryValue) { c in
                    model.setCategory(c)
                    store.reload()
                }
                shareMenu(meeting)

                #if os(macOS)
                Menu {
                    Button("Copy transcript") { model.copyTranscript() }
                        .disabled(meeting.existingTranscriptURL == nil)
                    Button("Copy notes") { model.copyNotes() }
                        .disabled(model.summary == nil && model.notes.isEmpty)
                    Divider()
                    Button("Ask Claude about this meeting") { model.askClaude(connected: Self.claudeReadsMeetings) }
                        .disabled(!model.hasDigest)
                    Button("Copy for ChatGPT") { model.copyForChatGPT() }
                        .disabled(!model.hasDigest)
                    Divider()
                    documentExportButtons()
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L("Copy"))
                .accessibilityLabel(L("Copy"))

                toolbarButton("arrow.down.doc", help: L("Save as MP3…")) { model.exportMP3() }
                    .disabled(!(meeting.hasAudio || meeting.hasMergedAudio) || model.exporting)
                toolbarButton("folder", help: Self.revealTitle) {
                    Platform.actions.reveal(meeting.dir)
                }
                #endif

                Menu {
                    #if os(iOS)
                    // A phone header has room for three controls, not six: what
                    // the Mac keeps as buttons lives here instead.
                    Button("Copy transcript", systemImage: "doc.on.doc") { model.copyTranscript() }
                        .disabled(meeting.existingTranscriptURL == nil)
                    Button("Copy notes", systemImage: "note.text") { model.copyNotes() }
                        .disabled(model.summary == nil && model.notes.isEmpty)
                    Button("Copy for ChatGPT", systemImage: "doc.on.clipboard") { model.copyForChatGPT() }
                        .disabled(!model.hasDigest)
                    documentExportButtons()
                    Button(L("Save as MP3…"), systemImage: "arrow.down.doc") { model.exportMP3() }
                        .disabled(!(meeting.hasAudio || meeting.hasMergedAudio) || model.exporting)
                    Button(Self.revealTitle, systemImage: "folder") { Platform.actions.reveal(meeting.dir) }
                    Divider()
                    #endif
                    Button("Rename…") { model.renaming = true }
                        .disabled(meeting.isPlaceholder)
                    Button(Self.transcriptTitle) {
                        if let url = meeting.existingTranscriptURL { Platform.actions.open(url) }
                    }
                    .disabled(meeting.existingTranscriptURL == nil)
                    TranscribeAgainMenu(meeting: meeting)
                    if FileManager.default.fileExists(atPath: meeting.versionsDir.path) {
                        Button("Show earlier versions") { Platform.actions.open(meeting.versionsDir) }
                    }
                    cloudToggle(meeting)
                    Divider()
                    Button("Delete…", role: .destructive) { confirmDelete = true }
                        .disabled(!store.canDelete(meeting))
                        .savingAudioHelp(store.isSavingAudio(meeting.id))
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L("More"))
                .accessibilityLabel(L("More"))
            }
                #if os(iOS)
                .font(.system(size: 17))
                #else
                .font(.system(size: 14))
                #endif
                .foregroundStyle(.secondary)
            }
            Text(meeting.subtitle).ataCallout().foregroundStyle(.secondary)
            if model.participants.count > 1 {
                ChipWrap(spacing: Theme.Space.xs) {
                    ForEach(model.participants, id: \.self) { name in
                        ParticipantChip(name: name)
                    }
                }
            }
            // Who was asked, as against who Ata heard. Worth saying
            // separately: the difference is often the point.
            if let invited = Self.invited(meeting.event) {
                Text(invited)
                    .ataFont(11).ataFaint().lineLimit(2)
            }
        }
    }

        /// This one meeting in or out of the account, whatever the setting says.
    @ViewBuilder
    private func cloudToggle(_ meeting: Meeting) -> some View {
        if AtaCloud.isConfigured, account.user != nil, cloudSync, CloudMeetingPayload.eligible(meeting) {
            Toggle("Sync to my Ata account", isOn: Binding(
                get: {
                    CloudScope.includes(meeting, scope: Pref.d.string(forKey: Pref.cloudScope) ?? CloudScope.all,
                                        categories: Pref.d.stringArray(forKey: Pref.cloudCategories) ?? [])
                },
                set: { on in
                    model.setCloud(on)
                    store.reload()
                }))
        }
    }

    #if os(macOS)
    /// Asked when the menu item is used, not while drawing: it reads Claude's settings file.
    private static var claudeReadsMeetings: Bool {
        UserDefaults.standard.bool(forKey: Pref.agentAccess)
            && AgentInstall.state(of: .claudeDesktop, in: .live) == .connected
    }
    #endif

    /// Pro exports the notes, the summary and the transcript. A free user sees the
    /// lock and the tap opens the paywall; the file is not written.
    private var documentsUnlocked: Bool {
        proAccess.isPro && ProGate.allows(.documentExport)
    }

    @ViewBuilder
    private func documentExportButtons() -> some View {
        Button("Export text (.txt)…", systemImage: "doc.plaintext") { model.exportText() }
            .disabled(model.lines.isEmpty)
        // A coarse transcript has no time per sentence, so subtitles would not follow the voice.
        Button("Export subtitles (.srt)…", systemImage: "captions.bubble") { model.exportSubtitles() }
            .disabled(model.lines.isEmpty || model.coarse)
        exportPDFButton()
        exportWordButton()
    }

    private func exportPDFButton() -> some View {
        let unlocked = documentsUnlocked
        return Button("Export PDF…", systemImage: unlocked ? "doc.richtext" : "lock.fill") {
            if ProGate.lockedTap(.documentExport, isPro: ProGate.allows(.documentExport)) {
                model.exportPDF()
            }
        }
    }

    private func exportWordButton() -> some View {
        let unlocked = documentsUnlocked
        return Button("Export Word…", systemImage: unlocked ? "doc.text" : "lock.fill") {
            if ProGate.lockedTap(.documentExport, isPro: ProGate.allows(.documentExport)) {
                model.exportWord()
            }
        }
    }

    /// AirDrop, Mail, Messages and the rest, for the audio, the transcript or the notes.
    private func shareMenu(_ meeting: Meeting) -> some View {
        Menu {
            if let audio = model.sharedAudio {
                ShareLink(item: audio) { Label("Audio (MP3)", systemImage: "waveform") }
            } else if model.preparingAudio {
                Text("Preparing the audio…")
            }
            if let transcript = model.sharedTranscript {
                ShareLink(item: transcript) { Label("Transcript", systemImage: "doc.text") }
            }
            if !model.notesText.isEmpty {
                ShareLink(item: model.notesText) { Label("Notes", systemImage: "note.text") }
            }
            if let audio = model.sharedAudio, let transcript = model.sharedTranscript {
                ShareLink(items: [audio, transcript]) {
                    Label("Audio and transcript", systemImage: "square.stack")
                }
            }
            Divider()
            documentExportButtons()
        } label: {
            Image(systemName: "square.and.arrow.up")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("Share"))
        .accessibilityLabel(L("Share"))
        .disabled(model.sharedAudio == nil && !model.preparingAudio && model.sharedTranscript == nil
                  && model.notesText.isEmpty)
    }

    private static var revealTitle: String {
        #if os(iOS)
        return L("Show in Files")
        #else
        return L("Show in Finder")
        #endif
    }

    /// On iPhone this opens the Files app, not an editor.
    private static var transcriptTitle: String {
        #if os(iOS)
        return L("Show transcript in Files")
        #else
        return L("Open transcript in your editor")
        #endif
    }

    private func toolbarButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 26, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    @ViewBuilder
    private func status(_ meeting: Meeting) -> some View {
        switch meeting.status {
        case .pending:
            statusRow(meeting.error ?? store.queueReason(for: meeting) ?? L("Waiting to be transcribed…"), progress: nil)
        case .transcribing:
            #if os(macOS)
            if store.transcribingID == meeting.id {
                HStack(spacing: 8) {
                    LiveProgressBar().frame(width: 120)
                    TranscribeStatus().ataFont(11)
                    Spacer()
                }
            } else {
                statusRow(L("Transcribing…"), progress: nil)
            }
            #else
            statusRow(store.transcribingID == meeting.id
                      ? (store.transcribeStage?.label ?? L("Transcribing…"))
                      : L("Transcribing…"),
                      progress: store.transcribingID == meeting.id ? store.transcribeProgress : nil)
            #endif
        case .failed:
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                #if os(iOS)
                Text(meeting.error ?? L("Failed")).ataFont(11).fixedSize(horizontal: false, vertical: true)
                #else
                Text(meeting.error ?? L("Failed")).ataFont(11).lineLimit(2)
                #endif
                Spacer()
                if meeting.hasAudio {
                    Button("Try again") { store.retry(meeting) }.controlSize(.small)
                }
            }
        case .recording:
            statusRow(L("Recording…"), progress: nil)
        case .done:
            EmptyView()
        }
    }

    private func statusRow(_ text: String, progress: Double?) -> some View {
        HStack(spacing: 8) {
            if let progress {
                ProgressView(value: progress).frame(width: 120)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(text).ataFont(11).foregroundStyle(.secondary)
            Spacer()
        }
    }
}

// MARK: - Player

/// The meeting's category, and the menu that changes it.
struct CategoryChip: View {
    let category: MeetingCategory?
    let set: (MeetingCategory?) -> Void

    var body: some View {
        Menu {
            Picker("Category", selection: Binding(get: { category }, set: set)) {
                ForEach(MeetingCategory.allCases) { c in
                    Label(c.name, systemImage: c.symbol).tag(Optional(c))
                }
                Text("None").tag(MeetingCategory?.none)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: category?.symbol ?? "tag")
                Text(category?.name ?? L("Category"))
            }
            .ataFont(11, weight: .medium)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.primary.opacity(category == nil ? 0.05 : 0.09)))
            .foregroundStyle(category == nil ? .secondary : .primary)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("Work or personal"))
    }
}

/// All, Work, Personal: the filter over the meeting lists and Insights,
/// stored under `Pref.categoryFilter` ("" is all).
struct CategoryFilterPicker: View {
    @Binding var selection: String

    var body: some View {
        Picker("Show", selection: $selection) {
            Text("All").tag("")
            ForEach(MeetingCategory.allCases) { c in
                Text(c.name).tag(c.rawValue)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

/// Same capsule as `CategoryTagView`: a name Ata heard in this meeting.
private struct ParticipantChip: View {
    let name: String

    var body: some View {
        Text(name)
            .ataFont(9, weight: .semibold)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
            .foregroundStyle(.secondary)
    }
}

/// Wraps participant chips when the header is narrower than one line.
private struct ChipWrap: Layout {
    var spacing: CGFloat = Theme.Space.xs

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .greatestFiniteMagnitude
        let laid = rows(maxWidth: maxWidth, subviews: subviews)
        let height = laid.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, laid.count - 1))
        let contentWidth = laid.map(\.width).max() ?? 0
        return CGSize(width: maxWidth.isFinite ? maxWidth : contentWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let laid = rows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        var index = 0
        for row in laid {
            var x = bounds.minX
            for size in row.sizes {
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
                index += 1
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var sizes: [CGSize] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var laid: [Row] = []
        var row = Row()
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            let next = row.sizes.isEmpty ? size.width : row.width + spacing + size.width
            if next > maxWidth, !row.sizes.isEmpty {
                laid.append(row)
                row = Row()
            }
            row.sizes.append(size)
            row.width = row.sizes.count == 1 ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
        }
        if !row.sizes.isEmpty { laid.append(row) }
        return laid
    }
}

/// A meeting's category in a list row: a small tag, nothing when it has none.
struct CategoryTagView: View {
    let category: MeetingCategory?

    var body: some View {
        if let category {
            Text(category.name)
                .ataFont(9, weight: .semibold)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.primary.opacity(0.08)))
                .foregroundStyle(.secondary)
        }
    }
}

private struct PlayerBar: View {
    @ObservedObject var player: MeetingPlayer
    let hasAudio: Bool
    let fallbackDuration: Double
    /// The meeting as an MP3 named after it, once ready: dragged out of the
    /// player into Mail, Slack or Finder.
    let sharedAudio: URL?
    /// You and the others over time; nil while it is being computed.
    let waveform: Waveform?
    /// Moments marked while recording, in ms.
    var marks: [Int] = []

    private var duration: Double { player.duration > 0 ? player.duration : fallbackDuration }

    var body: some View {
        Card {
            if hasAudio {
                HStack(spacing: 12) {
                    skipButton("gobackward.15", by: -15)
                    PlayButton(size: .large, tint: AnyShapeStyle(Theme.brand),
                               playing: player.isPlaying, action: { player.toggle() })
                        .help(player.isPlaying ? L("Pause") : L("Play the meeting"))
                        .accessibilityLabel(player.isPlaying ? L("Pause") : L("Play the meeting"))
                    skipButton("goforward.15", by: 15)

                    VStack(spacing: 2) {
                        WaveformView(waveform: waveform, duration: duration, time: min(player.time, duration),
                                     marks: marks) {
                            player.seek(to: $0)
                        }
                        .disabled(!player.loaded)
                        HStack {
                            Text(Self.clock(player.time)).monospacedDigit()
                            Spacer()
                            Text(verbatim: "-" + Self.clock(max(0, duration - player.time))).monospacedDigit()
                        }
                        .ataFont(10).foregroundStyle(.secondary)
                    }

                    Menu {
                        ForEach(MeetingPlayer.rates, id: \.self) { rate in
                            Button(Self.rateText(rate)) { player.rate = rate }
                        }
                    } label: {
                        Text(Self.rateText(player.rate)).ataFont(11, weight: .semibold).monospacedDigit()
                    }
                    .menuStyle(.button)
                .buttonStyle(.borderless)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(L("Playback speed"))
                    .accessibilityLabel(L("Playback speed"))
                    .accessibilityValue(Self.rateText(player.rate))

                    if let sharedAudio {
                        Image(systemName: "arrow.up.doc")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                            .onDrag { NSItemProvider(contentsOf: sharedAudio) ?? NSItemProvider() }
                            .help(L("Drag the MP3 into another app"))
                            .accessibilityLabel(L("Drag the MP3 into another app"))
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "speaker.slash").foregroundStyle(.secondary)
                    Text("The audio of this meeting was not kept.")
                        .ataFont(12).foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
    }

    private func skipButton(_ symbol: String, by seconds: Double) -> some View {
        Button { player.skip(by: seconds) } label: {
            Image(systemName: symbol).ataFont(15)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .disabled(!player.loaded)
        .help(seconds < 0 ? L("Back 15 seconds") : L("Forward 15 seconds"))
        .accessibilityLabel(seconds < 0 ? L("Back 15 seconds") : L("Forward 15 seconds"))
    }

    static func clock(_ seconds: Double) -> String {
        Transcriber.timestamp(Int(seconds.isFinite ? seconds * 1000 : 0))
    }

    static func rateText(_ rate: Float) -> String {
        String(format: "%g×", rate)
    }
}

// MARK: - Notes

private struct NotesTab: View {
    @ObservedObject var model: MeetingModel
    let meeting: Meeting
    @State private var showRecap = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(L("Summary"))
                summary
            }
            if !model.moments.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    SectionLabel(L("Moments you marked"))
                    ForEach(model.moments) { moment in
                        MomentRow(moment: moment, playable: meeting.hasAudio || meeting.hasMergedAudio) {
                            model.play(moment)
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(L("Your notes"))
                Card(padding: Theme.Space.s) {
                    TextEditor(text: $model.notes)
                        .ataFont(13)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 160)
                        .onChange(of: model.notes) { model.notesChanged() }
                        // Typing over notes that haven't arrived would hide the other device's.
                        .disabled(model.notesDownloading)
                }
                if model.notesDownloading {
                    Label("Downloading from iCloud…", systemImage: "icloud.and.arrow.down")
                        .ataFont(10).foregroundStyle(.secondary)
                } else {
                    Text("Saved as notes.md in the meeting folder, next to the transcript.")
                        .ataFont(10).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var summaryActions: some View {
        if !model.recapText.isEmpty {
            Button { showRecap = true } label: {
                Label("Send recap", systemImage: "paperplane")
            }
            .controlSize(.small)
            .accessibilityIdentifier("send-recap")
        }
        Button { model.copyFollowUp() } label: {
            Label("Copy follow-up draft", systemImage: "envelope")
        }
        .controlSize(.small)
        // On the iPhone too: the paywall there sells "your own summary
        // formats", and this menu is the only place one is used.
        if AppleModel.isAvailable {
            rewriteMenu
        }
    }

    @ViewBuilder
    private var summary: some View {
        if let summary = model.summary {
            SummaryText(summary: summary)
            // Side by side where they fit, stacked on an iPhone or in large type.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.Space.s) { summaryActions }
                VStack(alignment: .leading, spacing: Theme.Space.s) { summaryActions }
            }
            .sheet(isPresented: $showRecap) { RecapSheet(text: model.recapText) }
        } else if model.writingNotes {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Writing notes…").ataFont(12).foregroundStyle(.secondary)
            }
        } else if model.hasStoredTranscript {
            VStack(alignment: .leading, spacing: 8) {
                Text("No summary yet. Ata can write one, with the key points.")
                    .ataFont(12).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if AppleModel.isAvailable {
                    #if os(iOS)
                    Button("Write notes on this iPhone") { Task { await model.writeNotes() } }
                    Text("Written on this iPhone by Apple Intelligence.")
                        .ataFont(10).foregroundStyle(.secondary)
                    #else
                    Button("Write notes on this Mac") { Task { await model.writeNotes() } }
                    Text("Written on this Mac by Apple Intelligence.")
                        .ataFont(10).foregroundStyle(.secondary)
                    #endif
                } else {
                    if let reason = AppleModel.unavailableReason {
                        Text(reason)
                            .ataFont(11).foregroundStyle(Theme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    #if os(macOS)
                    Button("Turn on Apple Intelligence") { SetupModel.openAppleIntelligence() }
                    #else
                    Button("Open Settings") { WindowManager.shared.showSettings() }
                    #endif
                }
            }
        } else {
            Text(meeting.status == .done
                 ? L("This meeting was transcribed before Ata could add notes to it. Transcribe it again to get a summary.")
                 : L("Notes appear here once the meeting is transcribed."))
                .ataFont(12).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Built-in templates, then the user's. A free user sees the lock and the
    /// paywall; choosing one never reaches a custom prompt.
    private var rewriteMenu: some View {
        let custom = TemplateLibrary.load(from: Paths.supportDir).filter { !TemplateExample.isExample($0) }
        let unlocked = ProGate.allows(.customTemplates)
        return Menu("Rewrite summary with") {
            ForEach(SummaryTemplate.allCases) { template in
                Button {
                    Task { await model.writeNotes(choice: .builtIn(template)) }
                } label: {
                    Text(verbatim: template.title)
                }
            }
            if !custom.isEmpty {
                Divider()
                ForEach(custom) { template in
                    Button {
                        if ProGate.lockedTap(.customTemplates, isPro: unlocked) {
                            Task { await model.writeNotes(choice: .custom(template)) }
                        }
                    } label: {
                        if unlocked {
                            Text(verbatim: template.name)
                        } else {
                            Label { Text(verbatim: template.name) } icon: { Image(systemName: "lock.fill") }
                        }
                    }
                }
            }
        }
        .disabled(model.writingNotes)
        .controlSize(.small)
        .fixedSize()
    }
}

/// The summary, list items hanging-indented: a wrapped action item lines up
/// under its own text, not under the bullet.
private struct SummaryText: View {
    let summary: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(MeetingNotes.lines(summary).enumerated()), id: \.offset) { _, line in
                if let marker = line.marker {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: marker)
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 10, alignment: .leading)
                        Text(line.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, CGFloat(line.level) * 16)
                } else if line.text.characters.isEmpty {
                    Color.clear.frame(height: 4)
                } else {
                    Text(line.text)
                }
            }
        }
        .ataFont(13)
        .lineSpacing(3)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// One marked moment: its time, what was being said, and its note. Clicking plays from there.
private struct MomentRow: View {
    let moment: MeetingModel.Moment
    let playable: Bool
    let play: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: play) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "bookmark.fill").ataFont(10).foregroundStyle(Theme.moment)
                Text(verbatim: Transcriber.timestamp(moment.bookmark.ms))
                    .ataFont(11, weight: .semibold).monospacedDigit().foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    if let line = moment.line {
                        Text(Self.said(line))
                            .ataFont(12)
                            .lineLimit(2)
                    } else if moment.bookmark.note == nil {
                        Text("The transcript will show what was said here.")
                            .ataFont(12).foregroundStyle(.secondary)
                    }
                    if let note = moment.bookmark.note {
                        Text(verbatim: note).ataFont(11).italic().foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if playable && hover {
                    Image(systemName: "play.fill").ataFont(10).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous)
                .fill(Color.primary.opacity(hover && playable ? 0.06 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!playable)
        .onHover { hover = $0 }
        .help(playable ? L("Play from here") : "")
    }

    /// "Name: what they said", the name in bold.
    private static func said(_ line: MeetingModel.Line) -> AttributedString {
        var name = AttributedString(line.name + ": ")
        name.inlinePresentationIntent = .stronglyEmphasized
        return name + AttributedString(line.text)
    }
}

// MARK: - Transcript

private struct TranscriptTab: View {
    @ObservedObject var model: MeetingModel
    @State private var query = ""

    private var shown: [MeetingModel.Line] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return model.lines }
        return model.lines.filter { $0.text.localizedCaseInsensitiveContains(q) || $0.name.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.lines.isEmpty {
                SearchField(label: L("Search"), prompt: L("Search the transcript"), text: $query)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(shown) { line in
                                let current = model.cursor?.line == line.id
                                LineRow(line: line, word: current ? model.cursor?.word : nil,
                                        current: current, coarse: model.coarse)
                                    .equatable()
                                    .id(line.id)
                            }
                            if shown.isEmpty {
                                Text("Nothing in this transcript matches.")
                                    .ataFont(12).foregroundStyle(.secondary).padding(.top, 8)
                            }
                        }
                        .padding(.bottom, 12)
                    }
                    .onChange(of: model.cursor?.line) { _, id in
                        guard model.playing, query.isEmpty, let id else { return }
                        withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(id, anchor: .center) }
                    }
                }
                // Every word and timestamp is an ata-seek link: clicking one plays from there.
                .environment(\.openURL, OpenURLAction { url in
                    guard let ms = SeekLink.ms(url) else { return .systemAction }
                    MainActor.assumeIsolated { model.play(fromMs: ms) }
                    return .handled
                })
            } else if let markdown = model.markdown {
                ScrollView {
                    Text(markdown)
                        .ataFont(13)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 12)
                }
            } else if model.transcriptDownloading {
                Label("Downloading from iCloud…", systemImage: "icloud.and.arrow.down")
                    .ataFont(12).foregroundStyle(.secondary)
                Spacer()
            } else {
                Text("The transcript appears here once the meeting is transcribed.")
                    .ataFont(12).foregroundStyle(.secondary)
                Spacer()
            }
        }
    }
}

/// One block of the transcript. Equatable, so only the line being heard redraws
/// as playback moves from word to word.
private struct LineRow: View, Equatable {
    let line: MeetingModel.Line
    /// The word being heard, when this is the current line.
    let word: Int?
    let current: Bool
    let coarse: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if !coarse {
                Text(Self.timestamp(line))
                    .ataFont(11, design: .monospaced)
                    .tint(current ? Theme.accent : Color.secondary)
                    .help(L("Play from here"))
                    .frame(width: 52, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(line.name)
                    .ataFont(11, weight: .semibold)
                    .foregroundStyle(line.speaker == Speakers.me ? Theme.meTint : Theme.othersTint)
                Text(Self.text(line, word: word, linked: !coarse))
                    .ataFont(13)
                    .tint(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous)
            .fill(current ? Theme.accent.opacity(0.08) : Color.clear))
    }

    static func timestamp(_ line: MeetingModel.Line) -> AttributedString {
        var a = AttributedString(Transcriber.timestamp(line.start))
        a.link = SeekLink.url(ms: line.start)
        return a
    }

    /// The line as links, one per word. While it plays, the word being heard is
    /// highlighted and the words still to come are dimmed, like lyrics.
    static func text(_ line: MeetingModel.Line, word: Int?, linked: Bool) -> AttributedString {
        guard linked, !line.words.isEmpty else { return AttributedString(line.text) }
        var out = AttributedString()
        for (i, w) in line.words.enumerated() {
            if i > 0 { out.append(AttributedString(" ")) }
            var a = AttributedString(w.text)
            a.link = SeekLink.url(ms: w.start)
            if let word {
                if i == word {
                    a.backgroundColor = Theme.accent.opacity(0.3)
                } else if i > word {
                    a.foregroundColor = Color.secondary
                }
            }
            out.append(a)
        }
        return out
    }
}

// MARK: - People

private struct PeopleTab: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var model: MeetingModel
    let meeting: Meeting
    @AppStorage(Pref.recogniseVoices) private var recognise = true
    @StateObject private var people = PeopleModel.shared
    @State private var merging: MeetingModel.Speaker?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.speakers.isEmpty {
                empty
            } else {
                Text("Name a voice once and every transcript uses the name, this one included.")
                    .ataFont(11).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 2) {
                    ForEach(model.speakers) { speaker in
                        SpeakerRow(model: model, speaker: speaker) { merging = speaker }
                    }
                }
                .padding(6)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous).fill(Color.primary.opacity(0.045)))
            }
        }
        .sheet(item: $merging) { speaker in
            if let voice = speaker.voice {
                SamePersonPicker(people: people, source: voice, fills: true, merge: { target in
                    model.merge(speaker, into: target)
                    merging = nil
                }, cancel: { merging = nil })
                .padding(16)
                #if os(macOS)
                .frame(width: 380, height: 520)
                #else
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                #endif
            }
        }
    }

    private static var voicesPitch: String {
        if CloudLibrary.isActive {
            return L("Ata can tell the other participants apart and learn their voices across meetings. Fingerprints stay in your iCloud, with your meetings.")
        }
        #if os(iOS)
        return L("Ata can tell the other participants apart and learn their voices across meetings. Fingerprints stay on this iPhone.")
        #else
        return L("Ata can tell the other participants apart and learn their voices across meetings. Fingerprints stay on this Mac.")
        #endif
    }

    private var empty: some View {
        VStack(spacing: 10) {
            if !recognise {
                EmptyState(icon: "person.wave.2.fill", title: L("Know who said what"), message: Self.voicesPitch)
                if Diarization.isSupported {
                    Button(L("Turn on voice recognition")) { recognise = true }
                        .buttonStyle(.borderedProminent)
                } else {
                    Text("Needs macOS 15 or later.")
                        .ataFont(11, weight: .semibold).foregroundStyle(Theme.warning)
                }
            } else {
                EmptyState(icon: "person.wave.2.fill",
                           title: L("No voices for this meeting yet"),
                           message: L("Voices are found while a meeting is transcribed. This one was transcribed before voice recognition was on, or there was no speech to tell apart."))
            }
            if recognise, meeting.hasAudio, meeting.status == .done || meeting.status == .failed {
                Button("Transcribe again to find the voices") { store.retry(meeting) }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal, 12)
    }
}

private struct SpeakerRow: View {
    @ObservedObject var model: MeetingModel
    @StateObject private var people = PeopleModel.shared
    let speaker: MeetingModel.Speaker
    let merge: () -> Void
    @State private var name = ""
    @State private var editing = false
    @FocusState private var focused: Bool
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var wrapsActions: Bool { dynamicTypeSize.isAccessibilitySize }
    #else
    private var wrapsActions: Bool { false }
    #endif

    private var named: Bool { speaker.voice?.name != nil }

    /// This row is you — and Ata only guessed so, because the voice under it is
    /// not marked as yours. Saying "This is me" once settles it for good.
    private var guessedYou: Bool {
        speaker.label == Speakers.me && speaker.voice?.isMe == false
    }

    /// You, as the library already knows you: nothing to confirm or correct.
    private var knownYou: Bool {
        speaker.label == Speakers.me && (speaker.voice == nil || speaker.voice?.isMe == true)
    }

    /// The play button for your own row uses the same colour as "you" everywhere else.
    private var isYou: Bool {
        speaker.label == Speakers.me || speaker.voice?.isMe == true
    }

    var body: some View {
        Group {
            if wrapsActions {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        playButton
                        labels
                    }
                    actions
                }
            } else {
                HStack(spacing: 8) {
                    playButton
                    labels
                    Spacer(minLength: 4)
                    actions
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .opacity(speaker.voice?.isExcluded == true ? 0.55 : 1)
    }

    private var playButton: some View {
        PlayButton(size: .regular,
                   tint: isYou ? AnyShapeStyle(Theme.me) : AnyShapeStyle(Theme.brand),
                   playing: false,
                   enabled: speaker.sampleStart != nil) { model.play(speaker) }
            .help(L("Play where they speak longest"))
            .accessibilityLabel(L("Play where they speak longest"))
    }

    private var labels: some View {
        VStack(alignment: .leading, spacing: 3) {
            if !editing {
                Text(speaker.name).ataFont(12, weight: .semibold).lineLimit(1)
            }
            if speaker.voice != nil, speaker.label != Speakers.me, !named || editing {
                TextField(L("Name"), text: $name, prompt: Text(L("Type their name…")))
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .ataFont(11)
                    .focused($focused)
                    .onSubmit { save() }
                    .onExitCommand { editing = false; name = "" }
                    .onChange(of: focused) { _, isFocused in
                        // Escape is a no-op on iPhone. Leaving the field blank ends the edit.
                        guard !isFocused else { return }
                        #if os(iOS)
                        if editing, name.trimmingCharacters(in: .whitespaces).isEmpty {
                            editing = false
                            name = ""
                        }
                        #endif
                    }
            }
            Text(detail).ataFont(10).foregroundStyle(.secondary).lineLimit(wrapsActions ? 2 : 1)
        }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 8) {
            #if os(iOS)
            if editing {
                Button(L("Cancel")) {
                    name = ""
                    editing = false
                    focused = false
                }
                .controlSize(.small)
            }
            #endif
            if !name.trimmingCharacters(in: .whitespaces).isEmpty {
                Button(L("Save")) { save() }.controlSize(.small)
            } else if named, !editing, speaker.label != Speakers.me {
                Button(L("Rename…")) {
                    name = speaker.voice?.name ?? ""
                    editing = true
                    focused = true
                }
                .controlSize(.small)
            }
            if let voice = speaker.voice {
                let others = people.voices.filter { $0.id != voice.id && $0.name != nil }
                if !others.isEmpty, speaker.label != Speakers.me {
                    Button(action: merge) {
                        Image(systemName: "person.2")
                    }
                    .buttonStyle(.borderless)
                    .fixedSize()
                    .help(L("Same person as"))
                    .accessibilityLabel(L("Same person as"))
                }
                Menu {
                    Button(voice.isMe ? L("Not me") : L("This is me")) {
                        model.setMe(speaker, !voice.isMe)
                    }
                    if speaker.label != Speakers.me {
                        if voice.name == nil {
                            Button(voice.isDismissed ? L("Ask again") : L("Don't ask about this voice")) {
                                model.dismiss(speaker, !voice.isDismissed)
                            }
                        }
                        Button(voice.isExcluded ? L("Put back in transcripts") : L("Leave out of transcripts")) {
                            model.exclude(speaker, !voice.isExcluded)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L("More"))
                .accessibilityLabel(L("More"))
            }
        }
    }

    private var detail: String {
        if speaker.voice?.isExcluded == true { return L("Left out of transcripts") }
        let minutes = Int((speaker.seconds / 60).rounded())
        let talked = minutes < 1 ? L("<1 min") : L("%d min", minutes)
        if guessedYou { return L("Talked for %@ · Ata's guess at which voice is yours", talked) }
        if knownYou { return L("Talked for %@ · you", talked) }
        guard let voice = speaker.voice else {
            // No fingerprint: they spoke, but not long enough for Ata to learn
            // their voice, so there is nothing to name or carry to the next meeting.
            return L("Talked for %@ · too brief to learn this voice", talked)
        }
        guard voice.meetings > 1 else { return L("Talked for %@", talked) }
        return L("Talked for %@ · in %d meetings", talked, voice.meetings)
    }

    private func save() {
        model.rename(speaker, to: name)
        name = ""
        editing = false
    }
}

// MARK: - Shared

/// "Transcribe again" and "Transcribe again with…", for the row's context
/// menu and the meeting window's menu.
struct TranscribeAgainMenu: View {
    let meeting: Meeting
    /// Not an environment object: context menus don't always carry the environment.
    private var store: AppStore { AppStore.shared }

    var body: some View {
        if meeting.hasAudio && meeting.status != .transcribing && meeting.status != .recording {
            Button("Transcribe again") { store.retry(meeting) }
                .disabled(!store.canRetry(meeting))
                .savingAudioHelp(store.isSavingAudio(meeting.id))
            #if os(iOS)
            // The phone has one engine, Apple's, on the device, so there is no
            // engine to choose — but a transcript in the wrong language is the
            // usual reason to run one again, and that it can do.
            Menu("Transcribe again in") {
                ForEach(Pref.languageChoices, id: \.code) { choice in
                    Button(choice.name) {
                        store.retry(meeting, with: TranscribeOverride(engine: Engine.apple.rawValue,
                                                                      model: AppleSpeechEngine.modelID,
                                                                      language: choice.code))
                    }
                }
            }
            .disabled(!store.canRetry(meeting))
            #endif
        }
    }
}

extension View {
    /// Why Delete and Transcribe again are greyed out: the audio is still being saved.
    @ViewBuilder
    func savingAudioHelp(_ on: Bool) -> some View {
        if on {
            help(L("Ata is still saving this meeting's audio."))
        } else {
            self
        }
    }
}

/// The meeting's loudness over time, mirrored: the others above the line, you
/// below. What has been played is solid; click or drag anywhere to jump there.
struct WaveformView: View {
    let waveform: Waveform?
    let duration: Double
    let time: Double
    /// Moments marked while recording, in ms: drawn as flags over the lanes.
    var marks: [Int] = []
    let seek: (Double) -> Void
    @State private var hover: CGFloat?

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                let mid = size.height / 2
                guard let waveform, waveform.count > 0, duration > 0 else {
                    context.fill(Path(CGRect(x: 0, y: mid - 0.5, width: size.width, height: 1)),
                                 with: .color(Color.primary.opacity(0.15)))
                    return
                }
                let step: CGFloat = 3
                let columns = max(1, Int(size.width / step))
                let played = size.width * CGFloat(time / duration)
                let msPerColumn = duration * 1000 / Double(columns)
                for c in 0..<columns {
                    let lo = min(waveform.count - 1, Int(Double(c) * msPerColumn) / Waveform.bucketMs)
                    let hi = min(waveform.count, max(lo + 1, Int(Double(c + 1) * msPerColumn) / Waveform.bucketMs))
                    let up = CGFloat(waveform.others[lo..<hi].max() ?? 0) / 255
                    let down = CGFloat(waveform.me[lo..<hi].max() ?? 0) / 255
                    let x = CGFloat(c) * step
                    let alpha = x <= played ? 1.0 : 0.35
                    let hUp = max(1, up * (mid - 1)), hDown = max(1, down * (mid - 1))
                    context.fill(Path(roundedRect: CGRect(x: x, y: mid - hUp, width: 2, height: hUp), cornerRadius: 1), // 1 pt bar, below Radius.small
                                 with: .color(Theme.othersTint.opacity(alpha)))
                    context.fill(Path(roundedRect: CGRect(x: x, y: mid, width: 2, height: hDown), cornerRadius: 1), // 1 pt bar, below Radius.small
                                 with: .color(Theme.meTint.opacity(alpha)))
                }
                context.fill(Path(CGRect(x: min(played, size.width - 1), y: 0, width: 1.5, height: size.height)),
                             with: .color(Color.primary.opacity(0.8)))
                if let hover {
                    context.fill(Path(CGRect(x: hover, y: 0, width: 1, height: size.height)),
                                 with: .color(Color.primary.opacity(0.3)))
                }
            }
            .overlay {
                if duration > 0, !marks.isEmpty {
                    Canvas { context, size in
                        for ms in marks {
                            let x = min(max(0, size.width * CGFloat(Double(ms) / 1000 / duration)), size.width - 1)
                            context.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height)),
                                         with: .color(Theme.moment.opacity(0.7)))
                            var flag = Path()
                            flag.move(to: CGPoint(x: x - 3.5, y: 0))
                            flag.addLine(to: CGPoint(x: x + 3.5, y: 0))
                            flag.addLine(to: CGPoint(x: x, y: 5))
                            flag.closeSubpath()
                            context.fill(flag, with: .color(Theme.moment))
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topLeading) {
                if let hover, duration > 0 {
                    Text(Transcriber.timestamp(Int(Double(hover / geo.size.width) * duration * 1000)))
                        .ataFont(9, weight: .medium).monospacedDigit()
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Capsule().fill(.regularMaterial))
                        .offset(x: min(max(0, hover - 16), geo.size.width - 36), y: -2)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                guard duration > 0, geo.size.width > 0 else { return }
                seek(Double(min(max(0, g.location.x / geo.size.width), 1)) * duration)
            })
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hover = p.x
                case .ended: hover = nil
                }
            }
        }
        .frame(height: 40)
        .help(Self.legend)
        .accessibilityLabel(Self.legend)
    }

    /// A Mac records your microphone and the system's audio as two lanes. A phone
    /// records one microphone, so everyone in the room is in the same lane and
    /// there is no "others" to point at.
    private static var legend: String {
        #if os(iOS)
        return L("The whole recording. Tap to jump.")
        #else
        return L("You below, the others above. Click to jump.")
        #endif
    }
}

#if os(macOS)
/// The running transcription's progress, observed on its own so a tick
/// doesn't redraw the meeting around it.
private struct LiveProgressBar: View {
    @ObservedObject private var live = LiveValues.shared

    var body: some View {
        ProgressView(value: live.transcribeProgress)
            .animation(.easeOut(duration: 0.4), value: live.transcribeProgress)
    }
}
#endif
