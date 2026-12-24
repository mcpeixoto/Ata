import Foundation

enum TranscriberError: LocalizedError {
    case whisperMissing, modelMissing, noAudio, cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .whisperMissing: return L("Ata's transcription program is missing. Install Ata again to fix it.")
        case .modelMissing: return L("The transcription model has not been downloaded yet.")
        case .noAudio: return L("No audio was found for this meeting.")
        case .cancelled: return L("Transcription was stopped.")
        case .failed(let reason): return reason
        }
    }
}

struct Segment: Codable, Equatable, Sendable {
    let speaker: String
    let start: Int // ms
    let end: Int   // ms
    let text: String
    /// Word timings, when the engine provides them. Used to split a segment
    /// where the speaker changes, since Whisper's segments ignore turns.
    var words: [Word] = []

    struct Word: Codable, Equatable, Sendable {
        let start: Int // ms
        let end: Int   // ms
        let text: String
    }

    /// The same segment, `ms` later: for a piece transcribed on its own.
    func shifted(by ms: Int) -> Segment {
        Segment(speaker: speaker, start: start + ms, end: end + ms, text: text,
                words: words.map { Word(start: $0.start + ms, end: $0.end + ms, text: $0.text) })
    }
}

/// Which backend produces the transcript.
enum Engine: String, CaseIterable {
    /// whisper.cpp on this Mac. Nothing leaves the machine.
    case local
    /// Apple's on-device speech recognition (macOS 26, iOS 26). Nothing leaves the device.
    case apple

    /// Every engine runs on this device. A stored record naming an engine Ata no
    /// longer has (older meetings say "openai") isn't one, so it reads as not local.
    var isLocal: Bool { true }

    /// Only whisper.cpp has to be installed before it can transcribe; Apple's
    /// engine downloads its own language model when it first needs it.
    var needsWhisper: Bool { self == .local }

    static var current: Engine {
        Engine(rawValue: Pref.d.string(forKey: Pref.engine) ?? Engine.local.rawValue) ?? .local
    }
}

/// Everything the transcription job needs, captured when the job is queued so
/// changing a setting mid-run cannot alter a transcript already in flight.
struct TranscribeOptions: Sendable {
    var engine: Engine
    var myName: String
    var language: String
    var localModel: String
    var recogniseVoices: Bool = false
    /// Take the others out of the microphone track before transcribing it; see EchoCanceller.
    var cancelEcho: Bool = true
    var summarize: Bool
    /// `Pref.summaryTemplate`: which shape the notes take.
    var summaryTemplate: String = SummaryTemplate.standard.rawValue
    /// `Pref.dictionary` as typed; resolved into `vocabulary` when a run starts.
    var dictionary: String = ""
    /// Names and words to spell right: the dictionary plus everyone named in
    /// People. Built by `Transcriber`, where the voice library is at hand.
    var vocabulary: [String] = []
    /// Reuse segments transcribed while the meeting was still recording.
    /// A "Transcribe again" from the meeting window turns this off: that run
    /// is the whole file, whatever live work did or didn't finish.
    var useLiveState = true

    /// The model that will actually run, for records and file names.
    var modelID: String {
        switch engine {
        case .local: return localModel
        case .apple: return AppleSpeechEngine.modelID
        }
    }

    static func current() -> TranscribeOptions {
        TranscribeOptions(
            engine: Engine.current,
            myName: Pref.myNameOrDefault,
            language: Pref.d.string(forKey: Pref.language) ?? "auto",
            localModel: LocalModel.current.id,
            recogniseVoices: Pref.d.bool(forKey: Pref.recogniseVoices),
            cancelEcho: Pref.d.bool(forKey: Pref.cancelEcho),
            summarize: Pref.d.bool(forKey: Pref.summarize),
            summaryTemplate: Pref.d.string(forKey: Pref.summaryTemplate) ?? SummaryTemplate.standard.rawValue,
            dictionary: Pref.d.string(forKey: Pref.dictionary) ?? "")
    }

    /// The current settings, with a meeting's one-off engine/model choice on top.
    static func current(for meeting: Meeting) -> TranscribeOptions {
        var o = current()
        guard let override = meeting.override else { return o }
        // "Transcribe again with…" is a full run. Live coverage was made with
        // the settings of the recording, not with the engine just picked.
        o.useLiveState = false
        if let language = override.language { o.language = language }
        // An engine Ata no longer has (a meeting queued with OpenAI) runs on this device.
        guard let engine = Engine(rawValue: override.engine) else { return o }
        o.engine = engine
        switch engine {
        case .local: o.localModel = override.model
        case .apple: break // one model, chosen by language
        }
        return o
    }
}

/// Meetings sent back through "Transcribe again". Live coverage belongs to the
/// first pass; a request from the meeting window or the menu runs the whole file.
enum LiveReuse {
    private static let ids = LockedValue<Set<String>>([])

    static func decline(_ id: String) { ids.withLock { _ = $0.insert(id) } }
    static func declined(_ id: String) -> Bool { ids.withLock { $0.contains(id) } }
    static func forget(_ id: String) { ids.withLock { _ = $0.remove(id) } }
}

/// The transcript as data: segments with speaker *labels* rather than names,
/// saved as transcript.json next to transcript.md so the Markdown can be
/// redrawn when a voice gets a name, without transcribing again.
struct StoredTranscript: Codable, Equatable {
    struct Line: Codable, Equatable {
        var start: Int // ms
        var end: Int   // ms
        var text: String
        /// `Speakers.me`, `Speakers.others`, or a diarized label like "S1".
        var speaker: String
        /// When each word was said, for following along while the meeting plays.
        /// Absent in transcripts from before Ata 2.5 and from engines without word times.
        var words: [Word]? = nil
    }

    struct Word: Codable, Equatable {
        var start: Int // ms
        var end: Int   // ms
        var text: String
    }

    var segments: [Line]
    var coarse: Bool
    var summary: String?
    var engine: String
    var model: String
    /// `TrackHealth` raw value when a side of the recording held no sound, so
    /// the transcript can say so at the top instead of quietly missing a side.
    /// Absent in transcripts from before the check existed.
    var health: String? = nil

    func save(to url: URL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try Coordinated.write(e.encode(self), to: url)
    }

    /// Without the lines of these speaker labels: voices left out of transcripts.
    func excluding(_ labels: Set<String>) -> StoredTranscript {
        guard !labels.isEmpty else { return self }
        var t = self
        t.segments.removeAll { labels.contains($0.speaker) }
        return t
    }

    /// Nil, too, while the file is still in iCloud: reading it would wait for the download.
    static func load(from url: URL) -> StoredTranscript? {
        guard let file = CloudFiles.readable(url), let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(StoredTranscript.self, from: data)
    }
}

