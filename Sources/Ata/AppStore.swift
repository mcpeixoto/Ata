import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// Central app state: recording, meeting detection, the transcription queue and the history.
@MainActor
final class AppStore: ObservableObject {
    static let shared = AppStore()

    enum Phase: Equatable { case idle, starting, recording, stopping }

    @Published private(set) var phase: Phase = .idle { didSet { callActivityChanged() } }
    @Published private(set) var startedAt: Date?
    /// The clock, the meters and the progress live in `LiveValues`, which
    /// changes many times a second: published from here, every view that
    /// reads the store — and stats files for each meeting — redrew with it.
    let live = LiveValues.shared
    var now: Date { live.now }
    var micLevel: Float { live.micLevel }
    var systemLevel: Float { live.systemLevel }
    var transcribeProgress: Double { live.transcribeProgress }
    @Published private(set) var warning: String?
    private var writingOwedSummaries = false
    private var triedOwedSummaries = Set<String>()
    @Published private(set) var detectedApp: String? { didSet { callActivityChanged() } }
    @Published private(set) var meetings: [Meeting] = []
    @Published private(set) var transcribingID: String?
    /// The meeting whose summary is being written, after its transcript.
    @Published private(set) var summarizingID: String?
    /// Moments marked in the recording in progress.
    @Published private(set) var bookmarkCount = 0
    /// Audio files still being decoded into meetings.
    @Published private(set) var importing = 0
    /// Free minutes used on this Mac this month; see `FreeQuota`.
    @Published private(set) var freeUsed = 0
    @Published var lastError: String?

    let setup = SetupModel()
    private let recorder = Recorder()
    private let detector = MeetingDetector()
    private var current: Meeting?
    private var ticker: Timer?
    private var maintenance: Timer?
    private var autoStarted = false
    private var bootstrapped = false
    private var autoStop = AutoStop()
    private var alerts = RecordingAlerts()
    private var lastSystemSoundAt = Date()
    private var mergeTasks: [String: Task<Void, Never>] = [:]
    /// The transcription running now, so it can stop if another device takes it over.
    private var transcribeJob: Task<Void, Never>?
    /// Transcribes finished stretches while this recording is still open.
    private var liveTranscriber: LiveTranscriber?
    /// Meetings the launch repair scan has not reached yet. Their system track
    /// may be rewritten under them, so they are neither transcribed nor pruned
    /// until it has.
    private var repairingIDs: Set<String> = []
    /// Meetings whose audio is being compressed or removed after their
    /// transcript: not retried or deleted until that is over. Published so the
    /// menus that offer those actions can disable themselves while it lasts.
    @Published private var audioJobs: Set<String> = []
    /// Stopped recordings still closing their files and moving into the
    /// library. The next recording waits for them before it opens the
    /// microphone; nothing else does.
    private let finishing = Finisher()
    /// Stopped recordings the disk had no room to save.
    private lazy var unsaved = UnsavedRecordings { [unowned self] in self.unsavedFiled($0) }
    private var reloading = false
    private var reloadAgain = false
    private var pumping = false
    private var pumpAgain = false

    private init() {}

    // MARK: - Launch

