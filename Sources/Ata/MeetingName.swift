import Foundation

/// What a meeting is called, when it has a name of its own: typed by the user, or
/// written from its summary. Kept with its date like `CategoryTag`, so a copy of
/// the meeting held since before a rename can't bring the old name back. An empty
/// text is a name the user took away, and nothing writes another one over it.
struct NameTag: Codable, Equatable {
    var text: String
    /// Typed by the user, rather than written from the summary.
    var manual: Bool
    var at: Date
}

extension Meeting {
    /// What it is called without a name of its own: the calendar event it was
    /// recorded for, otherwise the app that was on the microphone.
    var defaultTitle: String { event?.title ?? app ?? L("Meeting") }

    var ownName: String? { name.flatMap { $0.text.isEmpty ? nil : $0.text } }

    /// A list of "Zoom, Zoom, Slack" tells nobody which meeting is which. A calendar
    /// event already has the title its owner gave it, the example has its own, and a
    /// name somebody typed or removed is their choice.
    var wantsWrittenName: Bool { name == nil && event == nil && isSample != true }
}

enum MeetingNaming {
    static let maxLength = 80

    /// What the user typed, on one line. Empty when there is nothing legible in it.
    static func typed(_ raw: String) -> String {
        String(raw.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(maxLength))
    }

    /// The first paragraph of a summary without its "**Overview** —" label. A summary
    /// that opens with a list has no overview, and gets no name written from it.
    static func overview(of summary: String) -> String? {
        let first = summary.components(separatedBy: "\n\n").first ?? ""
        guard first.hasPrefix("**"), !first.contains("\n"),
              let dash = first.range(of: "** — ") else { return nil }
        let text = first[dash.upperBound...].trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    /// The model's reply as a title, or nil when it isn't one. Measured on Apple's
    /// model: the first line is usually the title, sometimes labelled "Title:" or "Subject:" or in
    /// bold, and what follows repeats the summary.
    static func written(fromReply reply: String) -> String? {
        guard var line = reply.split(whereSeparator: \.isNewline).map(String.init)
            .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }
        line = line.replacingOccurrences(of: "**", with: "")
        if let label = line.range(of: #"^\s*(title|título|subject|assunto)\s*:\s*"#, options: [.regularExpression, .caseInsensitive]) {
            line.removeSubrange(label)
        }
        line = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"“”«»#*-."))
        // A sentence is not a title, and "Zoom" says more than a cut-off one.
        return (3...60).contains(line.count) ? line : nil
    }

    /// A name from the summary, or nil when the meeting has one already or the model
    /// has nothing usable to say.
    static func tag(for meeting: Meeting, summary: String, now: Date = Date()) async -> NameTag? {
        guard meeting.wantsWrittenName, let overview = overview(of: summary),
              let reply = await AppleModel.title(from: overview),
              let text = written(fromReply: reply) else { return nil }
        return NameTag(text: text, manual: false, at: now)
    }

    /// Saves a written name onto meeting.json as it is now, unless a name was given
    /// or taken away in the meantime.
    @discardableResult
    static func adopt(_ tag: NameTag, for id: String) -> Bool {
        guard var fresh = Library.load(id), !fresh.isPlaceholder, fresh.wantsWrittenName else { return false }
        fresh.name = tag
        return Library.save(fresh)
    }

    /// The user's own name for a meeting. Empty goes back to the calendar's or the app's.
    static func rename(_ id: String, to raw: String, now: Date = Date()) -> Meeting? {
        guard var fresh = Library.load(id), !fresh.isPlaceholder else { return nil }
        fresh.name = NameTag(text: typed(raw), manual: true, at: now)
        return Library.save(fresh) ? fresh : nil
    }
}