/// Speaker labels and how they become names.
enum Speakers {
    static let me = "me"
    static let others = "others"

    /// The cluster Ata takes for you without recognising your voice. It reads as
    /// you in the transcript, but the library is handed it under this label so it
    /// is learned as an ordinary voice: marking a guess as "you" would put your
    /// name on someone else for good, and dropping it — which is what Ata used to
    /// do — left the person it mistook for you with no row to correct.
    static let guessedMe = "me?"

    /// The labels in this meeting whose voice the user left out of transcripts.
    static func leftOut(for meeting: Meeting) -> Set<String> {
        guard let map = MeetingVoices.load(for: meeting) else { return [] }
        return leftOut(map: map, library: VoiceLibrary())
    }

    /// Same rules as `leftOut(for:)`. `Ata --mcp` passes a library that does not write.
    static func leftOut(map: MeetingVoices?, library: VoiceLibrary) -> Set<String> {
        guard let map else { return [] }
        return Set(map.speakers.compactMap { s in
            s.voiceID.flatMap { library.voice($0) }?.isExcluded == true ? s.label : nil
        })
    }

    /// Label → name for one meeting: you, a named voice, "Speaker 2", or "Others".
    static func names(for meeting: Meeting, myName: String) -> (String) -> String {
        let map = MeetingVoices.load(for: meeting)
        // No speakers file: nothing to look up, and no reason to open the library.
        let library = map == nil ? nil : VoiceLibrary()
        return names(map: map, library: library, myName: myName)
    }

    /// Same rules as `names(for:myName:)`, with a library the caller already loaded.
    static func names(map: MeetingVoices?, library: VoiceLibrary?, myName: String) -> (String) -> String {
        return { label in
            switch label {
            case me: return myName
            case others: return L("Others")
            default:
                if let speaker = map?.speakers.first(where: { $0.label == label }) {
                    if let id = speaker.voiceID, let voice = library?.voice(id) {
                        // Not `myName` for a voice you marked as yourself: in the very
                        // meeting where that mark matters, the "me" label is the guess
                        // that got you wrong, and two labels would read as one person.
                        // Marking a voice fixes the meetings after it; "Transcribe
                        // again" fixes this one, now that Ata knows your voice.
                        return voice.displayName
                    }
                    if let name = speaker.name, !name.isEmpty { return name }
                }
                return L("Speaker %@", String(label.drop { !$0.isNumber }))
            }
        }
    }
}

/// What a finished run produced: its record, and where the transcript it
/// replaced was moved, if there was one.
struct TranscriptionOutcome {
    let record: TranscriptionRecord
    let archivedPrevious: String?
}

/// Picks a language per track when the setting is "Automatic".
///
/// whisper's own auto-detect decides once per file from its first seconds, and
/// in testing it was confidently wrong surprisingly often: UK English came out
/// as Welsh at p 0.89–0.99, and short clips of a quiet microphone track as
/// Russian or Bulgarian. So a detection only counts if it is confident *and*
/// a language the user plausibly speaks.
enum LanguageChoice {
    static let confidence = 0.8

    /// Languages from the user's macOS language list, plus English.
    static var plausible: [String] {
        var codes = Locale.preferredLanguages.compactMap { Locale(identifier: $0).language.languageCode?.identifier }
        codes.append("en")
        var seen = Set<String>()
        return codes.filter { seen.insert($0).inserted }
    }

    /// Pieces shorter than this keep their neighbours' language: a lone "okay"
    /// is not a switch to English.
    static let minRunSeconds = 3.0

    /// Consecutive pieces of one track that share a language.
    struct Run: Equatable {
        var pieces: Range<Int>
        var language: String
    }

    /// A language per stretch of speech, for someone who switches between
    /// languages in one call. Each piece is decided by the same rule as a whole
    /// track; a piece that is unsure or too short takes the language before it
    /// (or, at the start, the first one that is sure).
    static func runs(_ detections: [(code: String, p: Double)?], seconds: [Double],
                     plausible: [String], fallback: String) -> [Run] {
        let sure = detections.indices.map { i -> String? in
            guard let d = detections[i], d.p >= confidence, plausible.contains(d.code),
                  seconds[i] >= minRunSeconds else { return nil }
            return d.code
        }
        var previous = sure.compactMap { $0 }.first ?? fallback
        var out: [Run] = []
        for (i, s) in sure.enumerated() {
            let language = s ?? previous
            previous = language
            if let last = out.last, last.language == language {
                out[out.count - 1].pieces = last.pieces.lowerBound..<(i + 1)
            } else {
                out.append(Run(pieces: i..<(i + 1), language: language))
            }
        }
        return out
    }

    /// One language per track, in the order given.
    static func pick(_ detections: [(code: String, p: Double)?], plausible: [String]) -> [String] {
        let confident = detections.map { d -> String? in
            guard let d, d.p >= confidence, plausible.contains(d.code) else { return nil }
            return d.code
        }
        // Unsure tracks borrow a confident answer from another track, else the main language.
        let fallback = confident.compactMap { $0 }.first ?? plausible.first ?? "en"
        return confident.map { $0 ?? fallback }
    }
}

/// What a transcription is doing now, for the line under the meeting in the list.
enum TranscribeStage: Equatable, Sendable {
    case preparing, languages, speechModel, speech, voices, summary

    var label: String {
        switch self {
        case .preparing: return L("Preparing the audio…")
        case .languages: return L("Detecting languages…")
        case .speechModel: return L("Downloading speech model…")
        case .speech: return L("Transcribing…")
        case .voices: return L("Recognising voices…")
        case .summary: return L("Writing the summary…")
        }
    }
}

/// Runs a transcription end to end: picks the engine per track, merges the two
/// tracks into one timeline, drops microphone echo and writes the Markdown.
enum Transcriber {
    /// Where the bar stands as each stage starts. Recognising voices and
    /// writing the summary take minutes on an hour-long meeting; with speech
    /// filling the bar to 97 % and nothing after, it looked stuck.
    enum ProgressShare {
        /// Reading the tracks and taking the echo out, before any speech.
        static let prepared = 0.05
        static let speech = 0.85
        static let summary = 0.93

        /// Where each track's part of the speech stretch starts, and how much
        /// of it the track gets: in proportion to how much sound it holds,
        /// since whisper skips the silence. Halves, as before, sat at 50 %
        /// for most of a call and then raced through a near-silent mic.
        /// Every track keeps a tenth of the share, so one that holds almost
        /// nothing still moves the bar while its model loads.
        static func trackSpans(audible: [Double]) -> [(base: Double, span: Double)] {
            guard !audible.isEmpty else { return [] }
            let total = audible.reduce(0) { $0 + max(0, $1) }
            let floor = 0.1 / Double(audible.count)
            let raw = audible.map { total > 0 ? max(0, $0) / total : 1 / Double(audible.count) }
            let lifted = raw.map { max($0, floor) }
            let sum = lifted.reduce(0, +)
            var at = 0.0
            return lifted.map { w in
                defer { at += w / sum }
                return (at, w / sum)
            }
        }

