import AppKit
import AVFoundation
import CoreAudio
import CoreMedia

/// Whether this recording's microphone is the only one in use: the built-in
/// laptop microphone, or the only input device on the machine. A headset or a
/// second mic is someone choosing a microphone that is just them.
enum InputDevices {
    static var isSolo: Bool {
        guard let device = defaultInput() else { return false }
        if transport(device) == kAudioDeviceTransportTypeBuiltIn { return true }
        return inputDevices().count <= 1
    }

    private static func defaultInput() -> AudioDeviceID? {
        var device = AudioDeviceID(kAudioObjectUnknown)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                0, nil, &size, &device)
        guard status == noErr, device != kAudioObjectUnknown else { return nil }
        return device
    }

    private static func transport(_ device: AudioDeviceID) -> UInt32 {
        var value: UInt32 = 0
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return 0 }
        return value
    }

    private static func inputDevices() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return [] }
        return devices.filter { inputChannels($0) > 0 }
    }

    private static func inputChannels(_ device: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: kAudioObjectPropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        return UnsafeMutableAudioBufferListPointer(list).reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

enum RecorderError: LocalizedError, Equatable {
    case micDenied, systemAudioDenied, noMic
    case systemAudio(String)

    var errorDescription: String? {
        switch self {
        case .micDenied: return L("Ata does not have access to the microphone.")
        case .systemAudioDenied: return L("Ata does not have access to system audio (System Audio Recording Only).")
        case .noMic: return L("No active microphone was found.")
        case .systemAudio(let detail): return detail
        }
    }

    var isPermission: Bool { self == .micDenied || self == .systemAudioDenied }
}

/// Thread-safe box that shares the system-audio writer with the capture queue.
private final class WriterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _writer: WavWriter?
    var writer: WavWriter? {
        get { lock.lock(); defer { lock.unlock() }; return _writer }
        set { lock.lock(); _writer = newValue; lock.unlock() }
    }
}

/// Records two tracks at once and recovers from almost anything on its own:
///  - mic.wav    → your microphone (AVAudioEngine). Restarts when you switch microphones,
///                 when the device disappears, or when it stops delivering audio.
///  - system.wav → everything the Mac plays (a Core Audio process tap). Rebuilt when the output
///                 device changes, after sleep, or when it stops delivering audio.
@MainActor
final class Recorder: NSObject {
    private(set) var mic: WavWriter?
    nonisolated private let sysBox = WriterBox()
    var sys: WavWriter? { sysBox.writer }

    private var engine: AVAudioEngine?
    private var tap: SystemAudioTap?
    private var outputWatcher: AudioObjectPropertyListenerBlock?
    /// Above whisper and the call app: Core Audio waits on this queue for every
    /// buffer, and at equal priority a busy transcription made it miss deadlines.
    nonisolated private let sysQueue = DispatchQueue(label: "ai.interactive.ata.system-audio", qos: .userInteractive)
    private var running = false
    private var startedAt = Date()
    /// The "we cannot hear the other side" warning is showing: it clears
    /// itself if their side ever arrives, and never repeats within a call.
    private var silentSystemWarned = false
    private var silentMicWarned = false
    private var observers: [NSObjectProtocol] = []
    private var watchdog: Timer?
    private var micRetry = 0
    private var sysRetry = 0
    private var sysRestarting = false
    private var micRestartPending = false
    /// Only the newest restart of each capture may act. Both retry after a delay,
    /// and the recording can have been stopped, or the capture restarted for
    /// another reason, before that delay is over.
    private var micRetryToken = 0
    private var sysRetryToken = 0
    /// Belongs to the current engine, so it goes when the engine does.
    private var micObserver: NSObjectProtocol?
    /// Access to system audio was taken away mid-recording. The microphone carries on.
    private var systemGaveUp = false
    /// This recording is the microphone alone, so nothing may start the tap:
    /// starting one without permission is what makes macOS ask.
    private var capturesSystem = true

    /// Status messages for the UI (nil = all good).
    var onWarning: ((String?) -> Void)?

