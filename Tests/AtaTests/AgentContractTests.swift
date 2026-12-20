@testable import Ata
import CryptoKit
import XCTest

/// `Ata --mcp` against `Tests/Fixtures/agent-contract.json`, which the Ata Cloud worker's
/// tests read too (`server/cloud/test/contract.test.ts`): an AI app has to get the same
/// answer whichever of the two it asks.
///
/// This side decides. After a change to what `AgentServer.swift` says, write its answers
/// into the fixture and then make the worker match:
///
///     ATA_RECORD_CONTRACT=1 swift test --disable-keychain --filter AgentContractTests
final class AgentContractTests: XCTestCase {
    private typealias Object = [String: Any]

    private static let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/agent-contract.json")
    private var recording: Bool { ProcessInfo.processInfo.environment["ATA_RECORD_CONTRACT"] == "1" }

    private var fixture: Object = [:]
    private var made: [URL] = []
    private var savedAccess: Any?
    private var savedName: Any?
    private var savedZone: TimeZone!

    override func setUpWithError() throws {
        try super.setUpWithError()
        FilesTests.setUp()
        savedZone = NSTimeZone.default
        savedAccess = UserDefaults.standard.object(forKey: Pref.agentAccess)
        savedName = UserDefaults.standard.object(forKey: Pref.myName)
        fixture = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: Self.url)) as? Object)
        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: try string(fixture, "time_zone")))
        UserDefaults.standard.set(true, forKey: Pref.agentAccess)
        UserDefaults.standard.set(try string(fixture, "my_name"), forKey: Pref.myName)
        // Other tests share this folder. The contract lists a whole library, so it needs its own.
        for url in [Paths.meetingsDir, Paths.voicesDir] {
            for old in (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
            where old.lastPathComponent != "support" { try? FileManager.default.removeItem(at: old) }
        }
        try writeVoices()
        for pair in try objects(fixture, "meetings") {
            try write(meeting: try XCTUnwrap(pair["local"] as? Object))
        }
    }

    override func tearDownWithError() throws {
        for url in made { try? FileManager.default.removeItem(at: url) }
        made = []
        NSTimeZone.default = savedZone
        UserDefaults.standard.set(savedAccess, forKey: Pref.agentAccess)
        UserDefaults.standard.set(savedName, forKey: Pref.myName)
        try super.tearDownWithError()
    }

    func testTheLocalServerAnswersAsTheContractSays() throws {
        var calls = try objects(fixture, "calls")
        XCTAssertGreaterThanOrEqual(calls.count, 16)
        for (i, call) in calls.enumerated() where (call["surfaces"] as? [String])?.contains("local") == true {
            let name = try string(call, "name")
            let params: Object = ["name": try string(call, "tool"), "arguments": call["arguments"] ?? Object()]
            let result = try XCTUnwrap(try respond("tools/call", params)["result"] as? Object, name)
            // The file system may spell an accented folder name in two code points and the
            // cloud keeps it in one. They are the same text.
            let text = try XCTUnwrap((result["content"] as? [Object])?.first?["text"] as? String, name)
                .precomposedStringWithCanonicalMapping
            let isError = try XCTUnwrap(result["isError"] as? Bool, name)
            // A long transcript is kept as its length and hash, so the file stays readable.
            let answer: Object = text.utf8.count > 10_000
                ? ["text_bytes": text.utf8.count, "text_sha256": sha256(text), "is_error": isError]
                : ["text": text, "is_error": isError]
            for key in ["text", "text_bytes", "text_sha256", "is_error"] {
                if recording { calls[i][key] = answer[key] } else { XCTAssertEqual(call[key] as? NSObject, answer[key] as? NSObject, "\(name): \(key)") }
            }
        }
        try record(calls, as: "calls")
    }

    func testTheToolsAreTheOnesInTheContract() throws {
        let result = try XCTUnwrap(try respond("tools/list")["result"] as? Object)
        let tools = try XCTUnwrap(result["tools"] as? [Object]).map { ["name": $0["name"]!, "inputSchema": $0["inputSchema"]!] as Object }
        if !recording { XCTAssertEqual(fixture["tools"] as? NSArray, tools as NSArray) }
        try record(tools, as: "tools")
    }

    func testThePromptsAreTheOnesInTheContract() throws {
        let result = try XCTUnwrap(try respond("prompts/list")["result"] as? Object)
        let prompts = try XCTUnwrap(result["prompts"] as? [Object])
        if !recording { XCTAssertEqual(fixture["prompts"] as? NSArray, prompts as NSArray) }
        try record(prompts, as: "prompts")

        var calls = try objects(fixture, "prompt_calls")
        for (i, call) in calls.enumerated() {
            let name = try string(call, "name")
            let answer = try respond("prompts/get", ["name": try string(call, "prompt"), "arguments": call["arguments"] ?? Object()])
            let code = (answer["error"] as? Object)?["code"] as? Int
            let messages = (answer["result"] as? Object)?["messages"] as? [Object]
            let text = (messages?.first?["content"] as? Object)?["text"] as? String
            XCTAssertTrue((code == nil) != (text == nil), name)
            for (key, value) in ["error_code": code as Any?, "text": text as Any?] {
                if recording { calls[i][key] = value } else { XCTAssertEqual(call[key] as? NSObject, value as? NSObject, "\(name): \(key)") }
            }
        }
        try record(calls, as: "prompt_calls")
    }

    // MARK: The library

    private func writeVoices() throws {
        try FileManager.default.createDirectory(at: Paths.voicesDir, withIntermediateDirectories: true)
        for (i, v) in try objects(fixture, "voices").enumerated() {
            let id = try XCTUnwrap(UUID(uuidString: try string(v, "id")))
            let seen = try date(try string(v, "last_seen"))
            var centroid: [Float] = [0, 0, 0]
            centroid[i] = 1
            let voice = Voice(id: id, name: v["name"] as? String, centroid: centroid, observations: 1,
                              meetingIDs: try XCTUnwrap(v["meeting_ids"] as? [String]), sample: nil,
                              firstSeen: seen, lastSeen: seen, number: v["number"] as? Int)
            let url = Paths.voicesDir.appendingPathComponent("\(id.uuidString).json")
            try VoiceLibrary.encoder().encode(voice).write(to: url)
            made.append(url)
        }
    }

    private func write(meeting m: Object) throws {
        let started = try date(try string(m, "started_at"))
        let duration = m["duration_s"] as? Double
        var meeting = Meeting(id: try string(m, "id"), startedAt: started, endedAt: duration.map { started.addingTimeInterval($0) },
                              duration: duration, app: try string(m, "title"), status: .done, error: nil)
        if let marks = m["bookmarks"] as? [Object] {
            meeting.bookmarks = try marks.map { Bookmark(ms: try XCTUnwrap($0["ms"] as? Int), note: $0["note"] as? String) }
        }
        try FileManager.default.createDirectory(at: meeting.dir, withIntermediateDirectories: true)
        made.append(meeting.dir)
        Library.save(meeting)
        if let notes = m["notes"] as? String { try notes.write(to: meeting.notesURL, atomically: true, encoding: .utf8) }

        guard var lines = try (m["segments"] as? [Object])?.map({ s in
            StoredTranscript.Line(start: try XCTUnwrap(s["start"] as? Int), end: try XCTUnwrap(s["end"] as? Int),
                                  text: try string(s, "text"), speaker: try string(s, "speaker"))
        }) else { return }
        if let r = m["repeat"] as? Object {
            let every = try XCTUnwrap(r["every_ms"] as? Int), lasts = try XCTUnwrap(r["lasts_ms"] as? Int)
            for i in 0..<(try XCTUnwrap(r["count"] as? Int)) {
                lines.append(.init(start: i * every, end: i * every + lasts, text: try string(r, "text"), speaker: try string(r, "speaker")))
            }
        }
        let stored = StoredTranscript(segments: lines, coarse: false, summary: m["summary"] as? String, engine: "local", model: "large-v3")
        try stored.save(to: meeting.storedTranscriptURL)
        let speakers = try (m["speakers"] as? [Object] ?? []).map {
            MeetingSpeaker(label: try string($0, "label"), embedding: [1, 0, 0], seconds: 5, voiceID: UUID(uuidString: try string($0, "voice_id")))
        }
        try MeetingVoices(speakers: speakers, turns: []).save(for: meeting)
        if m["markdown"] as? Bool == true {
            let names = Speakers.names(for: meeting, myName: try string(fixture, "my_name"))
            try Transcriber.render(stored, meeting: meeting, names: names).write(to: meeting.transcriptURL, atomically: true, encoding: .utf8)
        }
    }

    // MARK: Helpers

    private func respond(_ method: String, _ params: Object = [:]) throws -> Object {
        let request = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        let raw = try XCTUnwrap(AgentMCP.respond(to: request, cloudNote: false))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? Object)
    }

    private func record(_ value: Any, as key: String) throws {
        guard recording else { return }
        var file = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: Self.url)) as? Object)
        file[key] = value
        let data = try JSONSerialization.data(withJSONObject: file, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try (data + Data("\n".utf8)).write(to: Self.url)
    }

    private func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func string(_ o: Object, _ key: String) throws -> String { try XCTUnwrap(o[key] as? String, key) }
    private func objects(_ o: Object, _ key: String) throws -> [Object] { try XCTUnwrap(o[key] as? [Object], key) }
    private func date(_ text: String) throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: text), text) }
}