    func bootstrap() {
        guard !bootstrapped else { return }
        bootstrapped = true
        Pref.registerDefaults()
        try? CloudLibrary.createFolder(Paths.meetingsDir)
        setup.refresh()
        CloudSync.shared.start(isIdle: { AppStore.shared.canMoveLibrary },
                               changed: { AppStore.shared.libraryChanged() })

        recorder.onWarning = { [weak self] w in self?.recorderWarned(w) }
        detector.onStart = { [weak self] app in self?.meetingStarted(app) }
        detector.onEnd = { [weak self] in self?.meetingEnded() }
        if Pref.d.bool(forKey: Pref.autoDetect) { detector.start() }

        recoverInterrupted()
        if SampleMeeting.installIfNeeded() { reload() }
        TrialClip.sweep()
        removeLeftoverLanguagePieces()
        repairCorruptedSystemTracks()
        pruneOldAudio()
        pump()
        MeetingSharing.cleanUp()
        backfillMergedAudio()
        Updater.shared.checkInBackground()
        Metrics.sendIfDue()
        // Ata often runs for weeks as a login item: retention and update checks
        // can't only happen at launch.
        maintenance = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            MainActor.assumeIsolated {
                AppStore.shared.pruneOldAudio()
                Updater.shared.checkInBackground()
                Metrics.sendIfDue()
            }
        }
    }

    /// `languages-*` is the scratch directory of a mixed-language pass, removed
    /// when the pass finishes. A crash leaves it in the meeting folder. A
    /// meeting another device is transcribing right now is left alone — its
    /// pieces may be the ones it is in the middle of.
    private func removeLeftoverLanguagePieces() {
        for meeting in Library.loadAll() where meeting.status != .transcribing {
            LanguagePieces.remove(in: meeting.dir)
        }
    }

    /// System tracks Ata 2.11 wrote at double speed are put back, and the
    /// meeting is transcribed again. The original file stays in the folder.
    /// A healthy track an earlier repair slowed by mistake gets its original
    /// back, and is transcribed again too.
    ///
    /// Judging a track decodes all of it, so the scan runs off the main actor,
    /// at utility priority, one meeting at a time: at launch it used to hold
    /// the menu bar for as long as the whole history took to decode. Only the
    /// meetings the broken writer could have made are looked at, and a meeting
    /// waits out of the queue until the scan has been past it.
    private func repairCorruptedSystemTracks() {
        let since = SystemAudioRepair.fixedWriterSince()
        let candidates = Library.loadAll().filter { SystemAudioRepair.mayHoldBrokenTrack($0, fixedSince: since) }
        guard !candidates.isEmpty else { return }
        let jobs = candidates.map { (id: $0.id, dir: $0.dir) }
        repairingIDs.formUnion(jobs.map(\.id))
        Task.detached(priority: .utility) {
            for job in jobs {
                let outcome = SystemAudioRepair.examine(job.dir)
                await AppStore.shared.repairChecked(job.id, outcome: outcome)
            }
        }
    }

    private func repairChecked(_ id: String, outcome: SystemAudioRepair.Outcome) {
        repairingIDs.remove(id)
        defer { pump() }
        guard let meeting = Library.load(id), let fixed = SystemAudioRepair.applying(outcome, to: meeting) else {
            return
        }
        Library.save(fixed)
        reload()
        switch outcome {
        case .repaired: NSLog("Ata: \(id) flagged — its system audio was corrupted; it will be transcribed again")
        case .restored: NSLog("Ata: \(id) has its original system track back; it will be transcribed again")
        case .unchanged: break
        }
    }

    /// Interrupted recordings (crash, power loss, force quit) go back into the
    /// queue: first whatever was left in staging, then this device's meetings
    /// in the meetings folder. Another device's are left as they are.
    private func recoverInterrupted() {
        Library.recoverStaged()
        for m in Library.loadAll() {
            guard let fixed = m.recovered(), !Library.save(fixed), m.status == .recording else { continue }
            // The disk is as full as when Ata last quit.
            keepUnsaved(fixed)
        }
        reload()
    }

    /// Reads every meeting folder off the main actor and publishes the list.
    /// Called from everywhere, often several times in a row: one read runs at
    /// a time, and calls that land meanwhile are folded into one more after it.
    /// It used to read the whole library on the main thread every time, which
    /// froze the menu bar more the longer the history grew.
    func reload() {
        guard !reloading else { reloadAgain = true; return }
        reloading = true
        Task {
            let all = await Task.detached(priority: .userInitiated) { Library.loadAll() }.value
            meetings = all
            CloudUpload.shared.libraryChanged(all)
            updateQuota()
            reloading = false
            // It reads `meetings`, which the callers that asked for it before
            // this reload became asynchronous expected to be current.
            writeOwedSummaries()
            if reloadAgain {
                reloadAgain = false
                reload()
            }
        }
    }

    /// This month's 300 minutes are used, and this Mac is not Pro.
    var atFreeLimit: Bool { FreeQuota.blocks(isPro: ProAccess.shared.isPro, usedMinutes: freeUsed) }

    /// The free minutes are gone. The menu keeps the banner, and the paywall opens.
    @discardableResult
    func enforceFreeLimit() -> Bool {
        updateQuota()
        guard atFreeLimit else { return false }
        lastError = L("You have used this month's %d free minutes on this Mac.", FreeQuota.limitMinutes)
        Funnel.count(.limitHit)
        WindowManager.shared.showPro(trigger: .limit)
        return true
    }

    /// Counted from the library and the keychain. A meeting still recording
    /// has no duration and is not included.
    func updateQuota() {
        guard !Snapshots.rendering else { return }
        freeUsed = FreeQuota.used(meetings: meetings, ledger: QuotaLedger.entries(),
                                   deviceID: Device.id, kind: Device.kind)
    }

    /// Nothing is recording, transcribing, importing or compressing a finished
    /// meeting's tracks: the library can move
    /// between this Mac's folder and iCloud. An MP3 being mixed doesn't hold it up:
    /// it lands next to the original tracks, and the copy picks it up next time.
    var canMoveLibrary: Bool {
        phase == .idle && transcribingID == nil && importing == 0 && audioJobs.isEmpty && finishing.pending == 0
    }

    /// The library moved, or another device changed it: read it again, voices
    /// too, and pick up anything that is now waiting.
    func libraryChanged() {
        reload()
        PeopleModel.shared.reload()
        pump()
    }

    /// How much audio is being kept, for the Settings screen.
    var storageText: String {
        let bytes = meetings.reduce(Int64(0)) { $0 + $1.audioBytes }
        guard bytes > 0 else { return L("nothing") }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Deletes audio from meetings older than the retention window, keeping the
    /// transcripts. Runs at launch; 0 means keep audio forever. Only this
    /// device's meetings: another device's audio follows that device's setting.
    /// Whether shortening retention to `days` would remove audio that is on disk now.
    func retentionDeletesExistingAudio(days: Int) async -> Bool {
        let repairing = repairingIDs
        let now = Date()
        return await Task.detached(priority: .utility) {
            let items = Library.loadAll().map {
                AudioRetention.Item(startedAt: $0.startedAt, isMine: $0.isMine, isDone: $0.status == .done,
                                    hasKeptAudio: !$0.keptAudioFiles.isEmpty && !$0.hasEmptyTranscript,
                                    repairing: repairing.contains($0.id))
            }
            return AudioRetention.wouldDelete(days: days, items: items, now: now)
        }.value
    }

    func pruneOldAudio() {
        let days = Pref.d.integer(forKey: Pref.audioRetentionDays)
        guard days > 0 else { return }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        let repairing = repairingIDs
        // Every meeting folder is read and every audio file stat'ed: not on the main thread.
        Task {
            await Task.detached(priority: .utility) {
                for m in Library.loadAll() where AudioRetention.removes(m, before: cutoff)
                    && !repairing.contains(m.id) {
                    for url in m.keptAudioFiles {
                        try? Coordinated.remove(url)
                    }
                }
            }.value
            reload()
            WindowManager.shared.reloadOpenMeetings()
        }
    }

    /// The calendar settings or the grant changed: the scheduled prompts have
    /// to match what the user just asked for.
    func calendarChanged() {
        CalendarWatcher.shared.start()
    }

    func setAutoDetect(_ on: Bool) {
        Pref.d.set(on, forKey: Pref.autoDetect)
        if on { detector.start() } else { detector.stop(); detectedApp = nil }
    }

    // MARK: - Detection

    /// A call is on while Ata records or another app holds the microphone.
    /// Transcription backs off for it (`TranscriptionLoad`); when it ends, the
    /// meetings that waited start and the deferred audio jobs run.
    private func callActivityChanged() {
        let active = phase != .idle || detectedApp != nil
        guard active != TranscriptionLoad.callActive else { return }
        TranscriptionLoad.callActive = active
        LocalEngine.applyCallPriority()
        if !active { pump() }
    }

    private func meetingStarted(_ app: String) {
        detectedApp = app
        autoStop.appArrived(app, after: startedAt.map { Date().timeIntervalSince($0) } ?? 0)
        // Already recording because the calendar said so, and only now is Zoom
        // on the microphone: the meeting keeps the event's title and gains the
        // app, so Insights' "Where" chart still has something to group it under.
        if phase == .recording, var m = current, m.app == nil {
            m.app = app
            current = m
            Library.save(m)
        }
        guard phase == .idle else { return }
        updateQuota()
        if Pref.d.bool(forKey: Pref.autoStart) && setup.readyForMicrophone {
            autoStarted = true
            // Refused, it must not mark the next recording, started by hand, as Ata's.
            startRecording(app: app) { running in
                if !running { self.autoStarted = false }
            }
        } else {
            Notifier.shared.meetingDetected(app: app, atLimit: atFreeLimit,
                                            bundle: detector.activeBundle ?? "")
        }
    }

    /// "Never for this app", from the banner. A recording already running goes on.
    func ignoreMeetingApp(bundle: String, name: String) {
        guard !bundle.isEmpty else { return }
        MeetingApps.ignore(bundle: bundle, name: name)
        guard MeetingApps.forgetsDetection(ignored: bundle, activeBundle: detector.activeBundle,
                                           recording: phase != .idle) else { return }
        detector.forget()
        detectedApp = nil
        Notifier.shared.clear("detected")
    }

    func restoreMeetingApp(bundle: String) {
        objectWillChange.send()
        MeetingApps.restore(bundle: bundle)
    }

    private func meetingEnded() {
        detectedApp = nil
        Notifier.shared.clear("detected")
        // Only stop once the meeting audio has gone quiet too (a muted participant is not the end).
        if phase == .recording { autoStop.appLeft(enabled: Pref.d.bool(forKey: Pref.autoStop)) }
    }

    // MARK: - Recording

    var elapsed: TimeInterval { startedAt.map { now.timeIntervalSince($0) } ?? 0 }

    var elapsedText: String {
        let s = Int(elapsed)
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
            : String(format: "%02d:%02d", s / 60, s % 60)
    }

    var currentApp: String? { current?.app }

    func toggleRecording() {
        switch phase {
        case .idle: startRecording(app: detectedApp)
        case .recording: stopRecording()
        default: break
        }
    }

    /// Starts recording a meeting Ata knows the calendar event for: the event
    /// names the folder, the window and the transcript, and its attendees are
    /// the names "Who's this?" will offer for the voices heard in it.
    ///
    /// Re-read from the calendar first where it can be. A prompt scheduled an
    /// hour ago may be quoting a title that has since changed — and it never
    /// refuses, because the user tapped Record.
    func startRecording(event: MeetingEvent?) {
        let fresh = event.flatMap { CalendarStore.shared.refresh($0) } ?? event
        startRecording(app: detectedApp, event: fresh)
    }

    /// `started` hears whether the recording is running, once that is known:
    /// false when it was refused or failed to start.
    func startRecording(app: String?, event: MeetingEvent? = nil,
                        started: (@MainActor (Bool) -> Void)? = nil) {
        guard phase == .idle else { started?(false); return }
        if enforceFreeLimit() {
            started?(false)
            return
        }
        // An auto-stop armed for an earlier meeting must never end this one.
        autoStop = AutoStop(app: app, scheduled: event != nil)
        alerts = RecordingAlerts()
        setup.refresh()
        guard setup.mic || AVAuthorization.micUndetermined else {
            lastError = L("Grant microphone access to record.")
            WindowManager.shared.showOnboarding(at: .permissions)
            started?(false)
            return
        }
        // Asked here, during a call, the grant would only count after a restart:
        // the other side of this meeting would never be captured.
        // Allowed a moment ago, and still waiting for the restart that makes it
        // count. The welcome window is open on exactly that.
        guard !setup.restartNeeded else {
            WindowManager.shared.showOnboarding()
            started?(false)
            return
        }
        // Without Mac audio the meeting still gets your side. Refusing to record
        // at all, and opening the welcome window mid-call, lost the whole meeting.
        let capturesMac = RecordingStart.capturesMac(missing: setup.systemAudioMissing,
                                                     restartPending: setup.restartPending)
        if let free = DiskCheck.available(at: Paths.meetingsDir), free < DiskCheck.lowForRecording {
            lastError = L("The disk is almost full (%@ free). Ata may not be able to save a long recording.",
                          ByteCountFormatter.string(fromByteCount: free, countStyle: .file))
        }
        phase = .starting
        Notifier.shared.clear("detected")

        Task {
            // The meeting that just ended may still be closing its files: the
            // capture is one at a time, so this one starts once that is done.
            await finishing.wait()
            do {
                // Written in staging and moved into the meetings folder when it stops,
                // so a synced folder never holds a half-written WAV.
                var m = try Meeting.new(app: app, event: event, staged: true)
                // Read before capture starts: a device plugged in halfway
                // through does not change who was in the room at the start.
                m.soloMicrophone = InputDevices.isSolo
                Library.save(m)
                bookmarkCount = 0
                current = m
                try await recorder.start(in: m.dir, systemAudio: capturesMac)
                startLiveTranscription(of: m)
                startedAt = Date()
                lastSystemSoundAt = Date()
                phase = .recording
                if !capturesMac { warning = RecordingStart.micOnlyWarning }
                startTicker()
                reload()
                if !autoStarted { Notifier.shared.clear("recording") } else { Notifier.shared.recordingStarted(app: app) }
                started?(true)
            } catch {
                if let m = current { try? FileManager.default.removeItem(at: m.dir) }
                current = nil
                phase = .idle
                autoStarted = false
                lastError = error.localizedDescription
                setup.refresh()
                // Only a refused permission is something the welcome window can fix.
                if let e = error as? RecorderError, e.isPermission { WindowManager.shared.showOnboarding(at: .permissions) }
                reload()
                started?(false)
            }
        }
    }

    /// The menu shows every warning. The ones that cost part of the recording
    /// also go out as a notification: nobody opens the menu during a call.
    private func recorderWarned(_ text: String?) {
        warning = text
        // Setup's try-out has no meeting, and its window is already in front.
        guard current != nil, let problem = alerts.new(in: text) else { return }
        Notifier.shared.recordingAlert(problem.message, id: problem.rawValue)
    }

    /// Mic and system, whichever writers the recorder opened. Read once, here:
    /// turning the setting off mid-meeting does not stop a chunk already going,
    /// and turning it on does not start one for a meeting already underway.
    private func startLiveTranscription(of meeting: Meeting) {
        guard Pref.d.bool(forKey: Pref.transcribeLive) else { return }
        var tracks: [LiveTrack] = []
        if let mic = recorder.mic {
            tracks.append(LiveTrack(speaker: Speakers.me, url: mic.url, frames: { mic.framesWritten }))
        }
        if let sys = recorder.sys {
            tracks.append(LiveTrack(speaker: Speakers.others, url: sys.url, frames: { sys.framesWritten }))
        }
        guard !tracks.isEmpty else { return }
        let transcriber = LiveTranscriber()
        transcriber.start(meeting: meeting, folder: meeting.dir, tracks: tracks,
                          options: TranscribeOptions.current(for: meeting))
        liveTranscriber = transcriber
    }

    /// Back to idle at once, so the next meeting can be recorded straight
    /// away: closing the files and filing the meeting finish in the background.
    func stopRecording() {
        guard phase == .recording, let snapshot = current else { return }
        autoStop = AutoStop()
        let began = startedAt
        let stoppedAt = Date()
        stopTicker()
        endSession()
        finishing.run { [unowned self] in
            let store = self
            var m = snapshot
            let duration = await store.recorder.stop()
            // After the tracks close, so waiting on a chunk never records past Stop;
            // before the folder moves into the library, so the chunk finishes writing first.
            await store.liveTranscriber?.stop()
            store.liveTranscriber = nil
            m = RecordingEnd.closed(m, duration: duration, endedAt: stoppedAt)
            if m.hasAudio { Metrics.recorded(seconds: duration) }
            // Two numbers from two different places: samples counted, and the
            // clock. They disagree only when something converted the audio by
            // the wrong ratio, and nothing else in Ata would ever notice — the
            // file is a valid WAV either way, it just plays at the wrong speed
            // and transcribes to nonsense.
            if let began {
                let ran = stoppedAt.timeIntervalSince(began)
                if store.recorder.paces.isEmpty {
                    if AudioCheck.isSuspect(audioSeconds: duration, elapsed: ran) {
                        NSLog("%@", AudioCheck.report(audioSeconds: duration, elapsed: ran,
                                                      formats: store.recorder.formatsSeen))
                    }
                } else {
                    for pace in store.recorder.paces {
                        // The ratio that matters is samples per second of host
                        // time, before silence was written to fill the gap. A
                        // file that matches the clock can still be double speed.
                        if let ratio = pace.deliveryRatio, abs(ratio - 1) > AudioCheck.tolerance {
                            NSLog("%@", AudioCheck.deliveryReport(track: pace.track, ratio: ratio,
                                                                  corrected: pace.corrected,
                                                                  formats: pace.formats))
                        } else if let host = pace.hostSeconds,
                                  AudioCheck.isSuspect(audioSeconds: pace.fileSeconds, elapsed: host) {
                            NSLog("%@", AudioCheck.report(audioSeconds: pace.fileSeconds, elapsed: host,
                                                          formats: pace.formats))
                        }
                    }
                }
            }
            // Moving the folder into the library is a coordinated move, which
            // iCloud can hold up: not on the main thread.
            let closed = m
            let filed = await Task.detached(priority: .userInitiated) { RecordingEnd.file(closed) }.value
            guard let filed else {
                store.keepUnsaved(closed)
                return
            }
            store.recordingFiled(filed)
        }
    }

    /// A stopped recording is in the library: count it, list it and queue it.
    private func recordingFiled(_ m: Meeting) {
        RecordingEnd.count(m)
        updateQuota()
        reload()
        // Ready to listen to in seconds, long before the transcript is.
        if m.hasAudio { saveMergedAudio(of: m) }
        pump()
    }

    /// Its meeting.json could not be written, so on disk it is still recording
    /// and the queue passes over it. Said once, and tried again until it saves.
    private func keepUnsaved(_ m: Meeting) {
        unsaved.keep(m)
        lastError = UnsavedRecordings.message
        Notifier.shared.recordingAlert(UnsavedRecordings.message, id: UnsavedRecordings.noticeID)
        reload()
    }

    private func unsavedFiled(_ m: Meeting) {
        if unsaved.isEmpty {
            if lastError == UnsavedRecordings.message { lastError = nil }
            Notifier.shared.clear(UnsavedRecordings.noticeID)
        }
        recordingFiled(m)
    }

    /// Stops and deletes the current recording.
    func discardRecording() {
        guard phase == .recording, let m = current else { return }
        autoStop = AutoStop()
        stopTicker()
        endSession()
        finishing.run { [unowned self] in
            let store = self
            await store.liveTranscriber?.stop()
            store.liveTranscriber = nil
            _ = await store.recorder.stop()
            try? FileManager.default.removeItem(at: m.dir)
            store.reload()
        }
    }

    // MARK: - Setup's try-out

    /// The folder of the try-out being recorded. While it is set `current` is
    /// nil, so nothing that files, bookmarks or stops a meeting can act on it.
    private var trialDir: URL?

    /// A few seconds for the welcome window. It is never a meeting: no folder
    /// in staging for a crash to recover, no free minutes, no usage numbers,
    /// no live transcription and no notification. `micOnly` when Mac audio was
    /// refused, so there is still something to try.
    func startTrial(micOnly: Bool, started: @escaping @MainActor (Bool) -> Void) {
        guard phase == .idle else { started(false); return }
        autoStop = AutoStop()
        phase = .starting
        Task {
            await finishing.wait()
            var made: URL?
            do {
                let dir = try TrialClip.makeFolder()
                made = dir
                try await recorder.start(in: dir, systemAudio: !micOnly)
                trialDir = dir
                startedAt = Date()
                live.now = Date()
                lastSystemSoundAt = Date()
                phase = .recording
                startTicker()
                started(true)
            } catch {
                if let made { TrialClip.remove(made) }
                phase = .idle
                lastError = error.localizedDescription
                setup.refresh()
                started(false)
            }
        }
    }

    /// Stops the try-out and hands over its folder, which the caller deletes.
    func endTrial() async -> URL? {
        guard phase == .recording, let dir = trialDir else { return nil }
        trialDir = nil
        stopTicker()
        endSession()
        finishing.run { [unowned self] in _ = await self.recorder.stop() }
        await finishing.wait()
        warning = nil
        return dir
    }

    /// The recording is over as far as the UI is concerned.
    private func endSession() {
        current = nil
        startedAt = nil
        autoStarted = false
        bookmarkCount = 0
        phase = .idle
        Notifier.shared.clear("recording")
    }

    /// Called when the app quits: closes the files so the recording is transcribed on next launch.
    func prepareForQuit() async {
        // A meeting stopped a moment ago is filed before Ata goes.
        await finishing.wait()
        await liveTranscriber?.stop()
        liveTranscriber = nil
        if let dir = trialDir {
            trialDir = nil
            _ = await recorder.stop()
            TrialClip.remove(dir)
        }
        if phase == .recording, var m = current {
            let duration = await recorder.stop()
            m = RecordingEnd.closed(m, duration: duration, endedAt: Date())
            if m.hasAudio { Metrics.recorded(seconds: duration) }
            Library.save(m)
            RecordingEnd.count(Library.publish(m))
        }
        LocalEngine.terminateAll()
    }

    /// Marks this moment of the recording in progress. The time comes from the
    /// audio written so far, so the mark lands where it was heard.
    func addBookmark(note: String? = nil) {
        guard phase == .recording, var m = current else { return }
        let seconds = max(recorder.mic?.duration ?? 0, recorder.sys?.duration ?? 0)
        let ms = Int(((seconds > 0 ? seconds : elapsed) * 1000).rounded())
        let text = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        m.bookmarks = (m.bookmarks ?? []) + [Bookmark(ms: ms, note: text?.isEmpty == false ? text : nil)]
        current = m
        bookmarkCount = m.bookmarks?.count ?? 0
        // Saved now, so a crash mid-meeting keeps the marks too.
        Library.save(m)
    }

    private func startTicker() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.live.now = Date()
                self.live.micLevel = self.recorder.micLevel
                self.live.systemLevel = self.recorder.systemLevel
                if self.systemLevel > 0.2 { self.lastSystemSoundAt = self.now }
                if self.phase == .recording,
                   let app = self.autoStop.due(detected: self.detectedApp,
                                               quiet: self.now.timeIntervalSince(self.lastSystemSoundAt)) {
                    self.stopRecording()
                    Notifier.shared.recordingAutoStopped(app: app)
                }
            }
        }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
        live.micLevel = 0
        live.systemLevel = 0
    }

    // MARK: - Import

    /// Audio recorded elsewhere (a voice memo, a recorder, a file someone sent)
    /// becomes a meeting and goes through the same queue. The files themselves
    /// are only read, never moved or changed.
    func importAudio(_ urls: [URL]) {
        let files = urls.filter(AudioImport.accepts)
        guard !files.isEmpty else {
            if !urls.isEmpty { lastError = L("Ata can only import audio files.") }
            return
        }
        if enforceFreeLimit() { return }
        importing += files.count
        Task {
            for url in files {
                do {
                    let m = try await Task.detached(priority: .userInitiated) {
                        try AudioImport.meeting(from: url)
                    }.value
                    if FreeQuota.countsWhenStopped(duration: m.duration, hasAudio: m.hasAudio) {
                        QuotaLedger.record(m.id, seconds: m.duration ?? 0)
                    }
                    updateQuota()
                } catch {
                    lastError = L("Could not import %@: %@", url.lastPathComponent, error.localizedDescription)
                }
                importing -= 1
                reload()
            }
            if atFreeLimit { enforceFreeLimit() }
            pump()
        }
    }

    // MARK: - Transcription queue

    func canDelete(_ m: Meeting) -> Bool {
        MeetingCommands.canDelete(id: m.id, status: m.status, currentID: current?.id,
                                  transcribingID: transcribingID, savingAudio: isSavingAudio(m.id))
    }

    func canRetry(_ m: Meeting) -> Bool {
        MeetingCommands.canRetry(hasAudio: m.hasAudio, isPlaceholder: m.isPlaceholder, id: m.id,
                                 currentID: current?.id, transcribingID: transcribingID,
                                 summarizingID: summarizingID, savingAudio: isSavingAudio(m.id),
                                 canClaim: m.canClaim())
    }

    func isSavingAudio(_ id: String) -> Bool { audioJobs.contains(id) || unsaved.holds(id) }

    /// A meeting stopped a moment ago is still closing its files.
    var isFinishing: Bool { finishing.pending > 0 }

    func retry(_ m: Meeting) {
        retry(m, with: nil)
    }

    /// Queues a meeting again, optionally with a different engine and model
    /// than the current settings. The transcript it replaces is kept in versions/.
    func retry(_ m: Meeting, with override: TranscribeOverride?) {
        var m = m
        // Not while another device is transcribing it: its run would overwrite this one.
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

    @discardableResult
    func delete(_ m: Meeting) -> Bool {
        guard canDelete(m) else { return false }
        // Its voices go only with it: a meeting still there keeps them.
        if Library.trash(m) {
            SampleMeeting.noteDeleted(m)
            CloudUpload.shared.deleted(m.id)
            PeopleModel.shared.removeMeeting(m.id)
        } else {
            lastError = L("Could not delete this meeting.")
            reload()
            return false
        }
        reload()
        return true
    }

    /// Transcribes the next pending meeting (oldest first), one at a time.
    /// With the folder shared, a meeting another device has claimed is
    /// skipped, and so is another device's whose audio hasn't arrived yet.
    ///
    /// Finding the next one reads every meeting folder, so it happens off the
    /// main actor; one search at a time, and a call meanwhile searches again after.
    private func pump() {
        // Not while the library is being copied into iCloud: it moves once nothing uses it.
        guard transcribingID == nil, !CloudSync.shared.copying else { return }
        guard !pumping else { pumpAgain = true; return }
        pumping = true
        let repairing = repairingIDs
        Task {
            let callActive = TranscriptionLoad.callActive
            let next = await Task.detached(priority: .utility) {
                Self.nextInQueue(Library.loadAll(), repairing: repairing, now: Date(), callActive: callActive)
            }.value
            pumping = false
            if let next {
                startTranscribing(next)
            } else if !pumpAgain {
                // A system-audio grant that arrived mid-transcription waits here.
                setup.retryDeferredRestart()
            }
            if pumpAgain {
                pumpAgain = false
                pump()
            }
        }
    }

    /// The meeting the queue takes next: the oldest one waiting (the list is newest first).
    /// During a call only a meeting that just ended may start (`TranscriptionLoad.mayStart`).
    nonisolated static func nextInQueue(_ all: [Meeting], repairing: Set<String>, now: Date,
                                        callActive: Bool = false) -> Meeting? {
        all.last {
            !repairing.contains($0.id) && RunEnd.awaits($0, now: now) && ($0.isMine || $0.hasAudio)
                && TranscriptionLoad.mayStart($0, callActive: callActive, now: now)
        }
    }

    private func startTranscribing(_ found: Meeting) {
        // Things moved while the search ran: something else started, or the
        // repair scan took this meeting back.
        guard transcribingID == nil, !CloudSync.shared.copying, !repairingIDs.contains(found.id) else { return }
        var m = found

        let options = TranscribeOptions.current(for: m)
        switch options.engine {
        case .local:
            guard setup.whisper else {
                setup.refresh()
                return // stays queued until the local engine is installed
            }
            guard LocalModel.find(options.localModel)?.isInstalled == true else {
                if m.override != nil {
                    // A one-off request for a model that isn't here would block
                    // the whole queue; fail just this meeting instead.
                    m.override = nil
                    m.status = .failed
                    m.error = L("That model is not downloaded. Download it in Settings → Transcription.")
                    Library.save(m)
                    reload()
                    pump()
                }
                return // the default model is still downloading: stays queued
            }
        case .apple:
            break // nothing to install first: the engine downloads its language model itself
        }

        transcribingID = m.id
        live.transcribeProgress = 0
        m.status = .transcribing
        m.override = nil
        m.claim = Claim(device: Device.current, at: Date())
        Library.save(m)
        reload()
        let job = m
        // The summary is written after the transcript, beside the queue
        // (`writeOwedSummaries`): it took minutes per meeting, and every
        // meeting queued behind this one waited for it.
        var run = options
        run.summarize = false
        if LiveReuse.declined(m.id) { run.useLiveState = false }
        LiveReuse.forget(m.id)
        live.stage = .preparing
        live.transcribeStartedAt = Date()
        live.expectedSeconds = expectedSeconds(for: job, model: options.modelID)

        // Utility, not inherited from the main actor: echo removal, waveforms and
        // diarization run in this task and used to take the cores a call needed.
        transcribeJob = Task(priority: .utility) {
            let heartbeat = renewClaim(of: job.id)
            // Saved onto meeting.json as it is now, and only while the claim is still this
            // run's (see `RunEnd`): a device that took it over owns the meeting, so nothing
            // here is saved and its audio is left alone.
            do {
                let outcome = try await Transcriber.transcribe(job, options: run, progress: { p in
                    Task { @MainActor in
                        if AppStore.shared.transcribingID == job.id { AppStore.shared.live.setProgress(p) }
                    }
                }, stage: { s in
                    Task { @MainActor in
                        if AppStore.shared.transcribingID == job.id { AppStore.shared.live.stage = s }
                    }
                })
                if let m = await RunEnd.save(job.id, as: .done, apply: RunEnd.done(outcome)) {
                    if SummaryBackfill.owed(summarize: options.summarize, words: m.transcriptions?.last?.words ?? 0) {
                        var owed = m
                        owed.summaryPending = true
                        Library.save(owed)
                    }
                    Funnel.countOnce(.firstTranscript)
                    Notifier.shared.transcriptReady(m)
                    self.finishAudio(of: m)
                }
            } catch TranscriberError.cancelled {
                // Stopped because Ata is quitting: back in the queue for the next launch,
                // still claimed, so another device only takes it if this one stays away.
                _ = await RunEnd.save(job.id, as: .pending)
            } catch let error where RunEnd.releasesClaim(error) {
                // The audio is still in iCloud: the device that has it may do it instead.
                RunEnd.retryLater(job.id)
                _ = await RunEnd.save(job.id, as: .pending) { $0.claim = nil }
            } catch {
                let message = error.localizedDescription
                if let m = await RunEnd.save(job.id, as: .failed, apply: { m in
                    m.error = message
                    m.claim = nil
                }) {
                    Notifier.shared.transcriptFailed(m, error: message)
                }
            }
            heartbeat.cancel()
            transcribeJob = nil
            transcribingID = nil
            live.transcribeProgress = 0
            live.stage = nil
            live.transcribeStartedAt = nil
            live.expectedSeconds = nil
            reload()
            pump()
        }
    }

    /// How long this meeting should take, from this Mac's pace on its last
    /// transcripts with the same model. Another device's pace says nothing about this one.
    private func expectedSeconds(for m: Meeting, model: String) -> TimeInterval? {
        let history = meetings.filter(\.isMine).flatMap { $0.transcriptions ?? [] }
        guard let rate = TranscribeETA.rate(history, model: model) else { return nil }
        // Both tracks, as the records count them. A compressed track has no
        // WAV length to read: the meeting's own length stands in for it.
        let audio = [m.micAudioURL, m.systemAudioURL].compactMap { $0 }.reduce(0.0) { sum, url in
            sum + (url.pathExtension.lowercased() == "wav" ? WavWriter.duration(of: url) : (m.duration ?? 0))
        }
        return audio > 0 ? audio * rate : nil
    }

    /// Renews this device's claim on the meeting being transcribed every few
    /// minutes, so a long run is never taken for an abandoned one. If another
    /// device took it over meanwhile (this Mac slept past the claim), the run stops.
    private func renewClaim(of id: String) -> Task<Void, Never> {
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5 * 60 * 1_000_000_000)
                guard !Task.isCancelled, transcribingID == id, var fresh = Library.load(id) else { return }
                // meeting.json is still coming down from iCloud: renewed next time round.
                if fresh.isPlaceholder { continue }
                guard fresh.status == .transcribing, fresh.isClaimed() else {
                    NSLog("Ata: another device took over \(id); this Mac stops transcribing it")
                    transcribeJob?.cancel()
                    return
                }
                fresh.claim = Claim(device: Device.current, at: Date())
                Library.save(fresh)
            }
        }
    }

    /// Runs `handleAudio` beside the queue instead of in it. Writing the MP3
    /// and compressing two hour-long tracks took minutes after the transcript
    /// was already saved, and the next meeting waited behind them.
    private func finishAudio(of m: Meeting) {
        guard m.isMine else { return }
        audioJobs.insert(m.id)
        Task {
            await handleAudio(of: m)
            audioJobs.remove(m.id)
        }
    }

    /// After a successful transcript: keep the audio (the default) and compress
    /// it, or delete it if the user asked for that. Only for this device's
    /// meetings; another device's audio follows that device's settings.
    private func handleAudio(of m: Meeting) async {
        guard m.isMine else { return }
        // The tracks are about to be compressed or deleted: let the MP3 finish
        // reading them first, or write it now if it was never started.
        await saveMergedAudio(of: m)?.value
        await AudioFiles.settle(m, keep: Pref.d.bool(forKey: Pref.keepAudio),
                                compress: Pref.d.bool(forKey: Pref.compressAudio),
                                beforeCompressing: { await TranscriptionLoad.waitForQuiet() })
    }

    /// Writes meeting.mp3 in the background, when the settings ask for one and
    /// it isn't there yet. Returns the running job so callers can wait for it;
    /// asking twice for the same meeting gives back the same job.
    @discardableResult
    func saveMergedAudio(of m: Meeting) -> Task<Void, Never>? {
        if let running = mergeTasks[m.id] { return running }
        // A meeting still recording would give an MP3 cut off wherever it was when asked.
        // Another device's meeting is left to that device, which may be writing its own.
        guard Pref.d.bool(forKey: Pref.keepAudio), Pref.d.bool(forKey: Pref.saveMP3),
              m.isMine, m.status != .recording, m.hasAudio, !m.hasMergedAudio else { return nil }
        let task = Task {
            let job = m
            // LAME over two tracks is minutes of CPU: not while a call is on.
            await TranscriptionLoad.waitForQuiet()
            do {
                try await Task.detached(priority: .background) { try MergedAudio.write(job) }.value
            } catch {
                // The tracks are untouched, so nothing is lost: the next attempt starts over.
                NSLog("Ata: could not write meeting.mp3 for \(job.id): \(error.localizedDescription)")
            }
            self.mergeTasks[job.id] = nil
        }
        mergeTasks[m.id] = task
        return task
    }

    /// Gives every meeting recorded before Ata 2.4 its meeting.mp3, newest
    /// first and one at a time, so an upgrade never decodes the whole history at once.
    func backfillMergedAudio() {
        guard Pref.d.bool(forKey: Pref.keepAudio), Pref.d.bool(forKey: Pref.saveMP3) else { return }
        let pending = MergedAudio.missing(in: Library.loadAll())
        guard !pending.isEmpty else { return }
        Task {
            for m in pending {
                await saveMergedAudio(of: m)?.value
            }
        }
    }

    /// Why nothing is happening to a queued meeting, when something is stopping it.
    var queueReason: String? {
        QueueReason.text(whisper: setup.whisper, model: setup.model,
                         progress: setup.downloadProgress, error: setup.downloadError)
    }

    /// The same for one meeting: the conditions `nextInQueue` and
    /// `startTranscribing` hold it back for.
    func queueReason(for m: Meeting) -> String? {
        if let queueReason { return queueReason }
        return QueueReason.text(QueueReason.Hold(
            call: !TranscriptionLoad.mayStart(m, callActive: TranscriptionLoad.callActive, now: Date()),
            repairing: repairingIDs.contains(m.id),
            movingToICloud: CloudSync.shared.copying,
            claimedBy: m.canClaim() ? nil : m.claim?.device.name,
            audioInCloud: !m.isMine && !m.hasAudio,
            behindAnother: transcribingID != nil && transcribingID != m.id))
    }

    /// Writes the summaries owed from when Apple Intelligence was off, one at a
    /// time. Tried once per launch: one that fails keeps failing until something changes.
    func writeOwedSummaries() {
        guard AppleModel.isAvailable, !writingOwedSummaries else { return }
        let owed = meetings.filter { $0.summaryPending == true && !triedOwedSummaries.contains($0.id) }
        guard !owed.isEmpty else { return }
        writingOwedSummaries = true
        Task {
            defer { writingOwedSummaries = false; reload() }
            defer { summarizingID = nil }
            for m in owed {
                triedOwedSummaries.insert(m.id)
                summarizingID = m.id
                guard let stored = StoredTranscript.load(from: m.storedTranscriptURL) else { continue }
                let options = TranscribeOptions.current()
                if stored.summary == nil {
                    let draft = Transcriber.render(stored, meeting: m, names: Speakers.names(for: m, myName: options.myName))
                    guard let text = await Summarizer.summarize(markdown: draft, options: options),
                          (try? MeetingNotes.addSummary(text, to: m, myName: options.myName)) != nil else { continue }
                    if let name = await MeetingNaming.tag(for: m, summary: text), MeetingNaming.adopt(name, for: m.id),
                       let named = Library.load(m.id) {
                        try? Transcriber.rerender(named, myName: options.myName)
                    }
                }
                if var fresh = Library.load(m.id) {
                    fresh.summaryPending = nil
                    Library.save(fresh)
                }
            }
        }
    }

    /// Once setup is complete, work through whatever is queued.
    func setupChanged() {
        setup.refresh()
        writeOwedSummaries()
        pump()
    }
}

