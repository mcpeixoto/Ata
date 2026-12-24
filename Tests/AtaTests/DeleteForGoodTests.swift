@testable import Ata
import XCTest

/// An iPhone without iCloud has no Trash to open: deleting a meeting used to
/// leave its audio hidden in `Documents/.Trash` after saying it was gone.
final class DeleteForGoodTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        FilesTests.setUp()  // temp meetings and support folders, never the real ones
    }

    private func meeting(in parent: URL, named name: String = "2026-12-01 Test") throws -> URL {
        let dir = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: dir.appendingPathComponent("meeting.json"))
        try Data(repeating: 1, count: 2048).write(to: dir.appendingPathComponent("mic.wav"))
        return dir
    }

    private func folder() throws -> URL {
        let dir = FilesTests.root.appendingPathComponent("delete-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testWithoutATrashToOpenTheAudioIsDeleted() throws {
        let parent = try folder()
        let dir = try meeting(in: parent)
        // A second name for the same audio counts how many are left: moved to a
        // Trash, wherever that is, the first would still be there.
        let link = parent.appendingPathComponent("link.wav")
        try FileManager.default.linkItem(at: dir.appendingPathComponent("mic.wav"), to: link)
        func names() throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: link.path)[.referenceCount] as? Int
        }
        XCTAssertEqual(try names(), 2)

        try Coordinated.trash(dir, keepsCopy: false)

        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
        XCTAssertEqual(try names(), 1, "the audio is gone, not hidden")
    }

    func testTheMacKeepsACopyInTheTrash() {
        XCTAssertTrue(Coordinated.keepsDeletedCopy)
    }

    func testOldHiddenCopiesGoAfterThirtyDaysAndOnlyMeetings() throws {
        let trash = try folder()
        let old = try meeting(in: trash)
        let other = trash.appendingPathComponent("Holiday photos", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)

        Library.sweepDeletedCopies(in: trash)
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path), "deleted today")

        Library.sweepDeletedCopies(in: trash, now: Date().addingTimeInterval(31 * 24 * 3600))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path), "not a meeting, not Ata's to remove")
    }
}
