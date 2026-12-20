#if os(macOS)
import Foundation

/// Ten seconds recorded on the welcome window's third step and written down on
/// the spot, so the first thing Ata transcribes is the person setting it up.
/// Goes through `AppStore.startTrial`, so it is never a meeting, and the audio
/// is deleted as soon as it has been read.
@MainActor
final class TrialRecording: ObservableObject {
    struct Line: Equatable, Identifiable {
        var mine: Bool
        var text: String
        var id: Int
    }

    enum Phase: Equatable {
        case idle, recording
        /// Being transcribed now.
        case writing
        /// Heard, and waiting for Whisper Large: nothing on this Mac can write it yet.
        case waiting
        case done(TrialResult, [Line])
        /// Already localized.
        case failed(String)
    }

    static let limit: TimeInterval = 10

    @Published private(set) var phase: Phase

    private var task: Task<Void, Never>?
    private var stopAsked = false

    init(phase: Phase = .idle) {
        self.phase = phase
    }

    var isOver: Bool {
        switch phase {
        case .done, .waiting, .writing: return true
        case .idle, .recording, .failed: return false
        }
    }

    /// Again after a result, for someone who unmuted or wants to see it twice.
    func start(_ store: AppStore) {
        guard phase != .recording, store.phase == .idle else { return }
        task?.cancel()
        stopAsked = false
        store.startTrial(micOnly: store.setup.systemAudioMissing) { [weak self] started in
            guard let self else {
                // The window closed while capture was starting. Nobody is left to
                // stop it, and the microphone would stay on until Ata quits.
                if started { Task { if let clip = await store.endTrial() { TrialClip.remove(clip) } } }
                return
            }
            guard started else {
                self.phase = .failed(store.lastError ?? L("Ata could not start recording. Try again."))
                store.lastError = nil
                return
            }
            self.phase = .recording
            self.task = Task { await self.run(store) }
        }
    }

    /// Enough said. The ten seconds are a limit, not a wait.
    func stop() { stopAsked = true }

    /// The window is closing. `run` stops a recording still going, and deletes
    /// its own audio on every way out.
    func abandon() {
        stopAsked = true
        task?.cancel()
    }

    private func run(_ store: AppStore) async {
        let began = Date()
        var peakMic: Float = 0
        var peakMac: Float = 0
        while !stopAsked, Date().timeIntervalSince(began) < Self.limit {
            try? await Task.sleep(nanoseconds: 50_000_000)
            peakMic = max(peakMic, store.micLevel)
            peakMac = max(peakMac, store.systemLevel)
        }
        let recorded = await store.endTrial()
        defer { if let recorded { TrialClip.remove(recorded) } }
        let heard = TrialResult(peakMic: peakMic, peakMac: peakMac)
        guard let recorded, !Task.isCancelled else { phase = .idle; return }
        // Only a try-out that ran to the end says anything about the microphone.
        Funnel.count(.testRecording(Funnel.TestOutcome(heard)))
        guard heard.heardMic || heard.heardMac else {
            phase = .done(heard, [])
            return
        }
        phase = .writing
        let lines = await words(in: recorded, heard: heard, setup: store.setup)
        guard !Task.isCancelled else { return }
        phase = .done(heard, lines)
    }

    /// Both sides as lines, the way a transcript reads.
    private func words(in dir: URL, heard: TrialResult, setup: SetupModel) async -> [Line] {
        let language = Pref.d.string(forKey: Pref.language) ?? "auto"
        let ready = await TrialTranscript.readyLanguages(language)
        var engine = TrialTranscript.engine(whisperReady: setup.whisper && setup.model, appleReady: !ready.isEmpty)
        if engine == .waitForModel {
            phase = .waiting
            while !(setup.whisper && setup.model) {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return [] }
            }
            phase = .writing
            engine = .whisper
        }
        var segments: [Segment] = []
        if heard.heardMic {
            segments += await transcribe(dir.appendingPathComponent("mic.wav"), Speakers.me, engine, language, ready)
        }
        if heard.heardMac, !Task.isCancelled {
            segments += await transcribe(dir.appendingPathComponent("system.wav"), Speakers.others, engine, language, ready)
        }
        return Self.lines(segments)
    }

    private func transcribe(_ audio: URL, _ speaker: String, _ engine: TrialTranscript.Engine,
                            _ language: String, _ ready: [String]) async -> [Segment] {
        guard FileManager.default.fileExists(atPath: audio.path) else { return [] }
        do {
            if engine == .appleSpeech {
                return try await AppleSpeechEngine.transcribe(audio: audio, speaker: speaker, language: language,
                                                              plausible: ready, progress: { _ in })
            }
            let model = LocalModel.current
            return try await WhisperScope.adopt("trial") {
                var code = language
                if code == "auto" {
                    let found = await LocalEngine.detectLanguage(audio: audio, model: model)
                    code = LanguageChoice.pick([found], plausible: LanguageChoice.plausible)[0]
                }
                return try await LocalEngine.transcribe(audio: audio, speaker: speaker, model: model,
                                                        language: code, progress: { _ in })
            }
        } catch {
            NSLog("Ata: the try-out could not be transcribed: \(error)")
            return []
        }
    }

    /// In time order, without the echo a laptop's speakers leave in its own
    /// microphone, and with one side's consecutive sentences joined.
    static func lines(_ segments: [Segment]) -> [Line] {
        let spoken = segments.filter { segment in
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return !text.isEmpty && !Transcriber.isNoise(text)
        }
        let kept = Transcriber.removeEcho(spoken, me: Speakers.me).sorted { $0.start < $1.start }
        var out: [Line] = []
        for segment in kept {
            let mine = segment.speaker == Speakers.me
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let last = out.last, last.mine == mine {
                out[out.count - 1].text = last.text + " " + text
            } else {
                out.append(Line(mine: mine, text: text, id: out.count))
            }
        }
        return out
    }
}
#endif
