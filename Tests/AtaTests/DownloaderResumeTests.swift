@testable import Ata
import XCTest

/// First a download that stalls part-way, then a server where any ranged request
/// (a resume) is refused, as Hugging Face's CDN does once the signed link in the
/// resume data has expired.
private final class ExpiringProtocol: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    nonisolated(unsafe) static var stall = true
    nonisolated(unsafe) static var seen: [URLRequest] = []
    static let body = Data(repeating: 7, count: 64 * 1024)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.seen.append(request)
        let stall = Self.stall
        Self.lock.unlock()
        let url = request.url!
        if stall {
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Length": "\(Self.body.count)", "Accept-Ranges": "bytes", "ETag": "\"v1\"",
                "Last-Modified": "Mon, 01 Dec 2026 00:00:00 GMT",
            ])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Self.body.prefix(16 * 1024))
            return // never finishes: the test cancels it for later
        }
        let ranged = request.value(forHTTPHeaderField: "Range") != nil
        let status = ranged ? 403 : 200
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: ranged ? Data("expired".utf8) : Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class DownloaderResumeTests: XCTestCase {
    private var dest: URL!

    override func setUp() {
        dest = FileManager.default.temporaryDirectory.appendingPathComponent("resume-\(UUID().uuidString).bin")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.removeItem(at: dest.appendingPathExtension("resume"))
    }

    private func downloader(_ config: URLSessionConfiguration, progress: @escaping @Sendable (Double) -> Void = { _ in },
                            completion: @escaping @Sendable (Error?) -> Void) -> Downloader {
        Downloader(dest: dest, retryDelays: [0.01, 0.01], configuration: config,
                   progress: progress, completion: completion)
    }

    func testAnExpiredResumeStartsOverInsteadOfFailing() {
        ExpiringProtocol.lock.lock()
        ExpiringProtocol.stall = true
        ExpiringProtocol.seen = []
        ExpiringProtocol.lock.unlock()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ExpiringProtocol.self]
        let url = URL(string: "https://huggingface.test/model.bin")!

        let started = expectation(description: "first bytes arrived")
        started.assertForOverFulfill = false
        let first = downloader(config, progress: { _ in started.fulfill() }, completion: { _ in })
        first.start(url)
        wait(for: [started], timeout: 10)
        first.keepForLater()
        let resumeFile = dest.appendingPathExtension("resume")
        XCTAssertTrue(FileManager.default.fileExists(atPath: resumeFile.path),
                      "URLSession kept no resume data for the stalled download")

        ExpiringProtocol.lock.lock()
        ExpiringProtocol.stall = false
        ExpiringProtocol.seen = []
        ExpiringProtocol.lock.unlock()
        let finished = expectation(description: "download finished")
        let box = ResumeErrorBox()
        let second = downloader(config, completion: { error in
            box.error = error
            finished.fulfill()
        })
        second.start(url)
        wait(for: [finished], timeout: 10)

        XCTAssertNil(box.error)
        XCTAssertEqual(try? Data(contentsOf: dest), ExpiringProtocol.body)
        ExpiringProtocol.lock.lock()
        defer { ExpiringProtocol.lock.unlock() }
        XCTAssertEqual(ExpiringProtocol.seen.last?.url, url)
        XCTAssertNil(ExpiringProtocol.seen.last?.value(forHTTPHeaderField: "Range"))
    }

    func testOnlyAResumeThatCannotGoOnStartsClean() {
        XCTAssertTrue(Downloader.restartsClean(resumed: true, status: 403, error: nil))
        XCTAssertTrue(Downloader.restartsClean(resumed: true, status: 416, error: nil))
        XCTAssertTrue(Downloader.restartsClean(resumed: true, status: nil,
                                               error: NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotOpenFile)))
        XCTAssertFalse(Downloader.restartsClean(resumed: false, status: 403, error: nil), "a fresh 4xx is final")
        XCTAssertFalse(Downloader.restartsClean(resumed: true, status: 503, error: nil), "5xx has its own retries")
        XCTAssertFalse(Downloader.restartsClean(resumed: true, status: nil,
                                                error: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)))
        let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet,
                              userInfo: [NSURLSessionDownloadTaskResumeData: Data([1])])
        XCTAssertFalse(Downloader.restartsClean(resumed: true, status: nil, error: offline))
    }
}

private final class ResumeErrorBox: @unchecked Sendable {
    var error: Error?
}
