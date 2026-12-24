#if os(macOS)
import Foundation

/// Asks Ata the way an AI app does: starts `Ata --mcp` and lists the meetings.
/// The child has Ata's own access to the folder, so this cannot tell whether
/// macOS lets the other app read it. `AgentFolderAccess` says that, over there.
enum AgentSelfTest {
    enum Outcome: Equatable, Sendable { case meetings(Int), empty, failed(String) }

    /// `list_meetings` gives at most this many, so this count means "or more".
    static let limit = 100

    /// Two lines: the handshake, then the question.
    static let request: Data = {
        let messages: [[String: Any]] = [
            ["jsonrpc": "2.0", "id": 1, "method": "initialize",
             "params": ["protocolVersion": "2025-06-18", "capabilities": [String: Any](),
                        "clientInfo": ["name": "ata-self-test", "version": "1"]]],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/call",
             "params": ["name": "list_meetings", "arguments": ["limit": limit]]],
        ]
        return messages.reduce(into: Data()) { out, message in
            guard let line = try? JSONSerialization.data(withJSONObject: message) else { return }
            out.append(line)
            out.append(0x0A)
        }
    }()

    static func parse(_ output: Data) -> Outcome {
        for line in output.split(separator: 0x0A) {
            guard let answer = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  answer["id"] as? Int == 2 else { continue }
            if let error = answer["error"] as? [String: Any], let message = error["message"] as? String {
                return .failed(message)
            }
            guard let result = answer["result"] as? [String: Any],
                  let content = result["content"] as? [[String: Any]],
                  let text = content.first?["text"] as? String else { break }
            if result["isError"] as? Bool == true { return .failed(text) }
            let lines = text.components(separatedBy: "\n").filter {
                !$0.isEmpty && $0 != AgentCloudNote.line && !AgentUnreadableNote.matches($0)
            }
            return lines.isEmpty || lines == ["No meetings yet"] ? .empty : .meetings(lines.count)
        }
        return .failed(L("Ata did not answer."))
    }

    static func run(executable: String) async -> Outcome {
        do {
            return try await Blocking.run {
                // Closing stdin ends the server, so this returns on its own.
                // The flag keeps Settings' own test out of the usage counts: it is
                // not an AI app the person connected.
                var environment = ProcessInfo.processInfo.environment
                environment[AgentUsage.selfTestFlag] = "1"
                return parse(try ChildProcess.run(URL(fileURLWithPath: executable), ["--mcp"],
                                                  environment: environment,
                                                  input: request, timeout: 10).output)
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
#endif
