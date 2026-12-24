import Foundation

/// English for the agent. `String(format:)` otherwise follows the Mac's locale,
/// and this text is never shown in Ata's UI.
private func agentEnglish(_ format: String, _ args: CVarArg...) -> String {
    String(format: format, locale: Locale(identifier: "en_US_POSIX"), arguments: args)
}

/// Whether an agent answer should say that iCloud sync is on but this process
/// only sees the meetings stored on this Mac. The decision is a pure function
/// so a test can inject it without an iCloud account.
enum AgentCloudNote {
    static let line = "Note: iCloud sync is on but iCloud is not available to this process, so these are the meetings stored on this Mac only."

    /// Sync is on, nobody pointed this process at a folder, and the container
    /// did not resolve: launch then reads the local folder, which may be stale.
    static func applies(syncOn: Bool, overridden: Bool, containerResolved: Bool) -> Bool {
        syncOn && !overridden && !containerResolved
    }

    /// The process's own answer. Skips the container lookup when it cannot matter.
    static func appliesNow() -> Bool {
        let syncOn = UserDefaults.standard.bool(forKey: Pref.iCloudSync)
        if !syncOn || Paths.overridden { return false }
        return applies(syncOn: true, overridden: false, containerResolved: CloudLibrary.knownDocuments() != nil)
    }

    static func append(to text: String) -> String { text + "\n" + line }
}

/// Meetings whose `meeting.json` exists but does not open. Without this line they
/// are missing from an answer and nobody knows.
enum AgentUnreadableNote {
    private static let ending = "meeting.json could not be read."

    static func line(_ count: Int) -> String {
        count == 1 ? "1 meeting is left out: its \(ending)" : "\(count) meetings are left out: their \(ending)"
    }

    /// `Settings › Test the connection` counts one meeting a line, and this is not one.
    static func matches(_ line: String) -> Bool { line.hasSuffix(ending) }

    static func append(to text: String, count: Int) -> String {
        count == 0 ? text : [text, line(count)].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

enum AgentFolderAccess {
    static func message(path: String) -> String {
        "Ata cannot read the meetings folder at \(path). macOS may be blocking the app that started Ata. In System Settings › Privacy & Security › Files and Folders, let that app use the Documents folder, then try again."
    }

    /// A missing folder is an empty library. Anything else, including a
    /// Files-and-Folders denial, is a failure the agent has to hear about.
    static func isMissing(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain,
           ns.code == CocoaError.fileReadNoSuchFile.rawValue || ns.code == CocoaError.fileNoSuchFile.rawValue {
            return true
        }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ENOENT) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error { return isMissing(underlying) }
        return false
    }
}

/// `Ata --mcp`: the meetings on this Mac, for an agent, over MCP on stdin.
///
/// The agent starts this process and talks JSON-RPC on stdin/stdout. Nothing
/// listens on a port, and this mode never writes, moves, downloads or deletes a
/// meeting. All it writes is how often it was asked (`AgentUsage`).
/// `Library.loadAll()` is not used, because it creates the meetings folder and
/// asks iCloud to fetch a `meeting.json` that isn't here yet.
enum AgentServer {
    static var requested: Bool { CommandLine.arguments.contains("--mcp") }

    /// Reads stdin until it closes, writes one JSON object per response line,
    /// and exits. Logs, if any, stay on stderr: stdout is the protocol.
    static func run() -> Never {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // A blank line is the client's trailing newline, not a message.
            guard !trimmed.isEmpty else { continue }
            let request = Data(trimmed.utf8)
            guard var response = AgentMCP.respond(to: request) else { continue }
            response.append(0x0A)
            FileHandle.standardOutput.write(response)
            AgentUsage.observe(request: request, response: response)
        }
        exit(0)
    }
}

/// The block a person pastes into Claude, Cursor or another MCP client.
enum AgentConfiguration {
    static func json(executable path: String) -> String {
        """
        {
          "mcpServers": {
            "ata": { "command": "\(escaped(path))", "args": ["--mcp"] }
          }
        }
        """
    }

    /// The command half of the Settings hint. Not translated; the sentence around it is.
    static func claudeCode(executable path: String) -> String {
        // Without a scope the server is only added to the project in the current folder.
        "claude mcp add --scope user ata -- \"\(path)\" --mcp"
    }

    private static func escaped(_ path: String) -> String {
        var out = ""
        for scalar in path.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
    }
}

/// One JSON-RPC message in, an optional response out. A notification (no `id`)
/// returns nil. Meeting access goes through `Library` and `Paths`, which follow
/// `ATA_MEETINGS_DIR`.
enum AgentMCP {
    static let textCap = 150_000
    private static let protocols: Set<String> = ["2025-06-18", "2025-03-26", "2024-11-05"]
    private static let fallbackProtocol = "2025-06-18"