extension AppStore {
    /// Puts the store into a fixed state for the snapshot renderer. Nothing is
    /// recorded and no engine runs; only what the views read is set.
    func applySnapshotFixture(recordingApp: String?, elapsed: TimeInterval, mic: Float, system: Float,
                              transcribingID: String?, progress: Double) {
        ticker?.invalidate()
        let now = Date()
        live.now = now
        if let recordingApp {
            current = Meeting(id: "snapshot", startedAt: now.addingTimeInterval(-elapsed), endedAt: nil,
                              duration: nil, app: recordingApp, status: .recording, error: nil)
            startedAt = now.addingTimeInterval(-elapsed)
            phase = .recording
        } else {
            current = nil
            startedAt = nil
            phase = .idle
        }
        live.micLevel = mic
        live.systemLevel = system
        self.transcribingID = transcribingID
        live.transcribeProgress = progress
        detectedApp = nil
        warning = nil
        lastError = nil
        meetings = Library.loadAll()
    }

    /// An empty library, for the empty-state screenshots. Ignored outside that run.
    func applySnapshotMeetings(_ meetings: [Meeting]) {
        guard Snapshots.rendering else { return }
        self.meetings = meetings
    }
}

/// "Delete saved audio after". 0 keeps audio forever, so it is never a shorter window.
enum AudioRetention {
    struct Item {
        var startedAt: Date
        var isMine: Bool
        var isDone: Bool
        var hasKeptAudio: Bool
        var repairing: Bool
    }