        /// The whole bar's value for `p` of the speech stretch.
        static func forSpeech(_ p: Double) -> Double { prepared + (speech - prepared) * min(max(p, 0), 1) }
    }

    /// Echo cancellation, on the whole tracks and on a live chunk: on when the
    /// setting is on, the system side is actually audible, and this microphone
    /// is one the others can leak into.
    static func cancelsEcho(_ options: TranscribeOptions, audible: Double, soloMicrophone: Bool,
                            systemLevels: [UInt8]?) -> Bool {
        options.cancelEcho && audible >= TrackHealth.silentBelowSeconds
            && SpeakerRoute.removesEcho(soloMicrophone: soloMicrophone, systemLevels: systemLevels)
    }

    /// One track, on whichever engine `options` names. Live chunks and the final
    /// pass both come through here, so a chunk and the tail of the same meeting
    /// are read the same way.
    static func transcribeTrack(audio: URL, speaker: String, options: TranscribeOptions, language: String,
                                progress: @escaping @Sendable (Double) -> Void,
                                stage: @escaping @Sendable (TranscribeStage) -> Void = { _ in })
        async throws -> [Segment] {
        switch options.engine {
        case .local:
            guard let model = LocalModel.find(options.localModel), model.isInstalled else {
                throw TranscriberError.modelMissing
            }
            if options.language == "auto", LanguageChoice.plausible.count > 1 {
                // Someone who speaks more than one language may switch mid-call:
                // each stretch of speech is transcribed in its own language.
                return try await LocalEngine.transcribeMixed(audio: audio, speaker: speaker,
                                                             model: model, fallback: language,
                                                             plausible: LanguageChoice.plausible,
                                                             progress: progress, stage: stage)
            }
            return try await LocalEngine.transcribe(audio: audio, speaker: speaker,
                                                    model: model, language: language, progress: progress)
        case .apple:
            return try await AppleSpeechEngine.transcribe(audio: audio, speaker: speaker,
                                                          language: options.language,
                                                          plausible: LanguageChoice.plausible,
                                                          progress: progress, stage: stage)
        }
    }

    /// Lines already transcribed while recording, then the tail transcribed on
    /// its own, shifted onto the meeting's clock. Sorted, so the join reads in
    /// the same order as a pass that saw the whole track at once.
    static func mergeLive(stored: [Segment], tail: [Segment], tailOffsetMs: Int) -> [Segment] {
        let shifted = tail.map { $0.shifted(by: tailOffsetMs) }
        return (stored + shifted).sorted { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            if lhs.end != rhs.end { return lhs.end < rhs.end }
            return lhs.speaker < rhs.speaker
        }
    }

    static func transcribe(_ meeting: Meeting, options: TranscribeOptions,
                           progress: @escaping @Sendable (Double) -> Void,
                           stage: @escaping @Sendable (TranscribeStage) -> Void = { _ in })
        async throws -> TranscriptionOutcome {
        // whisper-cli started below is this meeting's, so a live chunk of the
        // next recording can tell it apart from its own.
        try await WhisperScope.adopt(meeting.id) {
            try await transcribeNow(meeting, options: options, progress: progress, stage: stage)
        }
    }

