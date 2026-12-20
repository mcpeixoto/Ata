import Foundation
import UniformTypeIdentifiers

/// The transcript as plain text and as subtitles for the recording.
enum TranscriptExport {
    struct Cue: Equatable {
        var startMs: Int
        var endMs: Int
        var speaker: String
        var text: String
    }

    static let srtType = UTType(filenameExtension: "srt") ?? .plainText

    static func txt(title: String, cues: [Cue]) -> String {
        let lines = cues.map { "[\(Transcriber.timestamp($0.startMs))] \($0.speaker): \(oneLine($0.text))\n" }
        return title + "\n\n" + lines.joined()
    }

    /// Cues in time order. One without a length gets two seconds, and one that runs
    /// into the next ends where that starts. Two people starting at the same moment
    /// stay on screen together: cutting there would hide the first.
    static func srt(_ cues: [Cue]) -> String {
        var out = ""
        for (i, cue) in cues.enumerated() {
            var end = cue.endMs > cue.startMs ? cue.endMs : cue.startMs + 2_000
            if let next = cues[(i + 1)...].first(where: { $0.startMs > cue.startMs }) { end = min(end, next.startMs) }
            out += "\(i + 1)\n\(srtTime(cue.startMs)) --> \(srtTime(end))\n\(cue.speaker): \(oneLine(cue.text))\n\n"
        }
        return out
    }

    /// `HH:MM:SS,mmm`. Players reject a dot before the milliseconds.
    static func srtTime(_ ms: Int) -> String {
        let ms = max(0, ms)
        return String(format: "%02d:%02d:%02d,%03d", locale: Locale(identifier: "en_US_POSIX"),
                      ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }

    /// A blank line inside a cue would end it.
    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
}