    static func isShorter(_ new: Int, than old: Int) -> Bool {
        guard new != old, new > 0 else { return false }
        return old == 0 || new < old
    }

    static func wouldDelete(days: Int, items: [Item], now: Date) -> Bool {
        guard days > 0 else { return false }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        return items.contains {
            $0.isMine && $0.isDone && $0.hasKeptAudio && !$0.repairing && $0.startedAt < cutoff
        }
    }

    /// A meeting whose transcript came back empty keeps its audio: there is
    /// nothing else of it.
    static func removes(_ m: Meeting, before cutoff: Date) -> Bool {
        m.isMine && m.status == .done && m.startedAt < cutoff && !m.hasEmptyTranscript
    }

    static func needsConfirmation(from old: Int, to new: Int, items: [Item], now: Date) -> Bool {
        isShorter(new, than: old) && wouldDelete(days: new, items: items, now: now)
    }

    /// The picker's own words, so the confirmation names the window the user just chose.
    static func name(for days: Int) -> String {
        switch days {
        case 7: return L("7 days")
        case 30: return L("30 days")
        case 90: return L("90 days")
        default: return L("7 days")
        }
    }
}

/// Whether a meeting records the Mac's audio as well as the microphone.
enum RecordingStart {
    /// Refused, never asked, or granted but waiting for the restart that makes it
    /// count: a tap would only record silence, so the microphone goes alone.
    static func capturesMac(missing: Bool, restartPending: Bool) -> Bool {
        !missing && !restartPending
    }