    /// Times are written in `timeZone`, or in the Mac's own zone as it is at this call.
    static func respond(to request: Data, cloudNote: Bool? = nil, timeZone: TimeZone? = nil) -> Data? {
        guard let json = try? JSONSerialization.jsonObject(with: request) else {
            return failure(id: NSNull(), code: -32700, message: "Parse error")
        }
        guard let obj = json as? [String: Any] else {
            return failure(id: NSNull(), code: -32700, message: "Parse error")
        }
        guard let method = obj["method"] as? String else {
            return failure(id: obj["id"] ?? NSNull(), code: -32600, message: "Invalid Request")
        }
        // A notification has no id, and gets no response. `"id": null` still counts as absent.
        guard let id = obj["id"], !(id is NSNull) else { return nil }
        switch method {
        case "initialize":
            return initialize(id: id, params: obj["params"])
        case "ping":
            return success(id: id, result: [String: Any]())
        case "tools/list":
            return toolsList(id: id, params: obj["params"])
        case "tools/call":
            return toolsCall(id: id, params: obj["params"], cloudNote: cloudNote ?? AgentCloudNote.appliesNow(),
                             timeZone: timeZone)
        case "prompts/list":
            return promptsList(id: id, params: obj["params"])
        case "prompts/get":
            return promptsGet(id: id, params: obj["params"])
        default:
            return failure(id: id, code: -32601, message: "Method not found")
        }
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    private static func initialize(id: Any, params: Any?) -> Data? {
        let fields: [String: Any]
        switch arguments(params) {
        case .invalid: return failure(id: id, code: -32602, message: "Invalid params")
        case .missing: fields = [:]
        case .object(let obj): fields = obj
        }
        let requested = fields["protocolVersion"] as? String ?? ""
        let protocolVersion = protocols.contains(requested) ? requested : fallbackProtocol
        let result: [String: Any] = [
            "protocolVersion": protocolVersion,
            "capabilities": ["tools": [String: Any](), "prompts": [String: Any]()],
            "serverInfo": ["name": "ata", "version": version],
            "instructions": "Read-only access to the meetings recorded with Ata on this Mac.",
        ]
        return success(id: id, result: result)
    }

    private static func toolsList(id: Any, params: Any?) -> Data? {
        if case .invalid = arguments(params) {
            return failure(id: id, code: -32602, message: "Invalid params")
        }
        let tools: [[String: Any]] = [
            tool("list_meetings",
                 "List this Mac's meetings, newest first.",
                 properties: [
                    "limit": ["type": "integer"],
                    "after": ["type": "string"],
                    "before": ["type": "string"],
                    "query": ["type": "string"],
                 ]),
            tool("get_meeting",
                 "Read one meeting, including its notes and transcript.",
                 properties: [
                    "id": ["type": "string"],
                    "offset": ["type": "integer",
                               "description": "Only to read on after an answer that was cut: the number it gave."],
                    "transcript": ["type": "boolean"],
                 ],
                 required: ["id"]),
            tool("search_meetings",
                 "Search meetings for every word of a query.",
                 properties: [
                    "query": ["type": "string"],
                    "limit": ["type": "integer"],
                 ],
                 required: ["query"]),
            tool("list_people",
                 "List people Ata knows by name.",
                 properties: [:]),
        ]
        return success(id: id, result: ["tools": tools])
    }

    private static func tool(_ name: String, _ description: String, properties: [String: Any],
                             required: [String] = []) -> [String: Any] {
        var schema: [String: Any] = ["type": "object", "properties": properties]
        if !required.isEmpty { schema["required"] = required }
        return ["name": name, "description": description, "inputSchema": schema]
    }

    private static func toolsCall(id: Any, params: Any?, cloudNote: Bool, timeZone: TimeZone?) -> Data? {
        let fields: [String: Any]
        switch arguments(params) {
        case .object(let obj): fields = obj
        case .missing, .invalid: return failure(id: id, code: -32602, message: "Invalid params")
        }
        guard let name = fields["name"] as? String, !name.isEmpty else {
            return failure(id: id, code: -32602, message: "Invalid params")
        }
        let arguments: [String: Any]
        if fields["arguments"] == nil || fields["arguments"] is NSNull {
            arguments = [:]
        } else if let args = fields["arguments"] as? [String: Any] {
            arguments = args
        } else {
            return failure(id: id, code: -32602, message: "Invalid params")
        }
        // Off by default. Listing the tools still works, so the agent can say why
        // a call did nothing instead of looking like a broken server.
        guard UserDefaults.standard.bool(forKey: Pref.agentAccess) else {
            return toolResult(id: id, text: accessOff(showsCloud: AtaCloud.isConfigured), isError: true)
        }
        let read = AgentRead(cloudNote: cloudNote, timeZone: timeZone)
        // A Files-and-Folders denial used to come back as "No meetings yet".
        // Every tool says it cannot read, instead of answering from nothing.
        if ["list_meetings", "get_meeting", "search_meetings", "list_people"].contains(name),
           let denial = read.unreadableMessage() {
            return toolResult(id: id, text: denial, isError: true)
        }
        switch name {
        case "list_meetings": return listMeetings(id: id, args: arguments, read: read)
        case "get_meeting": return getMeeting(id: id, args: arguments, read: read)
        case "search_meetings": return searchMeetings(id: id, args: arguments, read: read)
        case "list_people": return listPeople(id: id, read: read)
        default:
            return toolResult(id: id, text: "Ata has no tool by that name.", isError: true)
        }
    }

    static func accessOff(showsCloud: Bool) -> String {
        "Agent access is off. Turn it on in Ata's Settings, under \(SettingsPane.agentTitle(showsCloud: showsCloud))."
    }

    // Neither of these checks `Pref.agentAccess`: a prompt reads no meeting, it
    // asks the model to use the tools, and those say when access is off.

    private static func promptsList(id: Any, params: Any?) -> Data? {
        if case .invalid = arguments(params) {
            return failure(id: id, code: -32602, message: "Invalid params")
        }
        return success(id: id, result: ["prompts": AgentPrompts.all.map(\.listing)])
    }

    private static func promptsGet(id: Any, params: Any?) -> Data? {
        guard case .object(let fields) = arguments(params),
              let name = fields["name"] as? String,
              let prompt = AgentPrompts.all.first(where: { $0.name == name }) else {
            return failure(id: id, code: -32602, message: "Invalid params")
        }
        let given: [String: Any]
        switch arguments(fields["arguments"]) {
        case .invalid: return failure(id: id, code: -32602, message: "Invalid params")
        case .missing: given = [:]
        case .object(let obj): given = obj
        }
        // MCP sends every prompt argument as a string.
        guard let values = given as? [String: String], let text = prompt.text(values) else {
            return failure(id: id, code: -32602, message: "Invalid params")
        }
        return success(id: id, result: [
            "description": prompt.description,
            "messages": [["role": "user", "content": ["type": "text", "text": text]]],
        ])
    }

    private static func listMeetings(id: Any, args: [String: Any], read: AgentRead) -> Data? {
        let limit: Int
        switch boundedInt("limit", args["limit"], default: 20, max: 100) {
        case .bad(let message): return toolResult(id: id, text: message, isError: true, read: read)
        case .ok(let n): limit = n
        }
        let after: AgentRead.When?
        switch read.parseWhen(args["after"]) {
        case .bad(let message): return toolResult(id: id, text: message, isError: true, read: read)
        case .ok(let when): after = when
        }
        let before: AgentRead.When?
        switch read.parseWhen(args["before"]) {
        case .bad(let message): return toolResult(id: id, text: message, isError: true, read: read)
        case .ok(let when): before = when
        }
        if args["query"] != nil && !(args["query"] is String) {
            return toolResult(id: id, text: "Say which words to search for.", isError: true, read: read)
        }
        let query = AgentRead.words(of: args["query"] as? String ?? "")
        let library = read.all()
        var meetings = library.meetings
        if let after { meetings = meetings.filter { read.starts($0, onOrAfter: after) } }
        if let before { meetings = meetings.filter { read.starts($0, onOrBefore: before) } }
        if !query.isEmpty { meetings = meetings.filter { read.matches(query, $0) } }
        let shown = meetings.prefix(limit)
        let text: String
        if !shown.isEmpty {
            text = shown.map { read.listLine($0) }.joined(separator: "\n")
        } else if !library.meetings.isEmpty {
            text = "No meetings match."
        } else {
            text = library.unreadable == 0 ? "No meetings yet" : ""
        }
        return toolResult(id: id, text: AgentUnreadableNote.append(to: text, count: library.unreadable),
                          isError: false, read: read)
    }

    private static func getMeeting(id: Any, args: [String: Any], read: AgentRead) -> Data? {
        guard let raw = args["id"] as? String, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return toolResult(id: id, text: "Say which meeting.", isError: true, read: read)
        }
        let includeTranscript: Bool
        if let flag = args["transcript"] {
            guard let value = jsonBool(flag) else {
                return toolResult(id: id, text: "That value has to be true or false.", isError: true, read: read)
            }
            includeTranscript = value
        } else {
            includeTranscript = true
        }
        let offset: Int
        switch boundedInt("offset", args["offset"], default: 0, max: .max) {
        case .bad(let message): return toolResult(id: id, text: message, isError: true, read: read)
        case .ok(let n): offset = n
        }
        let meetingID = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AgentRead.staysInLibrary(meetingID), let meeting = read.meeting(meetingID) else {
            return toolResult(id: id, text: "No meeting with that id.", isError: true, read: read)
        }
        guard let text = read.meetingText(meeting, transcript: includeTranscript, offset: offset) else {
            return toolResult(id: id, text: "There is nothing at that offset: the transcript is shorter.",
                              isError: true, read: read)
        }
        return toolResult(id: id, text: text, isError: false, read: read)
    }