    private static func transcribeNow(_ meeting: Meeting, options: TranscribeOptions,
                                      progress: @escaping @Sendable (Double) -> Void,
                                      stage: @escaping @Sendable (TranscribeStage) -> Void)
        async throws -> TranscriptionOutcome {
        let started = Date()
        var meeting = meeting
        LiveTranscriber.removeScratch(in: meeting.dir)
        stage(.preparing)
        var options = options
        // The words Ata should get right, resolved now that the voice library
        // can be read: what the user typed, plus everyone they have named.
        options.vocabulary = Vocabulary.terms(userText: options.dictionary,
                                              names: VoiceLibrary().voices.compactMap(\.name) + [options.myName])

        // Audio from another device may still be in iCloud: fetched now, the first time it's needed.
        let sources = [meeting.micAudioURL, meeting.systemAudioURL].compactMap { $0 }
        if !CloudFiles.areLocal(sources) {
            let downloaded = await CloudFiles.download(sources)
            guard downloaded else { throw CloudFiles.Failure.notDownloaded }
        }

        // Only tracks with at least ~0.5 s of audio are worth sending to an engine.
        var prepared: [(speaker: String, audio: URL, temporary: Bool)] = []
        defer {
            for track in prepared where track.temporary {
                try? FileManager.default.removeItem(at: track.audio)
            }
        }
        for (speaker, source) in [(Speakers.me, meeting.micAudioURL), (Speakers.others, meeting.systemAudioURL)] {
            guard let source, Paths.fileSize(source) > 1_000 else { continue }
            if source.pathExtension.lowercased() == "wav" {
                prepared.append((speaker, source, false))
            } else {
                // The WAV was compressed after an earlier run: decode it back.
                let temp = source.deletingPathExtension().appendingPathExtension("decoded.wav")
                prepared.append((speaker, temp, true))  // listed first, so a failed decode is cleaned up too
                try AudioFiles.decodeToWAV(source, to: temp)
            }
        }
        guard !prepared.isEmpty else { throw TranscriberError.noAudio }

        // How much sound each track actually held, from the levels the player
        // will draw anyway. A track can be the right length, perfectly valid,
        // and silent from end to end — the tap pointed at an output the call
        // was not using — and nothing else in this run would ever notice.
        let micAudible = prepared.first { $0.speaker == Speakers.me }
            .flatMap { try? Waveform.levels($0.audio) }.map(SpeakerRoute.audibleSeconds) ?? 0
        let systemPrepared = prepared.first { $0.speaker == Speakers.others }
        let systemLevels = systemPrepared.flatMap { try? Waveform.levels($0.audio) }
        let systemAudible = systemLevels.map(SpeakerRoute.audibleSeconds) ?? 0

        // Without headphones the microphone also hears the others, whose words then
        // came out a second time as yours. Clean a copy of the microphone track against
        // what the speakers played; the recording itself is never changed. Against a
        // silent reference there is no echo to find, so the pass (the most expensive
        // one in this run) is skipped rather than run to prove it. On the laptop's
        // one microphone the same pass is skipped unless that track really is a
        // call: a chime is not the other people, and they only exist on this mic.
        if cancelsEcho(options, audible: systemAudible, soloMicrophone: meeting.soloMicrophone == true,
                       systemLevels: systemLevels),
           let micIndex = prepared.firstIndex(where: { $0.speaker == Speakers.me }),
           let system = prepared.first(where: { $0.speaker == Speakers.others }) {
            let mic = prepared[micIndex]
            let cleaned = meeting.micURL.deletingPathExtension().appendingPathExtension("echo-cancelled.wav")
            do {
                if let result = try EchoCanceller.clean(mic: mic.audio, reference: system.audio, to: cleaned) {
                    NSLog("Ata: removed the others' voices from the microphone in \(result.blocksCancelled) of "
                          + "\(result.blocks) blocks (delay \(Int(result.delayMs)) ms, drift "
                          + String(format: "%.1f", result.driftPPM) + " ppm)")
                    if mic.temporary { try? FileManager.default.removeItem(at: mic.audio) }
                    prepared[micIndex] = (Speakers.me, cleaned, true)
                }
            } catch {
                // A transcript is never lost to echo cancellation: use the microphone as recorded.
                try? FileManager.default.removeItem(at: cleaned)
                NSLog("Ata: echo cancellation failed, using the microphone as recorded: \(error.localizedDescription)")
            }
        }
        // The player's waveform, from the tracks as transcribed: with the echo taken out,
        // the others don't show up in your lane.
        let micTrack = prepared.first(where: { $0.speaker == Speakers.me })?.audio
        let systemTrack = prepared.first(where: { $0.speaker == Speakers.others })?.audio
        if let waveform = try? Waveform.compute(mic: micTrack, system: systemTrack) {
            try? waveform.write(to: meeting.waveformURL)
        }
        let audioSeconds = prepared.reduce(0) { $0 + WavWriter.duration(of: $1.audio) }

        // Live chunks are an accelerator. A file that does not match this run
        // (other engine, coverage past the end, or the user asked to start over)
        // is ignored and the tracks are transcribed whole, as they always were.
        let live = LiveState.load(from: meeting.liveURL).flatMap { saved -> LiveState? in
            let frames = prepared.map { LiveAudio.samples(in: $0.audio) }
            return saved.matches(options: options, trackFrames: frames) ? saved : nil
        }

        // The local engine gets an explicit language per track; see LanguageChoice.
        // A live file already decided, once, on its first chunk.
        var languages = Array(repeating: options.language, count: prepared.count)
        if let live {
            let fallback = options.language == "auto" ? (LanguageChoice.plausible.first ?? "en") : options.language
            languages = prepared.map { live.languages[$0.speaker] ?? fallback }
        } else if options.engine == .local, options.language == "auto", let model = LocalModel.find(options.localModel) {
            stage(.languages)
            var detections: [(code: String, p: Double)?] = []
            for track in prepared { detections.append(await LocalEngine.detectLanguage(audio: track.audio, model: model)) }
            languages = LanguageChoice.pick(detections, plausible: LanguageChoice.plausible)
        }

        progress(ProgressShare.prepared)
        let spans = ProgressShare.trackSpans(audible: prepared.map {
            $0.speaker == Speakers.me ? micAudible : systemAudible
        })
        let tailDir = live == nil ? nil : meeting.dir.appendingPathComponent(
            "live-\(UUID().uuidString.prefix(8))", isDirectory: true)
        if let tailDir {
            try FileManager.default.createDirectory(at: tailDir, withIntermediateDirectories: true)
        }
        defer { if let tailDir { try? FileManager.default.removeItem(at: tailDir) } }
        var segments: [Segment] = []
        for (i, track) in prepared.enumerated() {
            // Taken over by another device, or Ata is quitting: the next track
            // does not start. Language detection above reports a cancelled run
            // as no answer, so this is where it is noticed.
            if Task.isCancelled { throw TranscriberError.cancelled }
            let (base, span) = spans[i]
            let step: @Sendable (Double) -> Void = { p in progress(ProgressShare.forSpeech(base + p * span)) }
            stage(.speech)
            let stored = live?.segments.filter { $0.speaker == track.speaker } ?? []
            if let live, let tailDir {
                let total = LiveAudio.samples(in: track.audio)
                let start = live.coveredUntilFrame
                // The last fraction of a second is not worth a model load; the
                // lines already saved cover the meeting.
                if total - start < LiveCut.minTailFrames {
                    segments += stored
                    continue
                }
                let file = tailDir.appendingPathComponent("\(i).wav")
                try AudioFiles.copySamples(track.audio, start..<total, to: file)
                let tail = try await transcribeTrack(audio: file, speaker: track.speaker, options: options,
                                                     language: languages[i], progress: step, stage: stage)
                // The tail file starts at `start`, so its clock is that far behind the meeting's.
                let offset = start * 1000 / Int(WavWriter.sampleRate)
                segments += mergeLive(stored: stored, tail: tail, tailOffsetMs: offset)
            } else {
                segments += try await transcribeTrack(audio: track.audio, speaker: track.speaker, options: options,
                                                      language: languages[i], progress: step, stage: stage)
            }
        }

        // Echo removal compares what both tracks said at the same moment.
        segments = removeEcho(segments, me: Speakers.me)

        // A run without voice recognition leaves no stale speaker map behind.
        try? FileManager.default.removeItem(at: meeting.speakersURL)
        if options.recogniseVoices, let diarizer = Diarization.current {
            progress(ProgressShare.speech)
            stage(.voices)
            segments = await recogniseSpeakers(segments, meeting: meeting, diarizer: diarizer,
                                               system: prepared.first { $0.speaker == Speakers.others }?.audio,
                                               mic: prepared.first { $0.speaker == Speakers.me }?.audio)
        }

        var stored = StoredTranscript(
            segments: segments.map { s in
                StoredTranscript.Line(start: s.start, end: s.end, text: s.text, speaker: s.speaker,
                                      words: s.words.isEmpty ? nil : s.words.map {
                                          StoredTranscript.Word(start: $0.start, end: $0.end, text: $0.text)
                                      })
            },
            coarse: false, summary: nil, engine: options.engine.rawValue, model: options.modelID)

        // Said at the top of the transcript, where the person reading it will
        // see it, rather than only in a log: a side of this call was never
        // captured, and the transcript is missing it.
        let health = TrackHealth.judge(duration: prepared.map { WavWriter.duration(of: $0.audio) }.max() ?? 0,
                                       micAudible: micAudible, systemAudible: systemAudible,
                                       systemPresent: systemPrepared != nil)
        if meeting.systemAudioCorrupt == true {
            stored.health = TrackHealth.systemAudioCorrupt.rawValue
            if let warning = TrackHealth.systemAudioCorrupt.warning { NSLog("Ata: %@", warning) }
        } else if let warning = health.warning {
            stored.health = health.rawValue
            NSLog("Ata: %@", warning)
        }

        if options.summarize, !segments.isEmpty {
            progress(ProgressShare.summary)
            stage(.summary)
            let draft = render(stored, meeting: meeting, names: Speakers.names(for: meeting, myName: options.myName))
            if let summary = await Summarizer.summarize(markdown: draft, options: options) {
                stored.summary = summary
                // Before the transcript is drawn: its first line is the title. Read
                // fresh, for a meeting renamed while it was being transcribed.
                meeting.name = Library.load(meeting.id)?.name ?? meeting.name
                meeting.name = await MeetingNaming.tag(for: meeting, summary: summary) ?? meeting.name
            }
        }
        let md = render(stored, meeting: meeting, names: Speakers.names(for: meeting, myName: options.myName))

        // A device that took this meeting over while this one was away owns it now:
        // its transcript stays, and this run ends without writing.
        if let claim = meeting.claim, !Meeting.mayFinish(.done, over: Library.load(meeting.id), by: claim.device) {
            throw TranscriberError.cancelled
        }
        // An earlier transcript still in iCloud is fetched, so it can go into versions/.
        if !CloudFiles.areLocal(meeting.transcriptFiles) {
            _ = await CloudFiles.download(meeting.transcriptFiles, timeout: 120)
        }
        // Never overwrite an earlier transcript: move it into versions/ first.
        let archived = try replaceTranscript(of: meeting, with: md)
        try stored.save(to: meeting.storedTranscriptURL)
        if let name = meeting.name, !name.manual { MeetingNaming.adopt(name, for: meeting.id) }
        // Only now: a failed run leaves live.json, and the next attempt can still use it.
        try? FileManager.default.removeItem(at: meeting.liveURL)

        let talk = talkTime(segments, me: Speakers.me, coarse: false)
        let record = TranscriptionRecord(
            engine: options.engine.rawValue,
            model: options.modelID,
            finishedAt: Date(),
            audioSeconds: audioSeconds,
            processingSeconds: Date().timeIntervalSince(started),
            costUSD: 0,
            words: segments.reduce(0) { $0 + wordCount($1.text) },
            mySpeechSeconds: talk.me,
            othersSpeechSeconds: talk.others,
            archivedAs: nil)
        return TranscriptionOutcome(record: record, archivedPrevious: archived)
    }