    static var micOnlyWarning: String {
        L("Recording your microphone only. Allow Mac audio in Settings to record the other side.")
    }
}

/// When a recording ends by itself. Only one that began for an app does: Ata
/// started it for a meeting, or the meeting's app was already on the microphone.
/// One started with no app around is the person's to stop, whatever borrows the
/// microphone and lets it go meanwhile. In between is a calendar meeting recorded
/// from its prompt, a minute before Zoom opens: the app that arrives early on is
/// the meeting's, and without it the recording would run on after everyone left.
struct AutoStop: Equatable {
    /// How long the Mac's audio must have been quiet too: a muted participant is
    /// not the end of a call.
    static let quietFor: TimeInterval = 10
    /// How late the call can open and still be the calendar meeting's own.
    static let joinsWithin: TimeInterval = 10 * 60

    /// The app the recording began for.
    private(set) var app: String?
    private(set) var armed = false
    private var scheduled = false

    init(app: String? = nil, scheduled: Bool = false) {
        self.app = app
        self.scheduled = scheduled
    }

    mutating func appLeft(enabled: Bool) {
        if enabled && app != nil { armed = true }
    }

    /// A meeting app took the microphone, `seconds` into the recording.
    mutating func appArrived(_ name: String, after seconds: TimeInterval) {
        armed = false
        if app == nil, scheduled, seconds <= Self.joinsWithin { app = name }
    }

