import CryptoKit
import Foundation

/// One meeting as the Ata account keeps it: text only, already resolved, with names
/// instead of speaker labels and times already formatted. The Worker refuses any field
/// not in `server/cloud/src/schema/cloud-meeting.ts`, so the two change together. There
/// is no field for audio, a voice fingerprint or a file path, and there must not be.
struct CloudMeeting: Codable, Equatable, Sendable {
    struct Moment: Codable, Equatable, Sendable {
        var t: String
        /// "Rita: what was being said then". Nil when the transcript has no line times.
        var line: String?
        var note: String?
    }

    struct Line: Codable, Equatable, Sendable {
        var t: String
        var speaker: String
        var text: String
    }

    var schemaVersion = 1
    var id: String
    var title: String
    var startedAt: String
    var startedLocal: String
    var duration: Double?
    var app: String?
    var category: String?
    var participants: [String]
    var hasTranscript: Bool
    var summary: String
    var notes: String
    var moments: [Moment]
    var transcript: [Line]
    var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case id, title
        case startedAt = "started_at"
        case startedLocal = "started_local"
        case duration = "duration_s"
        case app, category, participants
        case hasTranscript = "has_transcript"
        case summary, notes, moments, transcript
        case updatedAt = "updated_at"
    }
}

/// `LIMITS` in `server/cloud/src/schema/cloud-meeting.ts`. Lengths are UTF-16 units.
enum CloudLimits {
    static let body = 1_500_000
    static let peopleBody = 500_000
    static let id = 200
    static let title = 300
    static let app = 120
    static let participants = 100
    static let name = 120
    static let summary = 60_000
    static let notes = 200_000
    static let moments = 500
    static let momentLine = 20_200
    static let momentNote = 20_000
    static let lines = 20_000
    static let lineText = 20_000
    static let transcriptBytes = 1_000_000
    static let people = 1_000
}

/// Turns a meeting on disk into what is sent. Everything the server would refuse is cut
/// or split here, because a refused meeting would be refused again on every retry.
enum CloudMeetingPayload {
    enum Result: Equatable {
        case ready(CloudMeeting)
        /// Part of it is still in iCloud. Sent as it is, a name would be missing, or the
        /// words of a voice left out of transcripts would be in it.
        case notYet
        /// Nothing to send until its files change.
        case nothing
    }

    static func eligible(_ m: Meeting) -> Bool {
        m.status == .done && m.isSample != true && m.id != SampleMeeting.folderID && !m.isPlaceholder
            && sendableID(m.id) != nil
    }

    /// The id the server keeps, or nil for a folder name it would refuse. It is a folder
    /// name, and one accented name can be spelled two ways, so it is sent in NFC.
    static func sendableID(_ id: String) -> String? {
        let nfc = id.precomposedStringWithCanonicalMapping
        guard !nfc.isEmpty, nfc.utf16.count <= CloudLimits.id,
              !nfc.unicodeScalars.contains(where: { $0 == "/" || $0.properties.generalCategory == .control })
        else { return nil }
        return nfc
    }

    // MARK: From disk

    static func build(_ m: Meeting, myName: String = Pref.myNameOrDefault, now: Date = Date()) -> Result {
        guard eligible(m) else { return .nothing }
        for url in [m.storedTranscriptURL, m.speakersURL, m.notesURL] where CloudFiles.readable(url) == nil {
            return .notYet
        }
        // Never transcript.md: it carries the lines of voices left out since it was drawn.
        guard let stored = StoredTranscript.load(from: m.storedTranscriptURL) else { return .nothing }
        let voices = MeetingVoices.load(for: m)
        var library: VoiceLibrary?
        if let voices {
            let loaded = VoiceLibrary(persist: false)
            let unread = Set(loaded.unreadable.compactMap { VoiceLibrary.voiceID(fileName: $0.lastPathComponent) })
            let needed = voices.speakers.compactMap(\.voiceID)
            if loaded.loadFailed || needed.contains(where: { unread.contains($0) }) { return .notYet }
            library = loaded
        } else if FileManager.default.fileExists(atPath: m.speakersURL.path) {
            // There but unreadable: which voices were left out is unknown.
            return .nothing
        }
        return .ready(build(meeting: m, stored: stored, voices: voices, library: library,
                            notes: MeetingNotes.load(for: m), myName: myName, now: now))
    }