    // MARK: - Voices

    /// Splits the lines by speaker and matches each speaker against the voice
    /// library: the "others" lines of a call, or, for a meeting in the room with
    /// no system track to speak of, the microphone's. Anything going wrong here
    /// leaves the lines as they were: a transcript is never lost to voice recognition.
    private static func recogniseSpeakers(_ segments: [Segment], meeting: Meeting, diarizer: Diarizer,
                                          system: URL?, mic: URL?) async -> [Segment] {
        // The waveform was just drawn from these same tracks; read only if it wasn't.
        // A read that fails says nothing about the track. Calling it silent sent a
        // real call down the in-person path, where the microphone — your voice
        // plus the others' echo — was diarized as a room.
        let systemLevels: [UInt8]? = system.flatMap { url in
            Waveform.read(from: meeting.waveformURL)?.others ?? (try? Waveform.levels(url))
        }
        // How much of the system track came back as words. Nil when there was no
        // system track to transcribe, so a missing file stays "in person" on the
        // waveform alone.
        let systemSpeech: Double? = system.map { _ in
            segments.reduce(0.0) { sum, s in
                guard s.speaker == Speakers.others else { return sum }
                return sum + Double(max(0, s.end - s.start)) / 1000
            }
        }
        let choice = SpeakerRoute.decision(systemLevels: systemLevels, hasMic: mic != nil,
                                           systemUnreadable: system != nil && systemLevels == nil,
                                           systemSpeechSeconds: systemSpeech,
                                           soloMicrophone: meeting.soloMicrophone == true)
        switch choice.route {
        case .call:
            break
        case .inPerson:
            guard let mic else { return segments }
            if choice.discardSystemLines {
                NSLog("Ata: the system track barely transcribed — telling the voices on the microphone apart")
            }
            // Every line goes in, the system track's too: see `splitMicrophoneLines`.
            return await recogniseInPerson(segments, meeting: meeting, diarizer: diarizer, mic: mic)
        case .nobody:
            return segments
        }

        var speakers: [MeetingSpeaker] = []
        var turns: [SpeakerTurn] = []
        var relabelled = segments

        if let system {
            do {
                let found = try await diarizer.diarize(system)
                // Whatever the diarizer calls them, they become S1, S2… in order of first appearance.
                var rename: [String: String] = [:]
                for t in found.turns.sorted(by: { $0.start < $1.start }) where rename[t.label] == nil {
                    rename[t.label] = "S\(rename.count + 1)"
                }
                turns = found.turns.map { SpeakerTurn(start: $0.start, end: $0.end, label: rename[$0.label] ?? $0.label) }
                for (raw, label) in rename {
                    guard let e = found.embeddings[raw] else { continue }
                    let seconds = turns.filter { $0.label == label }.reduce(0.0) { $0 + Double($1.end - $1.start) / 1000 }
                    speakers.append(MeetingSpeaker(label: label, embedding: e, seconds: seconds, voiceID: nil))
                }
                relabelled = segments.flatMap { s -> [Segment] in
                    guard s.speaker == Speakers.others else { return [s] }
                    return SpeakerAssignment.split(s, turns: turns)
                }
            } catch {
                NSLog("Ata: diarization failed: \(error.localizedDescription)")
                return segments
            }
        }
        // Learned as your voice (`Voice.isMe`), which is how a later meeting in the
        // room knows which of its speakers is you — but only when the microphone
        // really was one person. Three seconds of anything playing is enough to
        // route a meeting held in the room down this path, and there the
        // microphone is the whole room: learning its loudest speaker as you put
        // your name on a colleague and kept it. The laptop's one microphone is
        // that room even on a call, and it is diarized below instead of learned
        // whole.
        if !choice.diarizeMicrophone, let mic,
           let main = try? await diarizer.mainSpeaker(mic, minimumSecondsToLearn: FluidDiarizer.minimumSecondsToLearn) {
            if main.share >= Self.micIsOneVoiceShare {
                speakers.append(MeetingSpeaker(label: Speakers.me, embedding: main.embedding, seconds: 0, voiceID: nil))
            } else {
                NSLog("Ata: the microphone held several voices (%.0f%% main speaker); not learned as yours",
                      main.share * 100)
            }
        }

        // Saved even when nobody could be fingerprinted. The turns are what split
        // the lines and what the meeting screen lists its speakers from; throwing
        // them away left a transcript full of "Speaker 1" beside a People tab
        // claiming nobody else spoke, and "Transcribe again" as the only offer.
        let found = speakers
        let assigned = found.isEmpty
            ? []
            : await MainActor.run { PeopleModel.shared.assign(found, meetingID: meeting.id) }
        if choice.diarizeMicrophone, let mic {
            if let system, !assigned.isEmpty { await cutSamples(for: assigned, turns: turns, from: system) }
            let labels = assigned.map(\.label) + turns.map(\.label)
            return await recogniseInPerson(relabelled, meeting: meeting, diarizer: diarizer, mic: mic,
                                           priorSpeakers: assigned, priorTurns: turns,
                                           othersFrom: nextSpeakerNumber(labels))
        }
        if !assigned.isEmpty || !turns.isEmpty {
            try? MeetingVoices(speakers: assigned, turns: turns).save(for: meeting)
        }
        if let system, !assigned.isEmpty { await cutSamples(for: assigned, turns: turns, from: system) }
        return relabelled
    }

