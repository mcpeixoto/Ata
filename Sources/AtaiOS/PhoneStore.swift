import AVFoundation
import SwiftUI
import UIKit
import WidgetKit

/// The iPhone's single source of truth: recording, the meeting list and the
/// transcription queue. The shared views know it as `AppStore`.
@MainActor
final class PhoneStore: ObservableObject {
    static let shared = PhoneStore()

    enum Phase: Equatable { case idle, starting, recording, interrupted, stopping }

    @Published private(set) var phase: Phase = .idle
    /// Seconds of audio recorded so far.
    @Published private(set) var meetings: [Meeting] = []
    @Published private(set) var transcribingID: String?
    @Published private(set) var transcribeProgress: Double = 0
    /// What the transcription is doing now, so a model download is not "Transcribing…".
    @Published private(set) var transcribeStage: TranscribeStage?
    /// Meetings are queued but no engine on this iPhone can transcribe them yet.
    @Published private(set) var waitingForEngine = false
    @Published private(set) var warning: String?
    @Published var lastError: String?
    /// A delete that failed, shown by the meetings list rather than the Record tab.
    @Published var deleteError: String?
    /// Audio files still being decoded into meetings.
    @Published private(set) var importing = 0
    /// Why the last import failed, until it's dismissed.
    @Published var importError: String?
    @Published var mode: RecordingMode = .inPerson {
        didSet { Pref.d.set(mode.rawValue, forKey: Pref.recordingMode) }
    }
    /// Moments marked during this recording, in ms from its start.
    @Published private(set) var bookmarks: [Int] = []
    /// Free minutes used on this iPhone this month; see `FreeQuota`.
    @Published private(set) var freeUsed = 0
    /// Shared files still sitting in the inbox. At the free limit they stay
    /// there, and the meetings list says how many are waiting.
    @Published private(set) var inboxWaiting = 0

    /// No free minute left this month, and no Ata Pro.
    var needsPro: Bool { !ProAccess.shared.isPro && freeUsed >= FreeQuota.limitMinutes }

    var isRecording: Bool { phase == .recording || phase == .interrupted }
    /// Seconds of audio recorded so far, kept current in the background too (unlike `elapsed`).
    var recordedSeconds: Double { recorder.recordedSeconds }

    private let recorder = PhoneRecorder()
    /// Transcribes finished stretches of the microphone while a meeting is recording.
    private var liveTranscriber: LiveTranscriber?
    /// `willTerminate` has to file the recording before it returns. The live
    /// chunk is cancelled and not waited on; a normal stop waits for it first.
    private var stopImmediately = false
    private let activity = LiveRecordingActivity()
    private var ticker: Timer?
    private var job: Task<Void, Never>?
    private var background: ContinuedWork?
    /// iOS ended the background work: wait until Ata is in front before trying again.
    private var queuePaused = false
    private var reloadGate = Coalesced()
    private var pumpGate = Coalesced()
    /// The stop and the queue's search in progress, for the Lock Screen's Stop to wait on.
    private var stopTask: Task<Void, Never>?
    private var pumpTask: Task<Void, Never>?
    /// Ata was out of sight at some point of the current run; see `BackgroundRun`.
    private var runSawBackground = false
    /// In memory on purpose: a new launch starts counting again.
    private var backgroundRequeues: [String: Int] = [:]
    /// False until Ata has been in front or a recording has ended. While it is
    /// launching, a queue that can't start yet is no reason for a notification.
    private var announcesWaiting = false
    /// Deleted while a reload was reading: that reload may still list them.
    private var trashed: Set<String> = []
    private var mergeTasks: [String: Task<Void, Never>] = [:]
    private var searchCache: SearchCache = [:]
    private var bootstrapped = false
    private var drainingInbox = false
    /// The inbox paywall was already presented this launch. Later returns to
    /// the foreground leave the files and do not present it again.
    private var offeredProForInbox = false
    /// Meetings whose speech model could not be downloaded. Retried when Ata is in front.
    private var waitingForSpeechModel: Set<String> = []
    private var lastHealth = Date.distantPast
    private var lastStallRestart = Date.distantPast
    private var lastActivityRefresh = Date.distantPast
    private var terminateObserver: NSObjectProtocol?
    private var backgroundObserver: NSObjectProtocol?

    private init() {}

    // MARK: Launch

