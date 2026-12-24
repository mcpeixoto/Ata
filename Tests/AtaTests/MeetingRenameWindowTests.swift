@testable import Ata
import AppKit
import SwiftUI
import XCTest

/// The rename question in the real meeting window: asked, typed into, saved.
@MainActor
final class MeetingRenameWindowTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ata-rename-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("ATA_MEETINGS_DIR", root.appendingPathComponent("meetings").path, 1)
        setenv("ATA_SUPPORT_DIR", root.appendingPathComponent("support").path, 1)
    }

    override func tearDown() async throws {
        unsetenv("ATA_MEETINGS_DIR")
        unsetenv("ATA_SUPPORT_DIR")
        try FileManager.default.removeItem(at: root)
    }

    func testSavingTheAlertRenamesTheMeetingAndItsTranscript() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ATA_WINDOW_TESTS"] == "1",
                          "opens a real window; run with ATA_WINDOW_TESTS=1")
        try XCTSkipUnless(Paths.meetingsDir.path.hasPrefix(root.path), "another test fixed the meetings folder first")
        let id = "2026-12-24 10.00.00 Zoom"
        var meeting = Meeting(id: id, startedAt: Date(), endedAt: nil, duration: 1_800, app: "Zoom",
                              status: .done, error: nil)
        meeting.origin = Device.current
        XCTAssertTrue(Library.save(meeting))
        try StoredTranscript(segments: [.init(start: 0, end: 4_000, text: "Shall we start?", speaker: Speakers.me, words: nil)],
                             coarse: false, summary: nil, engine: "local", model: "large-v3-q5_0")
            .save(to: meeting.storedTranscriptURL)
        try Transcriber.rerender(meeting, myName: "Alex")

        _ = NSApplication.shared
        let model = MeetingModel(id: id)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 720),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MeetingView(model: model).environmentObject(AppStore.shared))
        window.orderBack(nil)
        defer { window.close() }

        try await Task.sleep(for: .milliseconds(500))
        model.renaming = true
        try await Task.sleep(for: .seconds(1))
        let sheet = try XCTUnwrap(window.attachedSheet, "the alert should be up")
        let views = descendants(of: try XCTUnwrap(sheet.contentView))
        let field = try XCTUnwrap(views.compactMap { $0 as? NSTextField }.first(where: \.isEditable))
        XCTAssertEqual(field.placeholderString, "Zoom")
        sheet.makeFirstResponder(field)
        field.currentEditor()?.insertText("Kitchen quote")
        try await Task.sleep(for: .milliseconds(200))
        let save = try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.title == L("Save") })
        save.performClick(nil)
        try await Task.sleep(for: .seconds(1))

        XCTAssertNil(window.attachedSheet)
        XCTAssertEqual(Library.load(id)?.title, "Kitchen quote")
        XCTAssertEqual(model.meeting?.title, "Kitchen quote")
        let transcript = try String(contentsOf: meeting.transcriptURL, encoding: .utf8)
        XCTAssertTrue(transcript.hasPrefix("# Kitchen quote — "), String(transcript.prefix(80)))
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