    /// The next `S` number after the ones already given to the system track,
    /// so the people on the microphone are not also called S1.
    private static func nextSpeakerNumber(_ labels: [String]) -> Int {
        let used = labels.compactMap { label -> Int? in
            guard label.hasPrefix("S"), let n = Int(label.dropFirst()), n > 0 else { return nil }
            return n
        }
        return (used.max() ?? 0) + 1
    }

    /// One microphone, several people: the microphone is diarized, the speaker
    /// who is you keeps your lines (see `InPerson.me`), and everyone else is
    /// matched and named like the others on a call.
    /// The microphone's lines split among the speakers found on it; every
    /// other line exactly as it was.
    ///
    /// When a loud system track came back with little speech
    /// (`discardSystemLines`), the microphone is the conversation and it is
    /// the track diarized — but whatever the system track did transcribe stays,
    /// as the other side. Those lines used to be dropped before this point, and
    /// a remote participant on a noisy line, whose speech filled under a
    /// quarter of their audible seconds, lost every word they said.
    static func splitMicrophoneLines(_ segments: [Segment], turns: [SpeakerTurn]) -> [Segment] {
        segments.flatMap { s -> [Segment] in
            guard s.speaker == Speakers.me else { return [s] }
            return SpeakerAssignment.split(s, turns: turns)
        }
    }

    private static func recogniseInPerson(_ segments: [Segment], meeting: Meeting, diarizer: Diarizer,
                                          mic: URL, priorSpeakers: [MeetingSpeaker] = [],
                                          priorTurns: [SpeakerTurn] = [], othersFrom: Int = 1) async -> [Segment] {
        let found: (turns: [SpeakerTurn], embeddings: [String: [Float]])
        do {
            found = try await diarizer.diarize(mic)
        } catch {
            NSLog("Ata: diarization of the microphone failed: \(error.localizedDescription)")
            saveVoices(priorSpeakers, turns: priorTurns, for: meeting)
            return segments
        }
        let clusters = InPerson.clusters(found.turns, embeddings: found.embeddings)
        // Read from disk here, not through PeopleModel: that reloaded on the main
        // thread and republished every voice, so each open meeting reparsed its transcript.
        let fingerprints = VoiceLibrary().myFingerprints
        guard let me = InPerson.me(among: clusters, fingerprints: fingerprints) else {
            saveVoices(priorSpeakers, turns: priorTurns, for: meeting)
            return segments
        }

        let rename = InPerson.labels(found.turns, me: me.label, othersFrom: othersFrom)
        var turns = found.turns.map { SpeakerTurn(start: $0.start, end: $0.end, label: rename[$0.label] ?? $0.label) }

        // Every speaker with a fingerprint goes to the library, you included. A
        // guessed "you" goes under `Speakers.guessedMe` so it is learned as an
        // ordinary voice rather than marked as yours: it then has a row in the
        // meeting, and one tap corrects it. Dropping it — which is what Ata did
        // before — is why the person it mistook for you could never be told
        // apart, named, or marked, meeting after meeting.
        var speakers: [MeetingSpeaker] = []
        for c in clusters {
            guard let e = c.embedding, let label = rename[c.label] else { continue }
            let learnAs = label == Speakers.me && !me.recognised ? Speakers.guessedMe : label
            speakers.append(MeetingSpeaker(label: learnAs, embedding: e, seconds: c.seconds, voiceID: nil))
        }

        var assigned: [MeetingSpeaker] = []
        if !speakers.isEmpty {
            let toAssign = speakers
            assigned = await MainActor.run { PeopleModel.shared.assign(toAssign, meetingID: meeting.id) }
            let myVoices = await MainActor.run { Set(PeopleModel.shared.voices.filter(\.isMe).map(\.id)) }

            // The library beats the guess. When Ata fell back to "whoever spoke
            // longest" and the library then recognised a *different* speaker as
            // you, that speaker is you — and the two labels swap, so the guess
            // becomes an ordinary participant instead of leaving two people
            // under your name.
            if let known = InPerson.correction(guessed: !me.recognised, assigned: assigned,
                                               myVoices: myVoices) {
                turns = turns.map { t in
                    switch t.label {
                    case Speakers.me: return SpeakerTurn(start: t.start, end: t.end, label: known)
                    case known: return SpeakerTurn(start: t.start, end: t.end, label: Speakers.me)
                    default: return t
                    }
                }
                assigned = assigned.map { s in
                    guard s.label == Speakers.guessedMe else { return s }
                    var s = s
                    s.label = known
                    return s
                }
                assigned.removeAll { $0.label == known && $0.voiceID.map(myVoices.contains) == true }
            } else {
                // The guess stands: its row goes back under "me", so the meeting
                // screen can show who Ata thinks you are and let you say otherwise.
                assigned = assigned.map { s in
                    guard s.label == Speakers.guessedMe else { return s }
                    var s = s
                    s.label = Speakers.me
                    return s
                }
            }

            let alsoMe = InPerson.alsoMe(assigned, myVoices: myVoices)
            if !alsoMe.isEmpty {
                turns = turns.map { alsoMe.contains($0.label) ? SpeakerTurn(start: $0.start, end: $0.end, label: Speakers.me) : $0 }
                assigned.removeAll { alsoMe.contains($0.label) }
            }
        }

        // The same word-level split as the system track of a call.
        let relabelled = splitMicrophoneLines(segments, turns: turns)
        // The turns are kept even when nobody could be fingerprinted: they are
        // what the meeting screen lists its speakers from, and what tells a
        // short meeting apart from one Ata heard nothing in. A call heard on
        // the laptop's one microphone already diarized the far side; those
        // speakers stay, under their own numbers.
        saveVoices(priorSpeakers + assigned, turns: priorTurns + turns, for: meeting)
        if !assigned.isEmpty { await cutSamples(for: assigned, turns: turns, from: mic) }
        return relabelled
    }