    /// The app the recording should end for now, or nil to go on.
    func due(detected: String?, quiet: TimeInterval) -> String? {
        armed && detected == nil && quiet > Self.quietFor ? app : nil
    }
}

/// What costs part of a recording and can still be put right while it runs. The
/// other warnings are Ata trying again, or a silent Mac, which is every meeting
/// held in a room.
enum RecordingProblem: String, CaseIterable {
    case storage
    case microphone = "silent-microphone"
    case systemAudio = "system-audio-lost"

    var message: String {
        switch self {
        case .storage: return Recorder.diskFullWarning
        case .microphone: return Recorder.silentMicrophoneWarning
        case .systemAudio: return Recorder.systemLostWarning
        }
    }
}

/// Each problem is told once per recording. The recorder repeats its warnings
/// every two seconds, so a lesser one can't replace them in the menu.
struct RecordingAlerts {
    private var told: Set<RecordingProblem> = []

    /// The problem to notify about, or nil: nothing serious, or already told.
    mutating func new(in warning: String?) -> RecordingProblem? {
        guard let problem = RecordingProblem.allCases.first(where: { $0.message == warning }),
              told.insert(problem).inserted else { return nil }
        return problem
    }
}

/// How a finished recording is filed: the same whether the user pressed Stop or
/// quit Ata. Quitting used to leave the minutes out of the free quota, and an
/// empty recording in the queue.
enum RecordingEnd {
    static func closed(_ meeting: Meeting, duration: Double, endedAt: Date) -> Meeting {
        var m = meeting
        m.endedAt = endedAt
        m.duration = duration
        m.status = m.hasAudio ? .pending : .failed
        if !m.hasAudio { m.error = L("Empty recording") }
        return m
    }