    // MARK: Pure

    static func build(meeting: Meeting, stored: StoredTranscript, voices: MeetingVoices?, library: VoiceLibrary?,
                      notes: String, myName: String, now: Date) -> CloudMeeting {
        let resolve = Speakers.names(map: voices, library: library, myName: myName)
        let names: (String) -> String = { cut(resolve($0), to: CloudLimits.name) }
        let left = library.map { Speakers.leftOut(map: voices, library: $0) } ?? []
        let blocks = Transcriber.blocks(stored.excluding(left)).flatMap(split)

        // The same people, in the same order, as `Transcriber.render` writes.
        var people = [names(Speakers.me)]
        for b in blocks where !people.contains(names(b.speaker)) { people.append(names(b.speaker)) }
        if people.count == 1 { people.append(names(Speakers.others)) }

        let duration = meeting.duration.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        return fitted(CloudMeeting(
            id: sendableID(meeting.id) ?? meeting.id,
            title: cut(meeting.title, to: CloudLimits.title),
            startedAt: CloudTime.iso(meeting.startedAt),
            startedLocal: CloudTime.local(meeting.startedAt),
            duration: duration,
            app: meeting.app.map { cut($0, to: CloudLimits.app) },
            category: meeting.categoryValue?.rawValue,
            participants: Array(people.filter { !$0.isEmpty }.prefix(CloudLimits.participants)),
            hasTranscript: !blocks.isEmpty,
            summary: cut(trimmed(stored.summary), to: CloudLimits.summary),
            notes: cut(trimmed(notes), to: CloudLimits.notes),
            moments: moments(meeting.bookmarks ?? [], in: blocks, coarse: stored.coarse, names: names),
            transcript: blocks.map { .init(t: time($0.start), speaker: names($0.speaker), text: $0.text) },
            updatedAt: CloudTime.iso(now)))
    }

    private static func moments(_ bookmarks: [Bookmark], in blocks: [StoredTranscript.Line], coarse: Bool,
                                names: (String) -> String) -> [CloudMeeting.Moment] {
        let starts = blocks.map(\.start), ends = blocks.map(\.end)
        return bookmarks.sorted { $0.ms < $1.ms }.prefix(CloudLimits.moments).map { mark in
            var line: String?
            if !coarse, let i = Bookmark.nearest(to: mark.ms, starts: starts, ends: ends) {
                line = cut("\(names(blocks[i].speaker)): \(blocks[i].text)", to: CloudLimits.momentLine)
            }
            let note = cut(trimmed(mark.note), to: CloudLimits.momentNote)
            return .init(t: time(mark.ms), line: line, note: note.isEmpty ? nil : note)
        }
    }

    /// A block longer than the server takes, as several by the same person. Each piece's
    /// time is estimated from how far into the block it starts.
    private static func split(_ block: StoredTranscript.Line) -> [StoredTranscript.Line] {
        let text = withoutNUL(block.text)
        let length = text.utf16.count
        guard length > CloudLimits.lineText else {
            return [.init(start: block.start, end: block.end, text: text, speaker: block.speaker)]
        }
        func at(_ offset: Int) -> Int {
            block.start + Int(Double(max(0, block.end - block.start)) * Double(offset) / Double(length))
        }
        var pieces: [StoredTranscript.Line] = []
        var rest = Substring(text)
        var offset = 0
        while !rest.isEmpty {
            var piece = Substring(cut(String(rest), to: CloudLimits.lineText))
            // One character longer than the limit: nothing to keep.
            if piece.isEmpty { break }
            if piece.utf16.count < rest.utf16.count, let space = piece.lastIndex(where: \.isWhitespace),
               space > piece.startIndex {
                piece = piece[...space]
            }
            let size = piece.utf16.count
            pieces.append(.init(start: at(offset), end: at(offset + size),
                                text: piece.trimmingCharacters(in: .whitespacesAndNewlines), speaker: block.speaker))
            rest = rest[rest.utf16.index(rest.startIndex, offsetBy: size)...]
            offset += size
        }
        return pieces
    }