    private static func saveVoices(_ speakers: [MeetingSpeaker], turns: [SpeakerTurn], for meeting: Meeting) {
        guard !speakers.isEmpty || !turns.isEmpty else { return }
        try? MeetingVoices(speakers: speakers, turns: turns).save(for: meeting)
    }

    /// How much of a microphone track's speech its main speaker must hold for the
    /// track to count as one person — you. Below it the track is a room, and
    /// nothing on it is learned as your voice.
    static let micIsOneVoiceShare = 0.8

    /// A few seconds of each new voice, so the user can hear who it is.
    private static func cutSamples(for assigned: [MeetingSpeaker], turns: [SpeakerTurn], from audio: URL) async {
        // Including the speaker Ata only guesses is you: correcting that guess
        // means knowing whether it sounds like you, which means being able to
        // play it. On a call the microphone has no turns of its own, so nothing
        // is cut for it and the "me" row stays sampleless, as before.
        for speaker in assigned {
            guard let id = speaker.voiceID else { continue }
            let hasSample = await MainActor.run { PeopleModel.shared.voices.first { $0.id == id }?.sample != nil }
            if hasSample { continue }
            if let file = await VoiceSamples.extract(label: speaker.label, turns: turns, from: audio, voice: id) {
                await MainActor.run { PeopleModel.shared.setSample(id, file: file) }
            }
        }
    }

    // MARK: - Versions

