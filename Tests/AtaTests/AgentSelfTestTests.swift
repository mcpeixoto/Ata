@testable import Ata
import XCTest

/// "Test the connection": what it sends, and how it reads the answer.
final class AgentSelfTestTests: XCTestCase {
    private func output(_ text: String, isError: Bool = false) throws -> Data {
        let hello = #"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18"}}"#
        let answer = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 2,
            "result": ["content": [["type": "text", "text": text]], "isError": isError],
        ] as [String: Any])
        return Data((hello + "\n").utf8) + answer + Data("\n".utf8)
    }

    func testParseCountsOneLinePerMeeting() throws {
        XCTAssertEqual(AgentSelfTest.parse(try output("a — One\nb — Two\nc — Three")), .meetings(3))
    }

    func testParseIgnoresTheICloudNote() throws {
        XCTAssertEqual(AgentSelfTest.parse(try output(AgentCloudNote.append(to: "a — One"))), .meetings(1))
        XCTAssertEqual(AgentSelfTest.parse(try output(AgentCloudNote.append(to: "No meetings yet"))), .empty)
    }

    func testParseDoesNotCountTheNoteAboutDamagedMeetings() throws {
        for count in [1, 3] {
            let text = AgentUnreadableNote.append(to: "a — One\nb — Two", count: count)
            XCTAssertEqual(AgentSelfTest.parse(try output(text)), .meetings(2))
        }
    }

    func testParseEmptyLibrary() throws {
        XCTAssertEqual(AgentSelfTest.parse(try output("No meetings yet")), .empty)
    }

    func testParseToolErrorIsAFailure() throws {
        XCTAssertEqual(AgentSelfTest.parse(try output("Agent access is off.", isError: true)),
                       .failed("Agent access is off."))
        let refused = #"{"jsonrpc":"2.0","id":2,"error":{"code":-32602,"message":"Invalid params"}}"#
        XCTAssertEqual(AgentSelfTest.parse(Data(refused.utf8)), .failed("Invalid params"))
    }

    func testParseGarbageIsAFailure() {
        for text in ["", "not json\n", #"{"jsonrpc":"2.0","id":1,"result":{}}"#, #"{"id":2,"result":{}}"#] {
            guard case .failed(let message) = AgentSelfTest.parse(Data(text.utf8)) else {
                return XCTFail("\(text) should fail")
            }
            XCTAssertFalse(message.isEmpty)
        }
    }

    func testRequestIsTwoSingleLineJSONObjects() throws {
        let lines = AgentSelfTest.request.split(separator: 0x0A)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(AgentSelfTest.request.last, 0x0A)
        let messages = try lines.map { try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any]) }
        XCTAssertEqual(messages.map { $0["id"] as? Int }, [1, 2])
        XCTAssertEqual(messages.map { $0["method"] as? String }, ["initialize", "tools/call"])
    }

    func testAProgramThatIsMissingIsAFailure() async {
        guard case .failed = await AgentSelfTest.run(executable: "/nowhere/Ata") else { return XCTFail() }
    }

    func testAProgramThatSaysNothingIsAFailure() async {
        let outcome = await AgentSelfTest.run(executable: "/usr/bin/true")
        XCTAssertEqual(outcome, .failed("Ata did not answer."))
    }
}