    // MARK: Limits

    /// `m` within the server's byte limits. Only a recording of many hours gets here too
    /// big: the marked moments lose their quotes first, then the end of the transcript
    /// goes, and what you typed yourself goes last.
    static func fitted(_ meeting: CloudMeeting) -> CloudMeeting {
        var m = meeting
        var used = 2
        m.transcript = Array(m.transcript.prefix(CloudLimits.lines).prefix { line in
            used += bytes(line)
            return used <= CloudLimits.transcriptBytes
        })
        func over() -> Int { ((try? encode(m).count) ?? 0) - CloudLimits.body }

        guard over() > 0 else { return m }
        for i in m.moments.indices {
            m.moments[i].line = m.moments[i].line.map { cut($0, to: 300) }
            m.moments[i].note = m.moments[i].note.map { cut($0, to: 300) }
        }
        var extra = over()
        while extra > 0, let last = m.transcript.popLast() { extra -= bytes(last) }
        while over() > 0, !m.notes.isEmpty { m.notes = cut(m.notes, to: m.notes.utf16.count / 2) }
        if over() > 0 { m.moments = [] }
        return m
    }

    /// The JSON size of a line, with its comma.
    private static func bytes(_ line: CloudMeeting.Line) -> Int {
        #"{"t":,"speaker":,"text":},"#.utf8.count + quoted(line.t) + quoted(line.speaker) + quoted(line.text)
    }

    private static func quoted(_ s: String) -> Int {
        s.utf8.reduce(2) { n, byte in
            switch byte {
            case UInt8(ascii: "\""), UInt8(ascii: "\\"), 0x08, 0x09, 0x0A, 0x0C, 0x0D: return n + 2
            case 0..<0x20: return n + 6
            default: return n + 1
            }
        }
    }

    /// The start of `s`, at most `max` UTF-16 units and never half a character.
    static func cut(_ s: String, to max: Int) -> String {
        let s = withoutNUL(s)
        guard s.utf16.count > max else { return s }
        let end = s.utf16.index(s.startIndex, offsetBy: max)
        return String(s[..<s.rangeOfComposedCharacterSequence(at: end).lowerBound])
    }

    /// The server can't store a NUL.
    private static func withoutNUL(_ s: String) -> String {
        guard s.utf8.contains(0) else { return s }
        return String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.value != 0 }))
    }

    private static func trimmed(_ s: String?) -> String {
        s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// `mm:ss` or `h:mm:ss`. A mark can't be before the start, whatever the file says.
    private static func time(_ ms: Int) -> String {
        Transcriber.timestamp(min(max(0, ms), 9_999 * 3_600_000))
    }

    // MARK: Encoding

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try e.encode(value)
    }

    /// What the meeting says, whenever it was last changed: the same text is not sent twice.
    static func fingerprint(_ m: CloudMeeting) -> String {
        var m = m
        m.updatedAt = ""
        return digest(m)
    }

    static func digest<T: Encodable>(_ value: T) -> String {
        guard let data = try? encode(value) else { return "" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Times as the server reads them. It keeps whole milliseconds, and compares them.
enum CloudTime {
    static func iso(_ date: Date) -> String {
        let ms = Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
        let seconds = (Double(ms) / 1000).rounded(.down)
        return utc.string(from: Date(timeIntervalSince1970: seconds))
            + String(format: ".%03dZ", Int(ms - Int64(seconds) * 1000))
    }

    static func date(_ iso: String) -> Date? {
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime, .withFractionalSeconds], .withInternetDateTime] {
            let f = ISO8601DateFormatter()
            f.formatOptions = options
            if let date = f.date(from: iso) { return date }
        }
        return nil
    }

    /// `yyyy-MM-dd HH:mm` on this device's clock, whatever its language and calendar.
    static func local(_ date: Date) -> String { wall.string(from: date) }

    private static let utc = formatter("yyyy-MM-dd'T'HH:mm:ss", TimeZone(secondsFromGMT: 0)!)
    private static let wall = formatter("yyyy-MM-dd HH:mm", .autoupdatingCurrent)

    private static func formatter(_ format: String, _ zone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = zone
        f.dateFormat = format
        return f
    }
}
