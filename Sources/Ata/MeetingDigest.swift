import Foundation

/// One meeting as plain text for an AI app. `Ata --mcp` and the meeting window
/// both write it, so an agent and a paste read the same thing. The headings are
/// English on purpose, like everything the agent reads.
struct MeetingDigest: Equatable {
    struct Row: Equatable {
        var time: String
        var line: String
    }

    var title: String
    var stamp: String
    var durationMinutes: Int?
    var participants: [String] = []
    var summary = ""
    var notes = ""
    /// The whole "Moments you marked" section, heading included.
    var moments: String?
    /// An agent asking for a transcript with nothing said still sees the heading.
    var transcriptHeading = false
    var rows: [Row] = []

    /// Everything above the transcript lines.
    func header() -> String {
        var out = ["# \(title)", "", stamp]
        if let durationMinutes { out.append("Duration: \(durationMinutes) min") }
        if !participants.isEmpty { out.append("Participants: " + participants.joined(separator: ", ")) }
        if !summary.isEmpty { out += ["", "## Summary", "", summary] }
        if !notes.isEmpty { out += ["", "## Notes", "", notes] }
        if let moments { out += ["", moments] }
        if transcriptHeading { out += ["", "## Transcript"] }
        return out.joined(separator: "\n")
    }

    /// The whole meeting, never cut.
    func text() -> String {
        ([header()] + rows.map(\.line)).joined(separator: "\n")
    }

    static func minutes(_ seconds: Double) -> Int { max(1, Int((seconds / 60).rounded())) }

    static func stamp(_ date: Date, timeZone: TimeZone? = nil) -> String {
        stampFormatter(timeZone: timeZone).string(from: date)
    }

    /// `yyyy-MM-dd HH:mm` in local time, or in `timeZone`. `en_US_POSIX` keeps
    /// the hour cycle and the separators from following the Mac's language.
    static func stampFormatter(timeZone: TimeZone? = nil) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        // `TimeZone.current` is read once and kept, and `Ata --mcp` stays up for
        // days: someone who travels would go on getting the old zone.
        NSTimeZone.resetSystemTimeZone()
        formatter.timeZone = timeZone ?? NSTimeZone.default
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }
}

/// What "Ask Claude" and "Copy for ChatGPT" hand over.
enum MeetingPrompt {
    /// Claude cuts a link's text at about 14,000 characters
    /// (support.claude.com/en/articles/14729294). Measured on the encoded link,
    /// which is never shorter than its text, so this stays on the safe side.
    static let linkLimit = 14_000

    static func ask() -> String {
        L("Here is a meeting I recorded with Ata. Summarise the decisions, list the action items with their owners, and tell me what needs a follow-up.")
    }

    static func pasted(_ digest: MeetingDigest) -> String { ask() + "\n\n" + digest.text() }

    /// The link that opens Claude on this Mac with the question typed in, not sent.
    /// `clipboard` is the full meeting when the link could not hold all of it.
    ///
    /// `connected`: Claude can read the meeting itself, so it gets only the id.
    static func claude(digest: MeetingDigest, meetingID: String, connected: Bool,
                       limit: Int = linkLimit) -> (url: URL, clipboard: String?) {
        if connected {
            return (link(L("Use the Ata connector to read the meeting with id %@ (get_meeting). Then summarise the decisions, list the action items with their owners, and tell me what needs a follow-up.", meetingID)), nil)
        }
        let whole = link(pasted(digest))
        if whole.absoluteString.count <= limit { return (whole, nil) }

        var top = digest
        top.transcriptHeading = false
        top.rows = []
        let opening = ask() + "\n\n"
        let room = limit - link(opening).absoluteString.count
        return (link(opening + prefix(of: top.header(), encodedTo: room)), digest.text())
    }

    private static let base = "claude://claude.ai/new?q="

    private static func link(_ text: String) -> URL {
        // Percent-encoding leaves only ASCII letters, digits and %, always a valid URL.
        URL(string: base + encoded(text))!
    }

    private static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
    }

    /// As much of `text` as fits in `room` characters once encoded.
    private static func prefix(of text: String, encodedTo room: Int) -> String {
        var used = 0
        var end = text.startIndex
        while end < text.endIndex {
            used += encoded(String(text[end])).count
            if used > room { break }
            end = text.index(after: end)
        }
        return String(text[..<end])
    }
}