    /// Saves meeting.json, then moves the folder into the library. Nil when
    /// meeting.json could not be written: the folder stays where it is, with its
    /// audio, for `UnsavedRecordings` or the next launch.
    static func file(_ m: Meeting) -> Meeting? {
        guard Library.save(m) else { return nil }
        return Library.publish(m)
    }

    /// After the meeting is in the library, under the id it keeps.
    static func count(_ m: Meeting) {
        guard FreeQuota.countsWhenStopped(duration: m.duration, hasAudio: m.hasAudio) else { return }
        QuotaLedger.record(m.id, seconds: m.duration ?? 0)
    }
}

/// Recordings that stopped with no room to write their meeting.json. On disk
/// they still say "recording", which nothing transcribes until a launch repairs
/// it, and Ata can run for weeks. Tried again here until they save. Nothing is
/// ever deleted to make room.
@MainActor
final class UnsavedRecordings {
    nonisolated static let noticeID = "unsaved"
    nonisolated static var message: String {
        L("Ata couldn't save a recording yet: the disk may be full. What was recorded is still on it. Free up space and Ata saves the meeting by itself.")
    }

    private var waiting: [String: Meeting] = [:]
    private var loop: Task<Void, Never>?
    private let every: TimeInterval
    private let onFiled: @MainActor (Meeting) -> Void