    func bootstrap() {
        guard !bootstrapped else { return }
        bootstrapped = true
        // Read here, on the main thread, before an import off it needs this device's name.
        _ = Device.current
        Pref.registerDefaults()
        Metrics.settleEarlierChoice()
        OnboardingMigration.migrate(steps: OnboardingMigration.iphone)
        mode = Pref.d.string(forKey: Pref.recordingMode).flatMap(RecordingMode.init(rawValue:)) ?? .inPerson
        try? CloudLibrary.createFolder(Paths.meetingsDir)
        Task.detached(priority: .background) {
            Library.sweepDeletedCopies(in: URL.documentsDirectory.appendingPathComponent(".Trash", isDirectory: true))
        }
        // Meetings play through the speaker even with the silent switch on.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)

        CloudSync.shared.start(isIdle: { PhoneStore.shared.canMoveLibrary },
                               changed: { PhoneStore.shared.libraryChanged() })

        recorder.onPhaseChange = { [weak self] phase in self?.recorderChanged(phase) }
        recorder.onWarning = { [weak self] w in self?.warning = w }

        activity.endLeftovers()
        // A force-quit does not always deliver this. The Live Activity's stale
        // date covers that; this covers a termination iOS does announce.
        terminateObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let store = PhoneStore.shared
                store.stopImmediately = true
                store.stopRecording()
            }
        }
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let store = PhoneStore.shared
                if store.job != nil { store.runSawBackground = true }
            }
        }
        recoverInterrupted()
        MeetingSharing.cleanUp()
        reload()
        if SampleMeeting.installIfNeeded() { reload() }
        if Pref.d.bool(forKey: Pref.onboarded) == false {
            PhoneNavigation.shared.showOnboarding()
        }
        drainShareInbox()
        pump()
        Metrics.sendIfDue()
        AttributionCapture.startIfNeeded()
    }

    /// Ata came to the front: pick up files changed in the meantime, and the queue.
    func becameActive() {
        clearMicrophoneDenialIfGranted()
        queuePaused = false
        announcesWaiting = true
        Notifier.shared.clear("waiting")
        // An interruption that never handed the microphone back stays paused
        // until Ata is in front. Resuming in the background would fight the
        // app that still holds it.
        if phase == .interrupted { resumeRecording() }
        for id in waitingForSpeechModel { RunEnd.retryNow(id) }
        waitingForSpeechModel.removeAll()
        CloudSync.shared.recheck()
        reload()
        drainShareInbox()
        pump()
        // The app can stay in memory for days, so launching is not enough.
        Metrics.sendIfDue()
        AttributionCapture.startIfNeeded()
    }

    /// Recordings cut short by a crash or a dead battery, and transcriptions iOS
    /// ended, go back into the queue. No audio is ever deleted here: only a
    /// half-decoded import, whose source was never touched.
    private func recoverInterrupted() {
        // The Mac's recovery, run before anything can record or import: WAV
        // headers repaired, a recording cut short queued, an unfinished import
        // cleared (its source is still in its inbox), every folder moved out of staging.
        Library.recoverStaged()
        // Only this iPhone's own work: with the meetings in iCloud, the Mac's
        // "transcribing" may be running right now.
        let all = Library.loadAll().map { m -> Meeting in
            guard m.status == .transcribing, let fixed = m.recovered() else { return m }
            Library.save(fixed)
            return fixed
        }
        // Already read, so the list is not empty, nor the free minutes miscounted,
        // while the first `reload()` runs.
        meetings = all
        updateQuota()
    }

    /// Reads the library off the main thread, one read at a time: with a long
    /// history it held the screen still. `meetings` is not current on the line
    /// after this call.
    func reload() {
        guard reloadGate.begin() else { return }
        Task {
            let all = await Task.detached(priority: .userInitiated) { Library.loadAll() }.value
            meetings = all.filter { !trashed.contains($0.id) }
            CloudUpload.shared.libraryChanged(meetings)
            updateQuota()
            updateWidgets()
            if reloadGate.end() {
                reload()
            } else {
                trashed.removeAll()
            }
        }
    }

    /// Counted again before every start too: the month may have turned since.
    func updateQuota() {
        guard !Snapshots.rendering else { return }
        freeUsed = FreeQuota.used(meetings: meetings, ledger: QuotaLedger.entries(), deviceID: Device.id,
                                   kind: Device.kind)
    }

    /// Made on this iPhone: counted against this month's free minutes.
    private func counted(_ meetingID: String, seconds: Double) {
        QuotaLedger.record(meetingID, seconds: seconds)
        updateQuota()
    }

    /// After an import that was allowed to start. Crossing 300 offers Pro; the
    /// file itself is kept.
    private func offerProIfOverLimit() {
        if needsPro { ProPromptCenter.shared.openPaywall(.limit) }
    }

    /// Nothing is recording, transcribing or importing: the library can move
    /// between this iPhone and iCloud.
    var canMoveLibrary: Bool {
        phase == .idle && transcribingID == nil && importing == 0
    }

    /// The library moved, or the Mac changed it: read it again, voices too.
    func libraryChanged() {
        reload()
        PeopleModel.shared.reload()
        pump()
    }

    // MARK: Recording

    func toggleRecording() {
        if isRecording { stopRecording() } else { startRecording(app: nil) }
    }

    /// The shared notification code asks for this by the Mac's name; the app
    /// label comes from the mode on iPhone.
    func startRecording(app: String?) {
        Task { try? await start() }
    }

    func startFromIntent() async throws {
        try await start(fromIntent: true)
    }

    /// The free limit and a denied microphone are worth opening Ata for. Anything
    /// else (no room, already recording) stays where the intent left it.
    nonisolated static func shouldOpenForBlockedStart(_ error: Error) -> Bool {
        if error is FreeQuotaError { return true }
        if let recorderError = error as? PhoneRecorderError, case .micDenied = recorderError { return true }
        return false
    }

    var isApplicationActive: Bool { UIApplication.shared.applicationState == .active }
    /// On screen, or on its way there: launching and under Control Center are
    /// `.inactive`, and iOS suspends neither.
    private var isInFront: Bool { UIApplication.shared.applicationState != .background }

    /// Shows the paywall or the microphone message only when Ata is in front, or
    /// this request is bringing it there. Otherwise the sheet would wait until
    /// the next time the app opened, with nothing to explain it.
    func presentBlockedStart(_ error: Error, appIsActive: Bool, becomingForeground: Bool) {
        guard BlockedStart.presentation(appIsActive: appIsActive, becomingForeground: becomingForeground) == .showNow else { return }
        if error is FreeQuotaError {
            ProPromptCenter.shared.openPaywall(.limit)
            return
        }
        if let recorderError = error as? PhoneRecorderError, case .micDenied = recorderError {
            lastError = L("Allow Ata to use the microphone in Settings to record.")
            PhoneNavigation.shared.showOnboarding(at: .permissions)
        }
    }

    private func start(fromIntent: Bool = false) async throws {
        guard phase == .idle else { return }
        // Siri and the Control come through here too. A recording
        // already running is never stopped by this; it only gates a new one.
        updateQuota()
        // At the limit, record nothing. From an intent the sheet is armed only
        // after Ata is in front; see `presentBlockedStart`.
        do {
            try RecordingStart.begin(usedMinutes: freeUsed, isPro: ProAccess.shared.isPro,
                                     limitMinutes: FreeQuota.limitMinutes, record: {})
        } catch {
            if !fromIntent { ProPromptCenter.shared.openPaywall(.limit) }
            throw error
        }
        phase = .starting
        lastError = nil
        warning = nil
        guard await PhoneRecorder.requestPermission() else {
            phase = .idle
            if !fromIntent {
                lastError = L("Allow Ata to use the microphone in Settings to record.")
                PhoneNavigation.shared.showOnboarding(at: .permissions)
            }
            throw PhoneRecorderError.micDenied
        }
        // The microphone and a transcription would compete. Same pause as when
        // iOS ends the background task: the job is cancelled and the meeting
        // goes back to pending, audio untouched.
        applyQueue(.recordingWillStart)
        do {
            guard RecordingHealth.hasRoom(available: Self.freeBytes()) else {
                throw PhoneRecorderError.notEnoughSpace
            }
            let meeting = try recorder.start(mode: mode)
            startLiveTranscription(of: meeting)
            bookmarks = []
            lastHealth = .distantPast
            lastStallRestart = .distantPast
            lastActivityRefresh = Date()
            activity.start(mode: mode)
            startTicker()
            reload()
        } catch {
            applyQueue(.recordingStopped)
            phase = .idle
            lastError = Self.message(forStartFailure: error)
            pump()
            throw error
        }
    }

    /// `volumeAvailableCapacityForImportantUsageKey` — declared in the privacy
    /// manifest (disk space, E174.1) because a recording has to have somewhere to go.
    private static func freeBytes() -> Int64? {
        let values = try? Paths.meetingsDir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// A sentence Ata wrote passes through. Anything from the audio system
    /// becomes one line; the raw error stays in the log.
    static func message(forStartFailure error: Error) -> String {
        if error is PhoneRecorderError || error is FreeQuotaError {
            return RecordingStartMessage.text(knownDescription: error.localizedDescription)
        }
        NSLog("Ata: could not start recording: \(error)")
        return RecordingStartMessage.text(knownDescription: nil)
    }

    func stopRecording() {
        guard isRecording else { return }
        phase = .stopping
        warning = nil
        Notifier.shared.clear("paused")
        let marks = bookmarks
        bookmarks = []
        let live = liveTranscriber
        liveTranscriber = nil
        // Termination can't wait: the process is about to be gone, and the
        // recording has to be in the library before that. The chunk is cancelled
        // so it stops writing; a normal stop lets it finish the file first.
        if stopImmediately {
            Task { await live?.stop() }
            finishStop(bookmarks: marks)
            return
        }
        stopTask = Task { @MainActor in
            await live?.stop()
            self.finishStop(bookmarks: marks)
        }
    }

    private func finishStop(bookmarks: [Int]) {
        let finished = recorder.stop(bookmarks: bookmarks.map { Bookmark(ms: $0) })
        stopTicker()
        activity.end()
        if let finished, FreeQuota.countsWhenStopped(duration: finished.meeting.duration,
                                                     hasAudio: finished.meeting.status != .failed) {
            counted(finished.meeting.id, seconds: finished.meeting.duration ?? 0)
        }
        if finished?.moved == false {
            lastError = L("The recording could not be moved into your meetings. It is safe and will be tried again next time Ata opens.")
        }
        phase = .idle
        // Here and now, not when the reload lands: on termination, or stopped from
        // the Lock Screen, this process may not run that long.
        if let m = finished?.meeting {
            meetings.removeAll { $0.id == m.id }
            meetings.insert(m, at: 0)
        }
        updateWidgets()
        // The queue was paused for the recording. It can take the next meeting.
        applyQueue(.recordingStopped)
        announcesWaiting = true
        reload()
        // Wherever the folder is now: one left in staging moves with its meeting.mp3.
        if let m = finished?.meeting, m.status == .pending {
            Metrics.recorded(seconds: m.duration ?? 0)
            saveMergedAudio(of: m)
        }
        pump()
    }

    private func startLiveTranscription(of meeting: Meeting) {
        guard Pref.d.bool(forKey: Pref.transcribeLive), let track = recorder.liveMicTrack,
              let folder = recorder.folder else { return }
        let transcriber = LiveTranscriber()
        transcriber.start(meeting: meeting, folder: folder, tracks: [track],
                          options: TranscribeOptions.current(for: meeting))
        liveTranscriber = transcriber
    }

    /// Returns once the meeting is filed and the queue has decided what to do with
    /// it: stopped from the Lock Screen, iOS may suspend Ata as soon as this returns.
    func stopFromIntent() async {
        stopRecording()
        await stopTask?.value
        while let search = pumpTask { await search.value }
    }

    func resumeRecording() {
        recorder.resume()
    }

    /// Marks this moment of the recording.
    func addBookmark() {
        guard isRecording else { return }
        bookmarks.append(Int(recorder.recordedSeconds * 1000))
        recorder.noteBookmarks(bookmarks)
        updateActivity()
    }

    func bookmarkFromIntent() async {
        addBookmark()
    }

    private func recorderChanged(_ phase: RecorderState.Phase) {
        switch phase {
        case .recording:
            self.phase = .recording
            Notifier.shared.clear("paused")
        case .interrupted:
            self.phase = .interrupted
            // shouldResume: false leaves it here, and iOS will not hand the
            // microphone back. Say so only when nobody is looking at the screen.
            if UIApplication.shared.applicationState != .active {
                let message = L("Recording paused. Open Ata to resume.")
                Notifier.shared.recordingAlert(message, id: "paused")
            }
        case .idle, .stopped: break // stopRecording sets the phase itself
        }
        updateActivity()
        // Pause and resume have to reach the widget. The live timer is a date,
        // and reload() is not called when the phase changes on its own.
        updateWidgets()
    }

    private func updateActivity(force: Bool = false) {
        activity.update(recorded: recorder.recordedSeconds, paused: phase == .interrupted,
                        bookmarks: bookmarks.count, force: force)
    }

    private func startTicker() {
        ticker?.invalidate()
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                let store = PhoneStore.shared
                store.maintainRecording()
                // Locked or in the background, nothing is drawing these: save the battery.
                guard UIApplication.shared.applicationState == .active else { return }
                // Not on the store: every tab observes it, and this fires ten times a second.
                let live = PhoneLive.shared
                live.elapsed = store.recorder.recordedSeconds
                live.level = store.recorder.level
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    /// Disk full and a stalled microphone, once a second, including in the
    /// background. The level meter above this stays on the tenth-of-a-second tick.
    private func maintainRecording() {
        guard isRecording else { return }
        let now = Date()
        if RecordingHealth.shouldRefreshActivity(secondsSinceRefresh: now.timeIntervalSince(lastActivityRefresh)) {
            lastActivityRefresh = now
            updateActivity(force: true)
        }
        guard now.timeIntervalSince(lastHealth) >= 1 else { return }
        lastHealth = now
        if recorder.writeFailed {
            let message = L("This iPhone's storage is full, so the recording stopped growing.")
            Notifier.shared.recordingAlert(message, id: "storage")
            stopRecording()
            warning = message
            return
        }
        guard RecordingHealth.shouldRestartCapture(
            capturing: recorder.isCapturing,
            secondsSinceBuffer: recorder.secondsSinceBuffer,
            secondsSinceRestart: now.timeIntervalSince(lastStallRestart)) else { return }
        // Warn first. The restart clears the warning when the microphone comes back,
        // and setting it afterwards put it back for the rest of the recording.
        for step in RecordingHealth.stallRecoveryOrder {
            switch step {
            case .warn:
                warning = L("The microphone went quiet. Ata is starting it again.")
            case .restart:
                lastStallRestart = now
                recorder.restartStalledCapture()
            }
        }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
        PhoneLive.shared.elapsed = 0
        PhoneLive.shared.level = 0
    }

    // MARK: Meetings

    func retry(_ m: Meeting) {
        retry(m, with: nil)
    }

    func retry(_ m: Meeting, with override: TranscribeOverride?) {
        var m = m
        // Not while the Mac is transcribing it: its run would overwrite this one.
        guard canRetry(m) else { return }
        m.status = .pending
        m.error = nil
        m.override = override
        // Asked for by hand: the whole recording, not the stretches done live.
        LiveReuse.decline(m.id)
        Library.save(m)
        reload()
        pump()
    }

    func canDelete(_ m: Meeting) -> Bool {
        MeetingCommands.canDelete(id: m.id, status: m.status, currentID: recorder.meeting?.id,
                                  transcribingID: transcribingID, savingAudio: false)
    }

    func canRetry(_ m: Meeting) -> Bool {
        MeetingCommands.canRetry(hasAudio: m.hasAudio, isPlaceholder: m.isPlaceholder, id: m.id,
                                 currentID: recorder.meeting?.id, transcribingID: transcribingID,
                                 summarizingID: nil, savingAudio: false, canClaim: m.canClaim())
    }

    func isSavingAudio(_ id: String) -> Bool { false }

    @discardableResult
    func delete(_ m: Meeting) -> Bool {
        guard canDelete(m) else { return false }
        if !Library.trash(m) {
            deleteError = L("Could not delete this meeting.")
            reload()
            return false
        }
        SampleMeeting.noteDeleted(m)
        CloudUpload.shared.deleted(m.id)
        deleteError = nil
        PeopleModel.shared.removeMeeting(m.id)
        trashed.insert(m.id)
        meetings.removeAll { $0.id == m.id }
        reload()
        return true
    }

    /// The denial is the only lastError this clears. A full disk stays put.
    func clearMicrophoneDenialIfGranted() {
        guard MicDenial.shouldClear(granted: AVAudioApplication.shared.recordPermission == .granted,
                                    showingDenial: lastError == Self.microphoneDenial) else { return }
        lastError = nil
    }

    static var microphoneDenial: String { L("Allow Ata to use the microphone in Settings to record.") }

    private typealias SearchCache = [String: (stamp: Date?, text: String)]

    /// Title, date, category and transcript in one lowercased string per meeting,
    /// for the search field. Transcripts are read off the main thread, once, and
    /// again only when they change; the category is added after the cache, since
    /// it changes without them.
    func searchTexts(for meetings: [Meeting]) async -> [String: String] {
        let cache = searchCache
        let read = Task.detached(priority: .userInitiated) { Self.readSearchTexts(for: meetings, cache: cache) }
        // A newer query stops this read. What it got through stays in the cache.
        let found = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
        searchCache.merge(found) { $1 }
        var texts: [String: String] = [:]
        for m in meetings {
            guard let text = found[m.id]?.text else { continue }
            texts[m.id] = text + (m.categoryValue.map { "\n" + $0.name.lowercased() } ?? "")
        }
        return texts
    }

    nonisolated private static func readSearchTexts(for meetings: [Meeting], cache: SearchCache) -> SearchCache {
        var found: SearchCache = [:]
        for m in meetings {
            if Task.isCancelled { break }
            let url = m.existingTranscriptURL
            let stamp = url.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date }
            if let cached = cache[m.id], cached.stamp == stamp {
                found[m.id] = cached
                continue
            }
            let transcript = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
            found[m.id] = (stamp, [m.title, m.subtitle, transcript].joined(separator: "\n").lowercased())
        }
        return found
    }

    // MARK: Import

    /// Audio recorded elsewhere (a voice memo, a file someone sent) becomes a
    /// meeting and goes through the same queue, as on the Mac. The files are only
    /// read: one picked in Files or opened from another app is security-scoped,
    /// and read while Ata has access to it.
    func importAudio(_ urls: [URL]) {
        let files = urls.filter(AudioImport.accepts)
        guard !files.isEmpty else {
            if !urls.isEmpty { importError = L("Ata can only import audio files.") }
            return
        }
        updateQuota()
        if needsPro {
            ProPromptCenter.shared.openPaywall(.limit)
            return
        }
        importing += files.count
        Task {
            for url in files {
                do {
                    let m = try await Task.detached(priority: .userInitiated) {
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        return try AudioImport.meeting(from: url)
                    }.value
                    counted(m.id, seconds: m.duration ?? 0)
                    if Self.isHandedOverCopy(url) { try? FileManager.default.removeItem(at: url) }
                } catch {
                    importError = L("Could not import %@: %@", url.lastPathComponent, error.localizedDescription)
                }
                importing -= 1
                reload()
            }
            offerProIfOverLimit()
            pump()
        }
    }

    /// Some apps "open in Ata" by handing over a copy in Documents/Inbox, made
    /// for Ata alone; the original stays in that app. Once its meeting exists the
    /// copy has no use, and would only show up in Files.
    private static func isHandedOverCopy(_ url: URL) -> Bool {
        let inbox = URL.documentsDirectory.appendingPathComponent("Inbox", isDirectory: true)
        return url.resolvingSymlinksInPath().deletingLastPathComponent().path
            == inbox.resolvingSymlinksInPath().path
    }

    /// Audio shared to Ata from another app waits in the app group's inbox (see
    /// `ShareInbox`). Each file becomes a meeting here; its copy is removed only
    /// once that meeting exists, and one that fails stays for the next time.
    /// At the free limit the files stay too, and the paywall is presented at
    /// most once this launch. Coming back to the app does not present it again.
    func drainShareInbox() {
        guard !drainingInbox, let folder = ShareInbox.folder else { return }
        let entries = ShareInbox.pending(in: folder)
        inboxWaiting = entries.count
        guard !entries.isEmpty else { return }
        updateQuota()
        if InboxOffer.shouldPresent(alreadyOffered: offeredProForInbox, atLimit: needsPro,
                                    pending: entries.count) {
            offeredProForInbox = true
            ProPromptCenter.shared.openPaywall(.limit)
        }
        if needsPro { return }
        drainingInbox = true
        importing += entries.count
        Task {
            let report = await Task.detached(priority: .userInitiated) {
                ShareInbox.drain(entries) { entry in
                    let m = try AudioImport.meeting(from: entry.audio, named: entry.item.originalName, at: entry.item.date)
                    QuotaLedger.record(m.id, seconds: m.duration ?? 0)
                }
            }.value
            if !report.failed.isEmpty {
                importError = report.failed
                    .map { L("Could not import %@: %@", $0.name, $0.message) }
                    .joined(separator: "\n")
            }
            importing -= entries.count
            drainingInbox = false
            inboxWaiting = ShareInbox.pending(in: folder).count
            // From the ledger the drain wrote: the reload has not landed yet.
            updateQuota()
            reload()
            offerProIfOverLimit()
            pump()
        }
    }

    // MARK: Transcription queue

    /// The phone's engine needs nothing installed first.
    func queueReason(for m: Meeting) -> String? { nil }

    /// Whether this iPhone can run the engine a job asks for. Apple speech runs
    /// on the device. whisper-cli is a Mac program, so a meeting that asks for
    /// it waits here, with the audio kept, for a Mac that has it.
    static func canRun(_ options: TranscribeOptions) -> Bool {
        if options.engine == .local { return Paths.whisperCLI() != nil }
        return true
    }

    /// Transcribes the next pending meeting (oldest first), one at a time, never
    /// while recording: the microphone and the engine would compete for the phone.
    /// The search runs off the main thread, as `reload()` does.
    private func pump() {
        guard queueIsFree, pumpGate.begin() else { return }
        pumpTask = Task {
            // With the meetings in iCloud, one the Mac has claimed is skipped, and so is
            // one of the Mac's that this iPhone has no engine for: the Mac will do it.
            let waiting = await Task.detached(priority: .userInitiated) {
                let now = Date()
                return Library.loadAll().filter { RunEnd.awaits($0, now: now) && ($0.isMine || $0.hasAudio) }
            }.value
            let again = pumpGate.end()
            pumpTask = nil
            // A recording may have started, or the library begun to move, meanwhile.
            if queueIsFree { startNext(from: waiting) }
            if again { pump() }
        }
    }

    /// Nothing is recording, transcribing, paused or moving to iCloud.
    private var queueIsFree: Bool {
        transcribingID == nil && !isRecording && phase == .idle && !queuePaused && !CloudSync.shared.copying
    }

    private func startNext(from waiting: [Meeting]) {
        guard let found = waiting.last(where: { $0.isMine || Self.canRun(TranscribeOptions.current(for: $0)) }) else {
            waitingForEngine = false
            return
        }
        // Deleted, or taken by the Mac, since the list was read: saving that copy
        // would bring it back. The next read leaves it out.
        guard var m = Library.load(found.id), RunEnd.awaits(m) else {
            pump()
            return
        }
        var options = TranscribeOptions.current(for: m)
        guard Self.canRun(options) else {
            waitingForEngine = true
            return
        }
        waitingForEngine = false
        // Asked for before the meeting is marked as transcribing. Out of sight and
        // refused, iOS would suspend the run part-way: it waits, still pending.
        let inFront = isInFront
        let continued = ContinuedWork(title: L("Transcribing"), subtitle: m.title) { [weak self] in
            self?.applyQueue(.backgroundExpired)
        }
        guard BackgroundRun.mayStart(appActive: inFront, hasContinuedWork: continued != nil) else {
            queuePaused = true
            if announcesWaiting { Notifier.shared.transcriptWaiting(m) }
            return
        }
        if LiveReuse.declined(m.id) { options.useLiveState = false }
        LiveReuse.forget(m.id)

        transcribingID = m.id
        transcribeProgress = 0
        transcribeStage = nil
        m.status = .transcribing
        m.error = nil
        m.override = nil
        m.claim = Claim(device: Device.current, at: Date())
        Library.save(m)
        reload()
        let queued = m

        background = continued
        runSawBackground = !inFront
        job = Task {
            let heartbeat = renewClaim(of: queued.id)
            defer { heartbeat.cancel() }
            // Saved onto meeting.json as it is now, and only while the claim is still this
            // run's (see `RunEnd`): if the Mac took it over while this iPhone was away, the
            // Mac owns the meeting, so nothing here is saved and its audio is left alone.
            do {
                let outcome = try await Transcriber.transcribe(queued, options: options, progress: { p in
                    Task { @MainActor in
                        let store = PhoneStore.shared
                        guard store.transcribingID == queued.id else { return }
                        store.transcribeProgress = p
                        store.background?.report(p)
                    }
                }, stage: { s in
                    Task { @MainActor in
                        let store = PhoneStore.shared
                        guard store.transcribingID == queued.id else { return }
                        store.transcribeStage = s
                    }
                })
                if let m = await RunEnd.save(queued.id, as: .done, apply: RunEnd.done(outcome)) {
                    await handleAudio(of: m)
                    Notifier.shared.transcriptReady(m)
                    ProPromptCenter.shared.noteTranscript(m.id)
                    noteSuccessfulTranscript()
                }
                backgroundRequeues[queued.id] = nil
                background?.finish(success: true)
            } catch let error where Self.shouldRequeue(error) {
                // Stopped, not failed: back in the queue with its audio untouched. Audio
                // still in iCloud gives up the claim, so the Mac that has it can do it.
                // A missing speech model waits for a connection instead of failing the
                // meeting, and is not tried again until Ata is in front — an offline
                // phone would otherwise spin the queue.
                if SpeechModelQueue.waitsForConnection(error) {
                    if await RunEnd.save(queued.id, as: .pending, apply: { m in
                        m.claim = nil
                        m.error = L("Waiting for a connection to download the speech model")
                    }) != nil {
                        waitingForSpeechModel.insert(queued.id)
                        RunEnd.retryLater(queued.id)
                    }
                } else if RunEnd.releasesClaim(error) {
                    RunEnd.retryLater(queued.id)
                    _ = await RunEnd.save(queued.id, as: .pending) { $0.claim = nil }
                } else {
                    _ = await RunEnd.save(queued.id, as: .pending)
                }
                background?.finish(success: false)
            } catch where BackgroundRun.requeues(sawBackground: runSawBackground,
                                                 requeuesSoFar: backgroundRequeues[queued.id] ?? 0) {
                // Most likely iOS suspending Ata, not the file: back in the queue.
                NSLog("Ata: transcription of \(queued.id) failed in the background, queued again: \(error)")
                backgroundRequeues[queued.id, default: 0] += 1
                let saved = await RunEnd.save(queued.id, as: .pending) { $0.claim = nil }
                // Only out of sight. The error often surfaces as Ata comes back to the
                // front, and a pause set then would hold the queue until the next time.
                if !isInFront {
                    queuePaused = true
                    if let saved { Notifier.shared.transcriptWaiting(saved) }
                }
                background?.finish(success: false)
            } catch {
                backgroundRequeues[queued.id] = nil
                let message = error.localizedDescription
                if let m = await RunEnd.save(queued.id, as: .failed, apply: { m in
                    m.error = message
                    m.claim = nil
                }) {
                    Notifier.shared.transcriptFailed(m, error: message)
                }
                background?.finish(success: false)
            }
            background = nil
            job = nil
            transcribingID = nil
            transcribeProgress = 0
            transcribeStage = nil
            reload()
            pump()
        }
    }

    /// Renews this iPhone's claim on the meeting being transcribed every few
    /// minutes, so the Mac never takes a long run for an abandoned one. If the Mac
    /// took it over meanwhile (this iPhone was away past the claim), the run stops.
    private func renewClaim(of id: String) -> Task<Void, Never> {
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5 * 60 * 1_000_000_000)
                guard !Task.isCancelled, transcribingID == id, var fresh = Library.load(id) else { return }
                // meeting.json is still coming down from iCloud: renewed next time round.
                if fresh.isPlaceholder { continue }
                guard fresh.status == .transcribing, fresh.isClaimed() else {
                    NSLog("Ata: another device took over \(id); this iPhone stops transcribing it")
                    job?.cancel()
                    return
                }
                fresh.claim = Claim(device: Device.current, at: Date())
                Library.save(fresh)
            }
        }
    }

    /// Cancelled, ended by iOS, no engine to run, or the audio still in iCloud
    /// (`RunEnd.releasesClaim`): try again later. Anything
    /// else is a real failure, shown with "Try again" so one bad file doesn't
    /// block the queue.
    static func shouldRequeue(_ error: Error) -> Bool {
        if error is CancellationError || RunEnd.releasesClaim(error) { return true }
        if SpeechModelQueue.waitsForConnection(error) { return true }
        switch error as? TranscriberError {
        case .cancelled?, .whisperMissing?, .modelMissing?: return true
        default: return false
        }
    }

    /// After a successful transcript: keep the audio (compressed, by default) or
    /// delete it if you asked for that. The same rules as on the Mac, and like
    /// there only for this iPhone's own recordings.
    private func handleAudio(of m: Meeting) async {
        guard m.isMine else { return }
        await saveMergedAudio(of: m)?.value
        guard Pref.d.bool(forKey: Pref.keepAudio) else {
            for url in m.audioFilesToDiscard { try? Coordinated.remove(url) }
            return
        }
        guard Pref.d.bool(forKey: Pref.compressAudio) else { return }
        for wav in [m.micURL, m.systemURL] where Paths.fileSize(wav) > 44 {
            _ = await AudioFiles.compressToM4A(wav)
        }
    }

    /// Writes meeting.mp3 in the background, once per meeting; see the Mac's AppStore.
    @discardableResult
    func saveMergedAudio(of m: Meeting) -> Task<Void, Never>? {
        if let running = mergeTasks[m.id] { return running }
        // Another device's meeting is left to that device, which may be writing its own.
        guard Pref.d.bool(forKey: Pref.keepAudio), Pref.d.bool(forKey: Pref.saveMP3),
              m.isMine, m.status != .recording, m.hasAudio, !m.hasMergedAudio else { return nil }
        let task = Task {
            let job = m
            do {
                try await Task.detached(priority: .utility) { try MergedAudio.write(job) }.value
            } catch {
                NSLog("Ata: could not write meeting.mp3 for \(job.id): \(error.localizedDescription)")
            }
            self.mergeTasks[job.id] = nil
        }
        mergeTasks[m.id] = task
        return task
    }

    // MARK: Screenshots

    /// For the screenshot run only (`-AtaSnapshots`, see PhoneSnapshots.swift), in
    /// place of `bootstrap()`: the fixture meetings and a made-up recording, with
    /// no microphone, no queue and nothing written.
    func applySnapshotFixture(recording: Bool, elapsed: Double, level: Float, bookmarks: [Int],
                              transcribingID: String?, progress: Double, freeUsed: Int,
                              emptyLibrary: Bool = false) {
        guard Snapshots.rendering else { return }
        self.freeUsed = freeUsed
        bootstrapped = true
        meetings = emptyLibrary ? [] : Library.loadAll()
        phase = recording ? .recording : .idle
        PhoneLive.shared.elapsed = elapsed
        PhoneLive.shared.level = level
        self.bookmarks = bookmarks
        self.transcribingID = transcribingID
        transcribeProgress = progress
    }

    // MARK: Widgets

    private func updateWidgets() {
        let last = meetings.first { $0.status != .recording }
        let face = WidgetRecordingFace.face(isRecording: isRecording, isPaused: phase == .interrupted,
                                            recordedSeconds: recorder.recordedSeconds, now: Date())
        let snapshot = WidgetSnapshot(lastTitle: last?.title, lastStartedAt: last?.startedAt,
                                      recordingSince: face.recordingSince, pausedSeconds: face.pausedSeconds)
        if snapshot.save() { WidgetCenter.shared.reloadAllTimelines() }
    }

    /// A transcript that landed. Counted here and nothing more: this often runs in
    /// the background, where asking for a review shows nothing and used up this
    /// version's one attempt.
    private func noteSuccessfulTranscript() {
        let count = Pref.d.integer(forKey: Pref.reviewTranscripts) + 1
        Pref.d.set(count, forKey: Pref.reviewTranscripts)
        if count == 1 { Funnel.count(.firstTranscript) }
    }

    /// A finished meeting is on screen. From the third transcript on this may ask
    /// for a review: never while recording, at most once for this version, and not
    /// on a day the Pro sheet was already shown.
    func askForReviewIfDue() {
        let count = Pref.d.integer(forKey: Pref.reviewTranscripts)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let lastShown = Pref.d.double(forKey: Pref.proPromptLastShown)
        let proToday = lastShown > 0 && Calendar.current.isDateInToday(Date(timeIntervalSince1970: lastShown))
        guard ReviewPrompt.shouldRequest(successfulTranscripts: count, isRecording: isRecording,
                                         lastPromptedVersion: Pref.d.string(forKey: Pref.reviewPromptedVersion),
                                         currentVersion: version, proSheetShownToday: proToday),
              ReviewPrompt.requestReview() else { return }
        Pref.d.set(version, forKey: Pref.reviewPromptedVersion)
        // The first-transcript sheet reads this so the two never share a day.
        Pref.d.set(ProPrompt.dayID(Date()), forKey: ProPrompt.reviewPromptDayKey)
    }

    /// Pause or resume the transcription queue. Cancelling the running job is
    /// what saves the meeting back as pending: the job's catch treats
    /// cancellation as "try again", and no audio is deleted.
    private func applyQueue(_ event: RecordingQueue.Event) {
        let decision = RecordingQueue.decide(event, jobRunning: job != nil)
        queuePaused = decision.queuePaused
        if decision.cancelJob { job?.cancel() }
    }
}

/// The recording clock and the level meter. Only the Record tab observes this,
/// so a tick does not redraw Meetings, People, Insights and Settings.
@MainActor
final class PhoneLive: ObservableObject {
    static let shared = PhoneLive()
    @Published var elapsed: Double = 0
    @Published var level: Float = 0
    private init() {}
}

extension FreeQuotaError: LocalizedError {
    var errorDescription: String? {
        L("You have used this month's %d free minutes on iPhone. Ata Pro records without a limit.", FreeQuota.limitMinutes)
    }
}