    /// Writes the new transcript, moving the earlier one into versions/. The
    /// new text is written in full beside the old one first: archiving first
    /// and then failing to write (a full disk) left the meeting with no
    /// transcript.md at all. Returns the archived file's name, as
    /// `archivePrevious` does.
    static func replaceTranscript(of meeting: Meeting, with markdown: String,
                                  write: (String, URL) throws -> Void = { try Coordinated.write($0, to: $1) })
        throws -> String? {
        let staged = meeting.dir.appendingPathComponent(".transcript-\(UUID().uuidString.prefix(8)).md")
        do {
            try write(markdown, staged)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        let archived: String?
        do {
            archived = try archivePrevious(of: meeting)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        do {
            try Coordinated.move(staged, to: meeting.transcriptURL)
        } catch {
            // Put the earlier transcript back where it was, so the meeting is
            // never left without one.
            if let archived {
                try? FileManager.default.moveItem(at: meeting.versionsDir.appendingPathComponent(archived),
                                                  to: meeting.transcriptURL)
            }
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        return archived
    }

    /// Moves the current transcript to `versions/<date> <model>.md` and returns
    /// that file name, or nil when there was nothing to move. A transcript still in
    /// iCloud (on iPhone only a hidden placeholder) is a transcript all the same: it
    /// is moved as it is, or, if it can't be, nothing is, and the run fails before
    /// anything is written over it.
    static func archivePrevious(of meeting: Meeting) throws -> String? {
        guard let current = meeting.existingTranscriptURL
                ?? meeting.transcriptFiles.first(where: { CloudFiles.isPlaceholder($0) }) else { return nil }
        let fm = FileManager.default
        try fm.createDirectory(at: meeting.versionsDir, withIntermediateDirectories: true)

        let previous = meeting.latestTranscription
        let date = previous?.finishedAt
            ?? ((try? fm.attributesOfItem(atPath: current.path)[.modificationDate]) as? Date)
            ?? Date()
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        var name = "\(f.string(from: date)) \(previous?.model ?? "earlier").md"
        if fm.fileExists(atPath: meeting.versionsDir.appendingPathComponent(name).path) {
            name = "\(f.string(from: date)) \(previous?.model ?? "earlier") \(UUID().uuidString.prefix(4)).md"
        }
        let target = meeting.versionsDir.appendingPathComponent(name)
        if CloudFiles.isPlaceholder(current) {
            do {
                try Coordinated.move(current, to: target)
            } catch {
                NSLog("Ata: could not move the earlier transcript of \(meeting.id) aside: \(error.localizedDescription)")
                throw CloudFiles.Failure.transcriptNotDownloaded
            }
        } else {
            try fm.moveItem(at: current, to: target)
        }
        return name
    }

    // MARK: - Statistics

    static func wordCount(_ text: String) -> Int {
        text.split { !$0.isLetter && !$0.isNumber }.count
    }

    /// Seconds each side spoke. Without timestamps, estimated from words at a
    /// typical 2.5 words a second.
    static func talkTime(_ segments: [Segment], me: String, coarse: Bool) -> (me: Double, others: Double) {
        var mine = 0.0, theirs = 0.0
        for s in segments {
            let seconds = coarse ? Double(wordCount(s.text)) / 2.5 : Double(max(0, s.end - s.start)) / 1000
            if s.speaker == me { mine += seconds } else { theirs += seconds }
        }
        return (mine, theirs)
    }

    static func isNoise(_ t: String) -> Bool {
        let wrapped = (t.hasPrefix("[") && t.hasSuffix("]")) || (t.hasPrefix("(") && t.hasSuffix(")"))
            || (t.hasPrefix("*") && t.hasSuffix("*"))
        return wrapped || ["...", "…", "-", "."].contains(t)
    }

    // MARK: - Echo

    /// Without headphones the microphone picks up the other participants, so the
    /// same sentence shows up twice, once attributed to you. Drop microphone
    /// segments that repeat almost word for word what the others said at the same time.
    static func removeEcho(_ segments: [Segment], me: String) -> [Segment] {
        let others = segments.filter { $0.speaker != me }
        guard !others.isEmpty else { return segments }
        return segments.filter { s in
            guard s.speaker == me else { return true }
            let mine = words(s.text)
            guard mine.count >= 3 else {
                return !others.contains { overlaps($0, s) && words($0.text).isSuperset(of: mine) }
            }
            return !others.contains { o in
                guard overlaps(o, s) else { return false }
                let theirs = words(o.text)
                let common = Double(mine.intersection(theirs).count)
                return common / Double(mine.count) > 0.6
            }
        }
    }

    private static func overlaps(_ a: Segment, _ b: Segment) -> Bool {
        a.start < b.end + 1500 && b.start < a.end + 1500
    }

    private static func words(_ t: String) -> Set<String> {
        Set(t.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    // MARK: - Markdown

    /// The transcript as it reads: in time order, with one speaker's lines that
    /// follow each other within 2.5 s joined into one block.
    static func blocks(_ t: StoredTranscript) -> [StoredTranscript.Line] {
        var blocks: [StoredTranscript.Line] = []
        for s in t.segments.sorted(by: { $0.start < $1.start }) {
            if let last = blocks.last, last.speaker == s.speaker, s.start - last.end < 2_500 {
                // Keep word times through the join; a line without them gets estimates,
                // so a block is never half clickable.
                let words = last.words == nil && s.words == nil
                    ? nil : WordTiming.words(of: last) + WordTiming.words(of: s)
                blocks[blocks.count - 1] = .init(start: last.start, end: s.end,
                                                 text: last.text + " " + s.text, speaker: last.speaker,
                                                 words: words)
            } else {
                blocks.append(s)
            }
        }
        return blocks
    }

    /// Markdown for a stored transcript, with speaker labels turned into names.
    static func render(_ t: StoredTranscript, meeting: Meeting, names: (String) -> String) -> String {
        let blocks = Transcriber.blocks(t.excluding(Speakers.leftOut(for: meeting)))

        let df = DateFormatter()
        // The same language as the rest of the transcript, not the system region.
        df.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        df.dateStyle = .long
        df.timeStyle = .short

        var md = "# \(meeting.title) — \(df.string(from: meeting.startedAt))\n\n"
        var info: [String] = []
        if let d = meeting.duration {
            info.append(L("Duration: %d min", max(1, Int((d / 60).rounded()))))
        }
        var people: [String] = [names(Speakers.me)]
        for b in blocks where !people.contains(names(b.speaker)) { people.append(names(b.speaker)) }
        if people.count == 1 { people.append(names(Speakers.others)) }
        info.append(L("Participants: %@", people.joined(separator: ", ")))
        md += info.joined(separator: " · ") + "\n\n"
        if let health = t.health.flatMap(TrackHealth.init(rawValue:)), let warning = health.warning {
            md += "⚠️ **" + warning + "**\n\n"
        }
        if let summary = t.summary {
            md += "## " + L("Summary") + "\n\n" + summary + "\n\n"
        }
        md += moments(meeting.bookmarks ?? [], in: blocks, coarse: t.coarse, names: names)
        md += "---\n\n"

        if blocks.isEmpty {
            md += L("_No speech was detected in this recording._") + "\n"
        }
        for b in blocks {
            md += t.coarse
                ? "**\(names(b.speaker)):** \(b.text)\n\n"
                : "**[\(timestamp(b.start))] \(names(b.speaker)):** \(b.text)\n\n"
        }
        md += "---\n"
        switch t.engine {
        case Engine.local.rawValue: md += "_" + L("Transcribed locally by Ata (%@).", t.model) + "_\n"
        case Engine.apple.rawValue: md += "_" + L("Transcribed locally by Ata (%@).", L("Apple speech recognition")) + "_\n"
        default: md += "_" + L("Transcribed by Ata with OpenAI (%@).", t.model) + "_\n"
        }
        return md
    }

    /// "Moments you marked": each bookmark's time, what was being said then,
    /// and its note. Empty when nothing was marked. A transcript without line
    /// times can't say what was said when, so it lists the times alone.
    static func moments(_ bookmarks: [Bookmark], in blocks: [StoredTranscript.Line], coarse: Bool,
                        names: (String) -> String) -> String {
        guard !bookmarks.isEmpty else { return "" }
        let starts = blocks.map(\.start), ends = blocks.map(\.end)
        var md = "## " + L("Moments you marked") + "\n\n"
        for b in bookmarks.sorted(by: { $0.ms < $1.ms }) {
            var item = "- **[\(timestamp(b.ms))]"
            if !coarse, let i = Bookmark.nearest(to: b.ms, starts: starts, ends: ends) {
                item += " \(names(blocks[i].speaker)):** " + excerpt(of: blocks[i], around: b.ms)
            } else {
                item += "**"
            }
            if let note = b.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                item += " — _\(note)_"
            }
            md += item + "\n"
        }
        return md + "\n"
    }

    /// A long block cut down to the words around `ms`: about ten seconds
    /// before the mark and a few after.
    static func excerpt(of block: StoredTranscript.Line, around ms: Int) -> String {
        guard block.text.count > 200 else { return block.text }
        let words = WordTiming.words(of: block)
        var picked = words.filter { $0.start >= ms - 10_000 && $0.start <= ms + 4_000 }
        if picked.isEmpty { picked = Array(words.prefix(30)) }
        guard let first = picked.first, let last = picked.last else { return block.text }
        let text = picked.map(\.text).joined(separator: " ")
        return (first == words.first ? "" : "…") + text + (last == words.last ? "" : "…")
    }

    /// Writes transcript.md again from transcript.json — after a voice is named,
    /// for instance. Same transcription, new names, so nothing is archived.
    static func rerender(_ meeting: Meeting, myName: String) throws {
        // Not while its speakers or their voices are still in iCloud: their names would
        // come out as "Speaker 2". The next rename draws it again.
        guard CloudFiles.readable(meeting.speakersURL) != nil,
              let stored = StoredTranscript.load(from: meeting.storedTranscriptURL) else { return }
        if let map = MeetingVoices.load(for: meeting) {
            let downloading = VoiceLibrary().downloading
            if map.speakers.contains(where: { s in s.voiceID.map { downloading.contains($0) } == true }) { return }
        }
        let md = render(stored, meeting: meeting, names: Speakers.names(for: meeting, myName: myName))
        try Coordinated.write(md, to: meeting.transcriptURL)
    }

    static func timestamp(_ ms: Int) -> String {
        let s = ms / 1000
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
            : String(format: "%02d:%02d", s / 60, s % 60)
    }
}

/// Word times for following a transcript while it plays.
enum WordTiming {
    /// Whisper's word times run a little late (see `SpeakerAssignment`), so the
    /// highlight moves to a word this much before its start.
    static let leadMs = 150

    /// The line's words: as transcribed, or, for a line without word times
    /// (transcribed before Ata 2.5, or by a model without them), spread over the
    /// line in proportion to their length.
    static func words(of line: StoredTranscript.Line) -> [StoredTranscript.Word] {
        if let words = line.words, !words.isEmpty { return words }
        return estimate(line)
    }

    static func estimate(_ line: StoredTranscript.Line) -> [StoredTranscript.Word] {
        let texts = line.text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !texts.isEmpty else { return [] }
        let span = max(0, line.end - line.start)
        // A space's worth for each word, so short words still get some time.
        let weights = texts.map { Double($0.count + 1) }
        let total = weights.reduce(0, +)
        var out: [StoredTranscript.Word] = []
        var at = Double(line.start)
        for (text, w) in zip(texts, weights) {
            let length = Double(span) * w / total
            out.append(.init(start: Int(at.rounded()), end: Int((at + length).rounded()), text: text))
            at += length
        }
        return out
    }
}