    static func hostNow() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    // MARK: - Start / stop

    /// `systemAudio: false` records the microphone alone and never touches the
    /// tap: setup's try-out, and any meeting while Mac audio is refused or still
    /// waiting for its restart.
    func start(in dir: URL, systemAudio: Bool = true) async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw RecorderError.micDenied }

        let t0 = Self.hostNow()
        startedAt = Date()
        silentSystemWarned = false
        silentMicWarned = false
        systemGaveUp = false
        capturesSystem = systemAudio
        mic = try WavWriter(url: dir.appendingPathComponent("mic.wav"), startHostSeconds: t0)
        if systemAudio {
            sysBox.writer = try WavWriter(url: dir.appendingPathComponent("system.wav"), startHostSeconds: t0)
        }
        running = true

        do {
            do {
                try startMic()
            } catch RecorderError.noMic {
                // A Mac with no input device can still record the call. The retry
                // picks up a microphone plugged in later.
                restartMic(reason: "no microphone at start")
            }
            if systemAudio { await install(try await startSystem()) }
        } catch {
            await teardown()
            throw error
        }
        installObservers()
    }

    /// Stops everything, closes the files and returns the recorded duration (s).
    func stop() async -> Double {
        let duration = max(mic?.duration ?? 0, sys?.duration ?? 0)
        formatsSeen = (mic?.inputFormats ?? []) + (sys?.inputFormats ?? [])
        // Taken before the writers close. The ratio is samples against the
        // clock, counted before the silence that pads a short buffer.
        paces = [mic, sys].compactMap { writer in
            guard let writer else { return nil }
            return CapturePace(track: writer.url.lastPathComponent,
                               deliveryRatio: writer.deliveryRatio,
                               corrected: writer.correctedDelivery,
                               formats: writer.inputFormats,
                               fileSeconds: writer.duration,
                               hostSeconds: writer.hostSpan)
        }
        await teardown()
        return duration
    }

    /// The input formats the writers were handed, kept past teardown so the
    /// caller can name them if the recording turns out to be the wrong length.
    private(set) var formatsSeen: [String] = []

    /// How each track's samples compared with the clock. Empty until `stop`.
    private(set) var paces: [CapturePace] = []

    private func teardown() async {
        running = false
        watchdog?.invalidate(); watchdog = nil
        for o in observers {
            NotificationCenter.default.removeObserver(o)
            NSWorkspace.shared.notificationCenter.removeObserver(o)
        }
        observers.removeAll()
        if let outputWatcher { SystemAudioTap.stopWatching(outputWatcher) }
        outputWatcher = nil
        // A retry still waiting out its delay belongs to this recording, not the next.
        micRetryToken += 1; micRestartPending = false; micRetry = 0
        sysRetryToken += 1; sysRestarting = false; sysRetry = 0
        stopMic()
        // Core Audio's teardown blocks whichever thread calls it, with no
        // limit of its own. On the main actor that froze the menu bar, and a
        // stop that never came back left "Wrapping up…" on screen with the
        // meeting never filed. It runs off the main actor now, and stopping
        // waits for it only so long: the writers close either way, and a
        // buffer that arrives after that is ignored by a closed writer.
        let tap = self.tap
        self.tap = nil
        let queue = sysQueue
        let finished = await BoundedWait.run(seconds: Self.teardownLimit) {
            tap?.stop()
            queue.sync {} // make sure the last buffer has been written
        }
        if !finished {
            NSLog("Ata: system audio took over \(Int(Self.teardownLimit)) s to stop; closing the recording anyway")
        }
        mic?.close(); mic = nil
        sysBox.writer?.close(); sysBox.writer = nil
        onWarning?(nil)
    }

    /// How long stopping waits for Core Audio before it closes the files anyway.
    nonisolated static let teardownLimit: Double = 5

    var micLevel: Float { mic?.level ?? 0 }
    var systemLevel: Float { sys?.level ?? 0 }

    /// Buffers arriving is not the same as a side being captured: a tap pointed
    /// at an output the call is not using delivers silence with perfect
    /// attendance, the watchdog above never fires, and the meeting is filed
    /// with the other side of the call missing from it. Nobody finds that out
    /// until they read the transcript.
    ///
    /// So: half a minute in, if you have clearly been heard and their side has
    /// never risen above digital silence, say so while the call can still be
    /// saved. Their side arriving clears it again. (Levels are on the writer's
    /// ≈ −50 dB…0 dB scale, where silence is 0.)
    private func checkForASilentSide() {
        guard !systemGaveUp, let mic, let sys else { return }
        if sys.peakLevel >= 0.01 {
            if silentSystemWarned {
                silentSystemWarned = false
                onWarning?(nil)
            }
            return
        }
        guard !silentSystemWarned, !sysRestarting,
              Date().timeIntervalSince(startedAt) > 30, mic.peakLevel >= 0.05 else { return }
        silentSystemWarned = true
        onWarning?(L("Ata can't hear the other side — check the call's output device"))
    }

    /// The mirror of the above: their side is arriving and yours has been digital
    /// silence all along, the sign of a muted or wrong input. Quiet rooms aren't
    /// digital silence, so someone just listening doesn't trip it.
    nonisolated static func micIsSilent(micPeak: Float, systemPeak: Float, elapsed: TimeInterval) -> Bool {
        elapsed > 30 && micPeak < 0.01 && systemPeak >= 0.05
    }

    /// The mirror of the system-audio warning coming down: the microphone is audible again.
    nonisolated static func clearMicWarning(micPeak: Float, warned: Bool) -> Bool {
        warned && micPeak >= 0.01
    }

    /// A spinner means Ata is retrying. A full disk or a silent side is not that.
    nonisolated static func warningIsRetry(_ text: String) -> Bool {
        text == L("No microphone — retrying…") || text == L("Reconnecting system audio…")
    }

    nonisolated static var diskFullWarning: String {
        L("Ata can't save this recording — the disk may be full. Free up space now.")
    }

    nonisolated static var silentMicrophoneWarning: String {
        L("Ata can't hear your microphone — check it isn't muted")
    }

    nonisolated static var systemLostWarning: String {
        L("Ata lost access to system audio. Your microphone is still being recorded. Allow it again in System Settings, then restart Ata.")
    }

    /// Said again on each pass, like a failed write. Not while the microphone is
    /// missing too: the sentence promises it is being recorded.
    private func checkForLostSystemAudio() {
        guard systemGaveUp, !micRestartPending else { return }
        onWarning?(Self.systemLostWarning)
    }

    private func checkForASilentMicrophone() {
        guard let mic, let sys else { return }
        if mic.peakLevel >= 0.01 {
            if Self.clearMicWarning(micPeak: mic.peakLevel, warned: silentMicWarned) {
                silentMicWarned = false
                onWarning?(nil)
            }
            return
        }
        guard !silentMicWarned, !micRestartPending else { return }
        guard Self.micIsSilent(micPeak: mic.peakLevel, systemPeak: sys.peakLevel,
                               elapsed: Date().timeIntervalSince(startedAt)) else { return }
        silentMicWarned = true
        onWarning?(Self.silentMicrophoneWarning)
    }

    /// Said again on each pass, so a lesser warning can't replace it.
    private func checkForFailedWrites() {
        guard mic?.writeFailed == true || sys?.writeFailed == true else { return }
        onWarning?(Self.diskFullWarning)
    }

    // MARK: - Microphone

    private func startMic() throws {
        guard let writer = mic else { return }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { throw RecorderError.noMic }

        // `nil`, not the format read a moment ago. A cached format is a promise
        // about hardware that may already have changed — and when the two
        // disagree the engine still delivers, tagging every buffer with the
        // format we asked for while the samples are at the device's real rate.
        // The converter then resamples by the wrong ratio and the recording
        // comes out at the wrong speed: unlistenable, transcribed to nonsense,
        // and nothing anywhere says so. Passing nil means the node's own format
        // comes with every buffer, which is the one thing that cannot be stale.
        // The read above stays, but only to tell a missing microphone apart
        // from a working one.
        input.installTap(onBus: 0, bufferSize: 4096, format: nil, block: Self.makeTap(writer))
        engine.prepare()
        try engine.start()
        self.engine = engine
        writer.touch()

        micObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                             object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartMic(reason: "microphone change") }
        }
    }

    /// Created off the MainActor: the block runs on the audio thread.
    nonisolated private static func makeTap(_ writer: WavWriter) -> AVAudioNodeTapBlock {
        return { buffer, when in
            let t: Double? = when.isHostTimeValid ? AVAudioTime.seconds(forHostTime: when.hostTime) : nil
            writer.append(buffer, hostSeconds: t)
        }
    }

    private func stopMic() {
        if let micObserver { NotificationCenter.default.removeObserver(micObserver) }
        micObserver = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
    }

    /// Whether a delayed retry still speaks for the capture it was scheduled for.
    nonisolated static func retryIsCurrent(token: Int, latest: Int, running: Bool) -> Bool {
        running && token == latest
    }

    private func restartMic(reason: String) {
        guard running else { return }
        micRetryToken += 1
        let token = micRetryToken
        NSLog("Ata: restarting the microphone (\(reason))")
        stopMic()
        do {
            try startMic()
            micRetry = 0
            micRestartPending = false
            onWarning?(nil)
        } catch {
            micRetry += 1
            micRestartPending = true
            onWarning?(L("No microphone — retrying…"))
            let delay = min(5.0, 0.5 * Double(micRetry))
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, Self.retryIsCurrent(token: token, latest: self.micRetryToken,
                                                        running: self.running) else { return }
                    self.micRestartPending = false
                    self.restartMic(reason: reason)
                }
            }
        }
    }

    // MARK: - System audio

    /// Asks if it must and starts a tap, but leaves installing it to the caller:
    /// the question can stay open long enough for the recording to have stopped.
    private func startSystem() async throws -> SystemAudioTap {
        // Never start the tap with the question still open: Core Audio delivers
        // nothing until permission exists, and doesn't resume once it's given.
        if SystemAudioPermission.status == .unknown, SystemAudioPermission.canAsk {
            let granted = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                if !SystemAudioPermission.ask({ c.resume(returning: $0) }) { c.resume(returning: true) }
            }
            if !granted { throw RecorderError.systemAudioDenied }
        }
        guard SystemAudioPermission.status != .denied else { throw RecorderError.systemAudioDenied }
        let box = sysBox
        let tap = SystemAudioTap()
        do {
            try tap.start(queue: sysQueue) { buffer, hostSeconds in
                box.writer?.append(buffer, hostSeconds: hostSeconds)
            }
        } catch {
            throw RecorderError.systemAudio(error.localizedDescription)
        }
        return tap
    }

    /// Two taps writing into one track interleave their buffers, and the one
    /// that lost its place is never stopped.
    private func install(_ tap: SystemAudioTap) async {
        let plan = Self.settle(new: tap, current: true, existing: self.tap)
        self.tap = plan.install
        await stopTaps(plan.stop)
        sys?.touch()
    }

    private func stopTaps(_ taps: [SystemAudioTap]) async {
        guard !taps.isEmpty else { return }
        _ = await BoundedWait.run(seconds: Self.teardownLimit) { for tap in taps { tap.stop() } }
    }

    /// Which tap a finished start keeps, and which ones must be stopped. A start
    /// that is no longer current (the recording stopped, or another restart took
    /// over while it waited) keeps nothing and stops its own tap.
    nonisolated static func settle<T: AnyObject>(new: T, current: Bool, existing: T?) -> (install: T?, stop: [T]) {
        guard current else { return (existing, [new]) }
        guard let existing, existing !== new else { return (new, []) }
        return (new, [existing])
    }

    /// Once access has been taken away, a later restart can look like it worked:
    /// the status reads authorized again, but a grant only reaches a process
    /// started after it, so the new tap delivers nothing. Only the next recording
    /// may clear it.
    nonisolated static func gaveUpAfterRestart(wasGivenUp: Bool) -> Bool { wasGivenUp }

    /// Off the main actor and bounded, for the same reason as in `teardown`.
    private func stopSystem() async {
        guard let tap else { return }
        self.tap = nil
        _ = await BoundedWait.run(seconds: Self.teardownLimit) { tap.stop() }
    }

    enum SystemRetry: Equatable { case retry(after: Double), giveUp }

    /// A permission that was taken away doesn't come back to a running process:
    /// a new grant only applies to one started after it. Anything else is worth
    /// trying again.
    nonisolated static func afterSystemFailure(_ error: Error, attempt: Int) -> SystemRetry {
        if (error as? RecorderError) == .systemAudioDenied { return .giveUp }
        return .retry(after: min(10.0, Double(attempt)))
    }

    /// After giving up, only a wake or a new output device gets here, and each is one more try.
    private func restartSystem() {
        guard running, capturesSystem, !sysRestarting else { return }
        sysRestarting = true
        sysRetryToken += 1
        let token = sysRetryToken
        if !systemGaveUp { onWarning?(L("Reconnecting system audio…")) }
        Task { @MainActor in
            await stopSystem()
            retrying: while Self.retryIsCurrent(token: token, latest: sysRetryToken, running: running) {
                do {
                    let tap = try await startSystem()
                    // `stop()` may have run while macOS was asking.
                    let current = Self.retryIsCurrent(token: token, latest: sysRetryToken, running: running)
                    guard current else {
                        await stopTaps(Self.settle(new: tap, current: false, existing: self.tap).stop)
                        break
                    }
                    await install(tap)
                    sysRetry = 0
                    systemGaveUp = Self.gaveUpAfterRestart(wasGivenUp: systemGaveUp)
                    if systemGaveUp { checkForLostSystemAudio() } else { onWarning?(nil) }
                    break
                } catch {
                    sysRetry += 1
                    switch Self.afterSystemFailure(error, attempt: sysRetry) {
                    case .giveUp:
                        NSLog("Ata: no access to system audio any more; recording the microphone only")
                        systemGaveUp = true
                        checkForLostSystemAudio()
                        break retrying
                    case .retry(let delay):
                        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    }
                }
            }
            // A stop already cleared this, and the flag may be the next recording's by now.
            if token == sysRetryToken { sysRestarting = false }
        }
    }

    // MARK: - Watchdog

    private func installObservers() {
        // After the Mac wakes, restart both captures.
        let wake = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.restartMic(reason: "wake from sleep")
                self?.restartSystem()
            }
        }
        observers.append(wake)

        // New output device (headphones, AirPods): the tap's aggregate device was
        // clocked by the old one, so build it again on the new one.
        outputWatcher = SystemAudioTap.watchOutputDevice { [weak self] in
            Task { @MainActor in self?.restartSystem() }
        }

        // Watchdog: if either track stops delivering audio, restart it. The tap
        // delivers silence while nothing plays, so no buffers at all means trouble.
        watchdog = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.running else { return }
                if !self.micRestartPending, let mic = self.mic, Date().timeIntervalSince(mic.lastBufferAt) > 4 {
                    self.restartMic(reason: "microphone not responding")
                }
                if !self.sysRestarting, !self.systemGaveUp, let sys = self.sys, Date().timeIntervalSince(sys.lastBufferAt) > 6 {
                    self.restartSystem()
                }
                self.checkForASilentSide()
                self.checkForASilentMicrophone()
                self.checkForLostSystemAudio()
                self.checkForFailedWrites()
            }
        }
    }
}


/// Runs blocking work on a background thread and waits for it, but not past a
/// limit. True when the work finished in time; false when the wait gave up,
/// in which case the work still runs to its end on its own.
enum BoundedWait {
    static func run(seconds: Double, _ work: @escaping @Sendable () -> Void) async -> Bool {
        let once = Once()
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                work()
                if once.claim() { c.resume(returning: true) }
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds) {
                if once.claim() { c.resume(returning: false) }
            }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }
}
