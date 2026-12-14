import AVFoundation
import Engines
import Shared
import XCTest
@testable import LocalFlowApp

private actor MeetingTestEngine: STTEngine {
    var lengths: [Int] = []

    func transcribe(audio: CapturedAudio) async throws -> STTResult {
        lengths.append(audio.samples.count)
        return STTResult(text: "Part \(lengths.count)")
    }
}

@available(macOS 26, *)
final class MeetingPipelineTests: XCTestCase {
    func testLongMeetingKeepsFinalPartialChunkWithinSarvamLimit() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
        buffer.frameLength = 16_000
        buffer.floatChannelData?[0].update(repeating: 0.1, count: 16_000)
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            for _ in 0..<59 { try file.write(from: buffer) }
        }
        let engine = MeetingTestEngine()
        let text = try await MeetingNotetaker.transcribe(url, using: engine) { _ in }
        let lengths = await engine.lengths
        XCTAssertEqual(lengths.count, 3)
        XCTAssertTrue(lengths.allSatisfy { $0 > 0 && $0 <= 30 * 16_000 })
        XCTAssertEqual(lengths.reduce(0, +), 59 * 16_000)
        XCTAssertEqual(text, "Part 1\n\nPart 2\n\nPart 3")
    }
}