    init(every: TimeInterval = 30, onFiled: @escaping @MainActor (Meeting) -> Void) {
        self.every = every
        self.onFiled = onFiled
    }

    var isEmpty: Bool { waiting.isEmpty }
    func holds(_ id: String) -> Bool { waiting[id] != nil }

    func keep(_ m: Meeting) {
        waiting[m.id] = m
        guard loop == nil else { return }
        loop = Task {
            while !waiting.isEmpty {
                try? await Task.sleep(nanoseconds: UInt64(every * 1_000_000_000))
                await retry()
            }
            loop = nil
        }
    }

    private func retry() async {
        for m in waiting.values.sorted(by: { $0.startedAt < $1.startedAt }) {
            // Its folder is gone: saving would bring back a meeting with no audio.
            guard FileManager.default.fileExists(atPath: m.dir.path) else {
                waiting[m.id] = nil
                continue
            }
            let filed = await Task.detached(priority: .utility) { () -> Meeting? in
                // The last header may not have been written either.
                WavWriter.repairHeader(m.micURL)
                WavWriter.repairHeader(m.systemURL)
                return RecordingEnd.file(m)
            }.value
            guard let filed else { continue }
            waiting[m.id] = nil
            onFiled(filed)
        }
    }
}

/// Work that runs in the background one job at a time, in the order it was
/// given: stopping a recording closes its files and files the meeting here,
/// and the next recording waits for it instead of the person waiting.
@MainActor
final class Finisher {
    private var last: Task<Void, Never>?
    /// Jobs given and not yet over.
    private(set) var pending = 0

    func run(_ work: @escaping @MainActor () async -> Void) {
        let previous = last
        pending += 1
        last = Task {
            await previous?.value
            await work()
            pending -= 1
        }
    }

    /// Returns once every job given so far is over.
    func wait() async {
        await last?.value
    }
}

/// What changes several times a second: the recording clock, the two meters
/// and the transcription's progress. Only the views that show one of them
/// observe this, so a tick redraws a clock, not the whole popover.
@MainActor
final class LiveValues: ObservableObject {
    static let shared = LiveValues()

    @Published var now = Date()
    @Published var micLevel: Float = 0
    @Published var systemLevel: Float = 0
    @Published var transcribeProgress: Double = 0
    @Published var stage: TranscribeStage?
    /// When the running transcription started, and how long this Mac's pace
    /// on earlier meetings says it should take; see `TranscribeETA`.
    var transcribeStartedAt: Date?
    var expectedSeconds: TimeInterval?

    /// The running transcription's time left, as of `now`.
    func remaining(at now: Date) -> TimeInterval? {
        guard let started = transcribeStartedAt else { return nil }
        return TranscribeETA.remaining(progress: transcribeProgress, elapsed: now.timeIntervalSince(started),
                                       expected: expectedSeconds)
    }

    /// Only when the whole percent shown changes: engines report far more often.
    func setProgress(_ p: Double) {
        guard Self.percent(p) != Self.percent(transcribeProgress) else { return }
        transcribeProgress = p
    }

    nonisolated static func percent(_ p: Double) -> Int { Int((max(0, min(1, p)) * 100).rounded(.down)) }
}

enum AVAuthorization {
    static var micUndetermined: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
    }
}