    private static func searchMeetings(id: Any, args: [String: Any], read: AgentRead) -> Data? {
        guard let query = args["query"] as? String else {
            return toolResult(id: id, text: "Say which words to search for.", isError: true, read: read)
        }
        let words = AgentRead.words(of: query)
        guard !words.isEmpty else {
            return toolResult(id: id, text: "Say which words to search for.", isError: true, read: read)
        }
        let limit: Int
        switch boundedInt("limit", args["limit"], default: 10, max: 50) {
        case .bad(let message): return toolResult(id: id, text: message, isError: true, read: read)
        case .ok(let n): limit = n
        }
        let library = read.all()
        let hits = library.meetings.filter { read.matches(words, $0) }.prefix(limit)
        let text = hits.isEmpty ? "No meetings match." : hits.map { meeting -> String in
            var lines = ["\(meeting.id) — \(meeting.title) — \(read.stamp(meeting.startedAt))"]
            lines.append(contentsOf: read.excerpts(meeting, words: words).map { "- \($0)" })
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
        return toolResult(id: id, text: AgentUnreadableNote.append(to: text, count: library.unreadable),
                          isError: false, read: read)
    }

    private static func listPeople(id: Any, read: AgentRead) -> Data? {
        let people = read.namedPeople()
        if people.isEmpty { return toolResult(id: id, text: "No named people yet.", isError: false, read: read) }
        let text = people.map { voice -> String in
            let name = voice.name ?? ""
            let when = read.stamp(voice.lastSeen)
            if voice.meetings == 1 {
                return agentEnglish("%@ — %d meeting, latest %@", name, voice.meetings, when)
            }
            return agentEnglish("%@ — %d meetings, latest %@", name, voice.meetings, when)
        }.joined(separator: "\n")
        return toolResult(id: id, text: text, isError: false, read: read)
    }

    // MARK: JSON-RPC

    /// Missing params are fine. A value that isn't an object is not.
    private enum Arguments {
        case missing
        case object([String: Any])
        case invalid
    }

    private static func arguments(_ params: Any?) -> Arguments {
        if params == nil || params is NSNull { return .missing }
        guard let obj = params as? [String: Any] else { return .invalid }
        return .object(obj)
    }

    private enum Parsed<T> {
        case ok(T)
        case bad(String)
    }

    private static func boundedInt(_ name: String, _ value: Any?, default fallback: Int,
                                   max maxValue: Int) -> Parsed<Int> {
        guard let value else { return .ok(fallback) }
        guard let n = jsonInt(value) else { return .bad("The \(name) has to be a whole number.") }
        return .ok(min(maxValue, max(0, n)))
    }

    private static func jsonInt(_ value: Any) -> Int? {
        // Some agents write a number as text: "5".
        if let text = value as? String { return Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard let n = value as? NSNumber else { return nil }
        if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
        let d = n.doubleValue
        guard d.isFinite, d.rounded() == d, d <= Double(Int.max), d >= Double(Int.min) else { return nil }
        return n.intValue
    }

    private static func jsonBool(_ value: Any) -> Bool? {
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.boolValue
    }

    /// `read` set means this answer came from the library, so the iCloud note
    /// is appended when that process is reading the local folder.
    private static func toolResult(id: Any, text: String, isError: Bool, read: AgentRead? = nil) -> Data? {
        let text = read?.cloudNote == true ? AgentCloudNote.append(to: text) : text
        return success(id: id, result: [
            "content": [["type": "text", "text": text]],
            "isError": isError,
        ])
    }

    private static func success(id: Any, result: Any) -> Data? {
        encode(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private static func failure(id: Any, code: Int, message: String) -> Data? {
        encode(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    /// One object, no raw newline. `JSONSerialization` escapes newlines inside strings.
    private static func encode(_ obj: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: obj)
    }
}

/// Ready-made requests an agent app offers in its own menu. Written for the model,
/// so in English like the tools, whatever language Ata is in.
enum AgentPrompts {
    struct Argument {
        var name: String
        var description: String
        var required: Bool
    }

    struct Prompt {
        var name: String
        var title: String
        var description: String
        var arguments: [Argument] = []
        /// Nil when an argument is missing or malformed.
        var text: ([String: String]) -> String?

        var listing: [String: Any] {
            [
                "name": name,
                "title": title,
                "description": description,
                "arguments": arguments.map {
                    ["name": $0.name, "description": $0.description, "required": $0.required] as [String: Any]
                },
            ]
        }
    }

    static let all = [dailyBrief, prepareForMeeting, openActionItems]

    private static let dailyBrief = Prompt(
        name: "daily_brief",
        title: "Daily brief",
        description: "What happened in yesterday's and today's meetings, and what is open."
    ) { _ in
        "Use the Ata tools. Call list_meetings with `after` set to yesterday's date. For each meeting, call get_meeting with transcript false and read the summary and notes. Then write: 1) one line per meeting with its time and people, 2) decisions made, 3) action items with who owns each, 4) anything I should follow up on today. If a meeting has no summary, read its transcript instead. Say so if there were no meetings."
    }

    private static let prepareForMeeting = Prompt(
        name: "prepare_for_meeting",
        title: "Prepare for a meeting",
        description: "Everything past meetings say about a person or a topic.",
        arguments: [Argument(name: "topic", description: "A person's name or a topic", required: true)]
    ) { values in
        let topic = values["topic"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !topic.isEmpty else { return nil }
        return "I have a meeting about: \(topic). Use the Ata tools. Call search_meetings with that query, and list_people to check the name. Read the three most recent matching meetings with get_meeting. Then tell me: what we last discussed, what was decided, what each side promised and whether it was done, and three questions I should ask. Quote the meeting title and date for each point."
    }

    private static let openActionItems = Prompt(
        name: "open_action_items",
        title: "Open action items",
        description: "Action items from recent meetings that nobody closed.",
        arguments: [Argument(name: "days", description: "How many days back, 1 to 90. Default 7.", required: false)]
    ) { values in
        // An app may send an optional field the person left empty as "".
        let typed = values["days"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let number = Int(typed.isEmpty ? "7" : typed) else { return nil }
        let days = min(90, max(1, number))
        return "Use the Ata tools. Call list_meetings with `after` set to \(days) days ago, then get_meeting (transcript false) for each. Collect every action item from the summaries and notes. Group them by owner, oldest first, with the meeting title and date. Mark an item as done only if a later meeting says so."
    }
}

/// What `Transcriber.render` writes into `transcript.md`, in every language Ata
/// has. The file keeps the language Ata had that day, so `L()` would look for the
/// wrong words once the language changes.
enum AgentLegacyText {
    static let summaryHeadings = ["## Summary", "## Resumo"]
    static let participantPrefixes = ["Participants: ", "Participantes: "]
}

/// Reads the library. Constructing it does not create folders or download iCloud files.
private struct AgentRead {
    struct When {
        var date: Date
        /// `yyyy-MM-dd`, so "before" includes the whole of that day.
        var dateOnly: Bool
    }

    let library: VoiceLibrary
    let myName: String
    /// When set, every answer from the library gains the iCloud note.
    let cloudNote: Bool
    /// Kept, because listing a whole library stamps every meeting.
    let stampFormatter: DateFormatter

    init(cloudNote: Bool, timeZone: TimeZone?) {
        self.cloudNote = cloudNote
        // persist: false so a legacy voices.json or an unnumbered voice is not
        // rewritten just because an agent asked who was in a meeting.
        library = VoiceLibrary(persist: false)
        myName = Pref.myNameOrDefault
        stampFormatter = MeetingDigest.stampFormatter(timeZone: timeZone)
    }

    func stamp(_ date: Date) -> String { stampFormatter.string(from: date) }

    /// Every meeting, newest first, and how many have a `meeting.json` that does not open.
    func all() -> (meetings: [Meeting], unreadable: Int) {
        guard case .ids(let ids) = listing() else { return ([], 0) }
        var unreadable = 0
        let meetings = ids.compactMap { id -> Meeting? in
            if let meeting = meeting(id) { return meeting }
            // A folder without the file is something else that was put there.
            let meta = Library.folder(for: id).appendingPathComponent("meeting.json")
            if FileManager.default.fileExists(atPath: meta.path) { unreadable += 1 }
            return nil
        }
        return (meetings.sorted { $0.startedAt > $1.startedAt }, unreadable)
    }

    /// Whether `id` can only be a folder of the library, as `listing()` gives them: one
    /// name, not a path, not hidden, and not a link to somewhere else.
    static func staysInLibrary(_ id: String) -> Bool {
        guard !id.contains("/"), !id.hasPrefix(".") else { return false }
        let values = try? Library.folder(for: id).resourceValues(forKeys: [.isSymbolicLinkKey])
        return values?.isSymbolicLink != true
    }

    /// The sentence an agent gets when the meetings folder cannot be read.
    /// Nil when the folder is missing (an empty library) or readable.
    func unreadableMessage() -> String? {
        guard case .unreadable = listing() else { return nil }
        return AgentFolderAccess.message(path: Paths.meetingsDir.path)
    }

    private enum FolderListing {
        case ids([String])
        case unreadable
    }

    private func listing() -> FolderListing {
        let staged = Library.stagedIDs()
        do {
            let dirs = try FileManager.default.contentsOfDirectory(at: Paths.meetingsDir,
                                                                   includingPropertiesForKeys: [.isDirectoryKey],
                                                                   options: [.skipsHiddenFiles])
            let folderIDs = dirs.filter {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            }.map(\.lastPathComponent)
            return .ids(staged + folderIDs.filter { !staged.contains($0) })
        } catch {
            // Missing is the empty library. A permission error is not.
            if AgentFolderAccess.isMissing(error) { return .ids(staged) }
            return .unreadable
        }
    }

    /// The folder name when `meeting.json` is still in iCloud, without asking for it.
    func meeting(_ id: String) -> Meeting? {
        let dir = Library.folder(for: id)
        let meta = dir.appendingPathComponent("meeting.json")
        if CloudFiles.state(of: meta) == .inCloud {
            return Library.placeholder(id: id, in: dir)
        }
        return Library.load(id)
    }

    func parseWhen(_ value: Any?) -> AgentMCPParsed<When?> {
        guard let value else { return .ok(nil) }
        guard let text = value as? String else { return .bad("That date has to be ISO 8601.") }
        if text.isEmpty { return .ok(nil) }
        // The formatter reads 31 February as 3 March.
        guard isRealDay(text) else { return .bad("That date has to be ISO 8601.") }
        if let date = internetDate(text) { return .ok(When(date: date, dateOnly: false)) }
        if let date = dayDate(text) { return .ok(When(date: date, dateOnly: true)) }
        return .bad("That date has to be ISO 8601.")
    }

    func starts(_ meeting: Meeting, onOrAfter when: When) -> Bool {
        meeting.startedAt >= when.date
    }

    func starts(_ meeting: Meeting, onOrBefore when: When) -> Bool {
        if when.dateOnly {
            // The day the person means is the day in their zone, the same zone the
            // meeting times are written in. UTC would drop a Tokyo morning.
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = stampFormatter.timeZone
            let end = calendar.date(byAdding: .day, value: 1, to: when.date) ?? when.date
            return meeting.startedAt < end
        }
        return meeting.startedAt <= when.date
    }

    static func words(of query: String) -> [String] {
        query.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !$0.isEmpty }
    }

    func matches(_ words: [String], _ meeting: Meeting) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let text = haystack(meeting)
        return words.allSatisfy { text.range(of: $0, options: options) != nil }
    }

    func listLine(_ meeting: Meeting) -> String {
        let markdown = markdown(of: meeting)
        let summary = summaryText(of: meeting, markdown: markdown)
        let people = participants(of: meeting)
        let hasTranscript = markdown != nil || CloudFiles.state(of: meeting.storedTranscriptURL) == .local
        let minutes: String
        if let duration = meeting.duration {
            minutes = agentEnglish("%d min", MeetingDigest.minutes(duration))
        } else {
            minutes = "—"
        }
        var parts = [
            meeting.id,
            meeting.title,
            stamp(meeting.startedAt),
            minutes,
            people.isEmpty ? "—" : people.joined(separator: ", "),
            hasTranscript ? "Transcript" : "No transcript",
            summary.isEmpty ? "No summary" : "Summary",
        ]
        if inCloud(meeting) { parts.append("The rest is still in iCloud.") }
        return parts.joined(separator: " — ")
    }

    /// `offset` is where in the transcript to start. Nil when the transcript ends before it.
    func meetingText(_ meeting: Meeting, transcript: Bool, offset: Int) -> String? {
        let map = speakerMap(meeting)
        let names = Speakers.names(map: map, library: library, myName: myName)
        let excluded = Speakers.leftOut(map: map, library: library)
        let stored = loadStored(meeting)
        let markdown = markdown(of: meeting)

        var digest = MeetingDigest(
            title: meeting.title, stamp: stamp(meeting.startedAt),
            durationMinutes: meeting.duration.map(MeetingDigest.minutes),
            participants: participants(of: meeting),
            summary: summaryText(of: meeting, markdown: markdown),
            notes: notes(of: meeting).trimmingCharacters(in: .whitespacesAndNewlines))
        if let stored {
            let blocks = Transcriber.blocks(stored.excluding(excluded))
            digest.moments = momentsText(meeting.bookmarks ?? [], blocks: blocks, names: names)
            if transcript {
                digest.transcriptHeading = true
                digest.rows = blocks.map { block in
                    let time = Transcriber.timestamp(block.start)
                    return .init(time: time, line: "[\(time)] \(names(block.speaker)): \(block.text)")
                }
            }
        } else if transcript {
            digest.rows = transcriptRows(of: meeting).map { .init(time: $0.time, line: "[\($0.time)] \($0.name): \($0.text)") }
            digest.transcriptHeading = !digest.rows.isEmpty
        }

        guard transcript, offset > 0 else {
            return capped(digest.header(), rows: digest.rows, offset: 0, cloud: inCloud(meeting))
        }
        // The first answer already gave the summary and the notes.
        let rest = MeetingDigest(title: digest.title, stamp: digest.stamp, transcriptHeading: true)
        return capped(rest.header(), rows: digest.rows, offset: offset, cloud: inCloud(meeting))
    }

    func excerpts(_ meeting: Meeting, words: [String]) -> [String] {
        var out: [String] = []
        func add(_ text: String?) {
            guard out.count < 3, let text else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !out.contains(trimmed) else { return }
            out.append(trimmed)
        }
        for row in transcriptRows(of: meeting) {
            guard let body = snippet(row.text, words: words) else { continue }
            add("[\(row.time)] \(row.name): \(body)")
        }
        add(snippet(notes(of: meeting), words: words))
        add(snippet(summaryText(of: meeting, markdown: markdown(of: meeting)), words: words))
        add(snippet(meeting.title, words: words))
        if out.isEmpty, let markdown = markdown(of: meeting) {
            add(snippet(markdown, words: words))
        }
        return out
    }

    func namedPeople() -> [Voice] {
        library.voices.filter { voice in
            let name = voice.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return !name.isEmpty && !voice.isExcluded
        }.sorted { ($0.name ?? "").localizedCaseInsensitiveCompare($1.name ?? "") == .orderedAscending }
    }

    // MARK: Files

    /// Title, people, notes, summary and transcript. The transcript is the
    /// markdown (or the segment text), never the word timings.
    private func haystack(_ meeting: Meeting) -> String {
        let markdown = markdown(of: meeting)
        return [
            meeting.title,
            participants(of: meeting).joined(separator: "\n"),
            notes(of: meeting),
            summaryText(of: meeting, markdown: markdown),
            transcriptBody(of: meeting, markdown: markdown),
        ].joined(separator: "\n")
    }

    private func transcriptBody(of meeting: Meeting, markdown: String?) -> String {
        if let markdown, !markdown.isEmpty { return markdown }
        guard let stored = loadStored(meeting) else { return "" }
        return stored.segments.map(\.text).joined(separator: "\n")
    }

    private func participants(of meeting: Meeting) -> [String] {
        if meeting.isPlaceholder { return [] }
        if let map = speakerMap(meeting) {
            let names = Speakers.names(map: map, library: library, myName: myName)
            let excluded = Speakers.leftOut(map: map, library: library)
            var people = [myName]
            let labels = map.speakers.map(\.label) + map.turns.map(\.label)
            for label in labels where !excluded.contains(label) {
                let name = names(label)
                if !people.contains(name) { people.append(name) }
            }
            return people
        }
        if let digest = digest(of: meeting) {
            // No voices file: the same people `Transcriber.render` puts in the header.
            let names = Speakers.names(map: nil, library: library, myName: myName)
            var people = [myName]
            for label in digest.speakers {
                let name = names(label)
                if !people.contains(name) { people.append(name) }
            }
            if people.count == 1 { people.append(names(Speakers.others)) }
            return people
        }
        return participants(in: markdown(of: meeting))
    }

    private func participants(in markdown: String?) -> [String] {
        guard let markdown else { return [] }
        for line in markdown.split(separator: "\n") {
            let text = String(line)
            guard let range = AgentLegacyText.participantPrefixes.lazy.compactMap({ text.range(of: $0) }).first else { continue }
            let rest = text[range.upperBound...]
            let names = rest.split(separator: "·").first.map(String.init) ?? String(rest)
            return names.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return []
    }

    private func speakerMap(_ meeting: Meeting) -> MeetingVoices? {
        guard CloudFiles.state(of: meeting.speakersURL) != .inCloud else { return nil }
        return MeetingVoices.load(for: meeting)
    }

    private func loadStored(_ meeting: Meeting) -> StoredTranscript? {
        guard CloudFiles.state(of: meeting.storedTranscriptURL) == .local else { return nil }
        return StoredTranscript.load(from: meeting.storedTranscriptURL)
    }

    /// What a list or a search needs from `transcript.json`. `Ata --mcp` stays up
    /// for days and asks about the same meetings again, so it is kept until the
    /// file changes. Decoding the file also decodes every word's time.
    private struct StoredDigest {
        var summary: String?
        /// Labels in the order they first speak.
        var speakers: [String]
    }

    private static let digests = LockedValue<[String: (modified: Date, digest: StoredDigest)]>([:])

    /// Nil without a readable `transcript.json`, as in meetings from early versions.
    private func digest(of meeting: Meeting) -> StoredDigest? {
        let url = meeting.storedTranscriptURL
        guard CloudFiles.state(of: url) == .local else { return nil }
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        if let modified, let known = Self.digests.withLock({ $0[url.path] }), known.modified == modified {
            return known.digest
        }
        guard let stored = StoredTranscript.load(from: url) else { return nil }
        var speakers: [String] = []
        for line in stored.segments.sorted(by: { $0.start < $1.start }) where !speakers.contains(line.speaker) {
            speakers.append(line.speaker)
        }
        let summary = stored.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let digest = StoredDigest(summary: summary.isEmpty ? nil : summary, speakers: speakers)
        if let modified { Self.digests.withLock { $0[url.path] = (modified, digest) } }
        return digest
    }

    /// Nil when the file is still in iCloud: reading it would download it.
    private func markdown(of meeting: Meeting) -> String? {
        guard let url = meeting.existingTranscriptURL, CloudFiles.state(of: url) == .local else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    private func notes(of meeting: Meeting) -> String {
        guard CloudFiles.state(of: meeting.notesURL) == .local else { return "" }
        return MeetingNotes.load(for: meeting)
    }

    private func summaryText(of meeting: Meeting, markdown: String?) -> String {
        if let digest = digest(of: meeting) { return digest.summary ?? "" }
        return markdown.flatMap { summarySection($0) } ?? ""
    }

    private func summarySection(_ markdown: String) -> String? {
        let found = AgentLegacyText.summaryHeadings.compactMap { markdown.range(of: $0) }
        guard let range = found.min(by: { $0.lowerBound < $1.lowerBound }) else { return nil }
        var lines: [String] = []
        var started = false
        for lineSub in markdown[range.upperBound...].split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(lineSub)
            if !started {
                if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
                started = true
            }
            if line.hasPrefix("## ") || line.trimmingCharacters(in: .whitespaces) == "---" { break }
            lines.append(line)
        }
        let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private func transcriptRows(of meeting: Meeting) -> [(time: String, name: String, text: String)] {
        if let markdown = markdown(of: meeting) {
            return markdown.split(separator: "\n").compactMap { line in
                parseSpeakerLine(String(line)).map { ($0.time, $0.name, $0.text) }
            }
        }
        guard let stored = loadStored(meeting) else { return [] }
        let map = speakerMap(meeting)
        let names = Speakers.names(map: map, library: library, myName: myName)
        let excluded = Speakers.leftOut(map: map, library: library)
        return Transcriber.blocks(stored.excluding(excluded)).map { block in
            (Transcriber.timestamp(block.start), names(block.speaker), block.text)
        }
    }

    private func parseSpeakerLine(_ line: String) -> (time: String, name: String, text: String)? {
        guard line.hasPrefix("**["), let close = line.range(of: "]") else { return nil }
        let timeStart = line.index(line.startIndex, offsetBy: 3)
        guard timeStart < close.lowerBound else { return nil }
        let time = String(line[timeStart..<close.lowerBound])
        let rest = line[close.upperBound...]
        guard let mark = rest.range(of: ":**") else { return nil }
        let name = rest[..<mark.lowerBound].trimmingCharacters(in: .whitespaces)
        let text = rest[mark.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !time.isEmpty, !name.isEmpty else { return nil }
        return (time, String(name), String(text))
    }

    private func snippet(_ text: String, words: [String]) -> String? {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        guard let word = words.first(where: { text.range(of: $0, options: options) != nil }),
              let range = text.range(of: word, options: options) else { return nil }
        let start = text.index(range.lowerBound, offsetBy: -100, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 100, limitedBy: text.endIndex) ?? text.endIndex
        var excerpt = String(text[start..<end])
        if start > text.startIndex { excerpt = "…" + excerpt }
        if end < text.endIndex { excerpt += "…" }
        return excerpt
    }

    private func momentsText(_ bookmarks: [Bookmark], blocks: [StoredTranscript.Line],
                             names: (String) -> String) -> String? {
        guard !bookmarks.isEmpty else { return nil }
        let starts = blocks.map(\.start), ends = blocks.map(\.end)
        var lines = ["## Moments you marked", ""]
        for bookmark in bookmarks.sorted(by: { $0.ms < $1.ms }) {
            var item = "- [\(Transcriber.timestamp(bookmark.ms))]"
            if let index = Bookmark.nearest(to: bookmark.ms, starts: starts, ends: ends) {
                item += " \(names(blocks[index].speaker)): \(blocks[index].text)"
            }
            if let note = bookmark.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                item += " — \(note)"
            }
            lines.append(item)
        }
        return lines.joined(separator: "\n")
    }

    private func inCloud(_ meeting: Meeting) -> Bool {
        if meeting.isPlaceholder { return true }
        let urls = meeting.transcriptFiles + [meeting.storedTranscriptURL, meeting.notesURL, meeting.speakersURL]
        return urls.contains { CloudFiles.state(of: $0) == .inCloud }
    }

    /// Room for the transcript when the notes alone fill an answer, so reading on
    /// always moves forward.
    private static let leastPiece = 1_000

    /// Offsets count characters of the transcript: its lines joined by newlines.
    /// `server/cloud/src/mcp/format.ts` cuts in the same places.
    private func capped(_ header: String, rows: [MeetingDigest.Row], offset: Int, cloud: Bool) -> String? {
        let room = max(AgentMCP.textCap - header.count, Self.leastPiece)
        var kept = [header]
        var used = 0
        var lastTime = "00:00"
        var start = 0 // of this line, in the transcript
        var next: Int?
        for row in rows {
            let length = row.line.count
            let skip = max(0, offset - start)
            if skip < length {
                let left = length - skip
                if used + 1 + left > room {
                    next = start + skip
                    // A line longer than a whole answer is given in pieces.
                    if used == 0 {
                        kept.append(String(row.line.dropFirst(skip).prefix(room - 1)))
                        next = start + skip + room - 1
                        lastTime = row.time
                    }
                    break
                }
                kept.append(String(row.line.dropFirst(skip)))
                used += 1 + left
                lastTime = row.time
            }
            start += length + 1
        }
        if next == nil, used == 0, offset > 0 { return nil }
        var text = kept.joined(separator: "\n")
        if let next {
            text += "\n\n" + agentEnglish("The transcript is cut at about 150,000 characters, through %@.", lastTime)
            text += " To read on, call get_meeting again with offset \(next)."
        } else if rows.isEmpty, text.count > AgentMCP.textCap {
            let notice = "\n\n" + agentEnglish("The transcript is cut at about 150,000 characters, through %@.", "00:00")
            let room = max(0, AgentMCP.textCap - notice.count)
            text = String(text.prefix(room)) + notice
        }
        if cloud { text += "\n\nThe rest is still in iCloud." }
        return text
    }

    /// False for a day its month does not have. Text that does not start with a
    /// date is left for the formatters to refuse.
    private func isRealDay(_ text: String) -> Bool {
        let parts = text.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber || $0 == "-" }
            .split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2] else { return true }
        return DateComponents(calendar: Calendar(identifier: .gregorian), year: year, month: month, day: day).isValidDate
    }

    private func internetDate(_ text: String) -> Date? {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = parser.date(from: text) { return date }
        parser.formatOptions = [.withInternetDateTime]
        return parser.date(from: text)
    }

    private func dayDate(_ text: String) -> Date? {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withFullDate]
        parser.timeZone = stampFormatter.timeZone
        return parser.date(from: text)
    }
}

/// `Optional` can't be the failure of a parse that also returns nil for "absent",
/// so the date parser uses this instead of `Optional`.
private enum AgentMCPParsed<T> {
    case ok(T)
    case bad(String)
}
