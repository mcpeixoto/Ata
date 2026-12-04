@testable import Ata
import AVFoundation
import XCTest

/// While another app has Apple's voice processing on (a WhatsApp or browser
/// call, a dictation app), the MacBook's built-in microphone reaches a plain
/// input tap as three deinterleaved channels, one per capsule, with no channel
/// layout. Measured on macOS 26. `AVAudioConverter` cannot downmix that, so
/// every buffer was dropped, and the gap was padded with silence once the
/// microphone came back as one channel: two meetings filed with your side empty
/// from start to end.
final class WavWriterChannelTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wavch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    /// `buffers` taps of 4096 frames: a tone on `loud` channel (or all), quiet elsewhere.
    private func tap(channels: AVAudioChannelCount, rate: Double = 48_000, buffers: Int = 50,
                     loud: Int? = nil) throws -> [AVAudioPCMBuffer] {
        // The format the tap hands over, measured: deinterleaved Float32 with the
        // layout tag DiscreteInOrder | n (0x00930003 for three capsules).
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels))
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: false,
                                   channelLayout: layout)
        return try (0..<buffers).map { block in
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096))
            buffer.frameLength = 4_096
            let data = try XCTUnwrap(buffer.floatChannelData)
            for c in 0..<Int(channels) {
                let gain: Float = (loud == nil || loud == c) ? 0.5 : 0
                for i in 0..<4_096 {
                    data[c][i] = sin(2 * .pi * 440 * Float(block * 4_096 + i) / Float(rate)) * gain
                }
            }
            return buffer
        }
    }

    private func write(_ buffers: [AVAudioPCMBuffer]) throws -> URL {
        let url = dir.appendingPathComponent("mic.wav")
        let writer = try WavWriter(url: url, startHostSeconds: 0)
        for buffer in buffers { writer.append(buffer, hostSeconds: nil) }
        writer.close()
        return url
    }

    /// Peak of the 16-bit samples after the header, 0…1.
    private func peak(_ url: URL) throws -> Double {
        let data = try Data(contentsOf: url).dropFirst(44)
        let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        return Double(samples.map { abs(Int($0)) }.max() ?? 0) / 32_768
    }

    func testThreeCapsulesDuringSomeoneElsesCallAreRecorded() throws {
        let url = try write(try tap(channels: 3))
        let expected = Double(50 * 4_096) / 48_000
        XCTAssertEqual(WavWriter.duration(of: url), expected, accuracy: expected * 0.01)
        XCTAssertGreaterThan(try peak(url), 0.3, "the voice has to reach the file, not silence")
    }

    func testSoundOnOneCapsuleIsKept() throws {
        // Mixed down rather than reading channel 0 alone: the voice may be on any of them.
        let url = try write(try tap(channels: 3, loud: 2))
        XCTAssertGreaterThan(try peak(url), 0.1)
    }

    func testAnyChannelCountKeepsTimeAndSound() throws {
        for channels in [AVAudioChannelCount(3), 4, 6, 8] {
            let url = try write(try tap(channels: channels))
            let expected = Double(50 * 4_096) / 48_000
            XCTAssertEqual(WavWriter.duration(of: url), expected, accuracy: expected * 0.01, "\(channels) channels")
            XCTAssertGreaterThan(try peak(url), 0.3, "\(channels) channels")
            try FileManager.default.removeItem(at: url)
        }
    }

    /// The real sequence: one channel, three while the call app has the mic, one again.
    func testSwitchingToThreeChannelsAndBackLeavesNoHole() throws {
        let url = try write(try tap(channels: 1, buffers: 20) + tap(channels: 3, buffers: 20) + tap(channels: 1, buffers: 20))
        let expected = Double(60 * 4_096) / 48_000
        XCTAssertEqual(WavWriter.duration(of: url), expected, accuracy: expected * 0.01)
        // The middle third must hold the tone too.
        let data = try Data(contentsOf: url).dropFirst(44)
        let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        let middle = samples[samples.count * 2 / 5 ..< samples.count * 3 / 5]
        XCTAssertGreaterThan(Double(middle.map { abs(Int($0)) }.max() ?? 0) / 32_768, 0.3)
    }
}
