@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit

@MainActor
final class MeetingAudioRecorder {
    var onInterruption: (() -> Void)?

    private var sink: MeetingAudioSink?
    private var stream: SCStream?
    private var captureID: UUID?
    private var transitioning = false

    func start(includeSystemAudio: Bool) async throws {
        guard sink == nil, !transitioning else { throw MeetingCaptureError.busy }
        transitioning = true
        defer { transitioning = false }

        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw MeetingCaptureError.microphonePermission
        }
        let id = UUID()
        let sink = MeetingAudioSink(includeSystemAudio: includeSystemAudio) { [weak self] in
            Task { @MainActor in
                guard let self, self.captureID == id, !self.transitioning else { return }
                self.onInterruption?()
            }
        }

        do {
            if includeSystemAudio {
                guard #available(macOS 15.0, *) else { throw MeetingCaptureError.systemAudioUnavailable }
                let content = try await SCShareableContent.excludingDesktopWindows(
                    true, onScreenWindowsOnly: true
                )
                guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() })
                    ?? content.displays.first
                else { throw MeetingCaptureError.systemAudioUnavailable }
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let config = SCStreamConfiguration()
                config.capturesAudio = true
                config.captureMicrophone = true
                config.excludesCurrentProcessAudio = true
                config.channelCount = 1
                let stream = SCStream(filter: filter, configuration: config, delegate: sink)
                try stream.addStreamOutput(sink, type: .microphone, sampleHandlerQueue: sink.queue)
                try stream.addStreamOutput(sink, type: .audio, sampleHandlerQueue: sink.queue)
                try await stream.startCapture()
                self.stream = stream
            } else {
                try await sink.startMicrophone()
            }
            self.sink = sink
            captureID = id
        } catch {
            _ = try? await sink.finish(keep: false)
            throw error
        }
    }

    /// Returns a temporary audio file. The caller owns it and removes it after use.
    func stop() async throws -> URL {
        guard let sink, !transitioning else { throw MeetingCaptureError.busy }
        transitioning = true
        defer {
            transitioning = false
            self.sink = nil
            stream = nil
            captureID = nil
        }
        // A stream interruption can stop capture before the user stops it. Drain
        // the writer anyway so the audio already recorded can still be transcribed.
        try? await stream?.stopCapture()
        guard let audio = try await sink.finish(keep: true) else {
            throw MeetingCaptureError.noAudio
        }
        return audio
    }

    func cancel() async {
        guard let sink, !transitioning else { return }
        transitioning = true
        defer {
            transitioning = false
            self.sink = nil
            stream = nil
            captureID = nil
        }
        try? await stream?.stopCapture()
        _ = try? await sink.finish(keep: false)
    }
}

private enum MeetingCaptureError: LocalizedError {
    case busy
    case microphonePermission
    case microphoneUnavailable
    case systemAudioUnavailable
    case audioFormat
    case noAudio
    case lengthLimit

    var errorDescription: String? {
        switch self {
        case .busy: return "Meeting audio capture is busy."
        case .microphonePermission: return "Allow LocalFlow to use your microphone in System Settings."
        case .microphoneUnavailable: return "LocalFlow could not start the microphone."
        case .systemAudioUnavailable: return "Mac audio capture is unavailable. You can record using just the microphone."
        case .audioFormat: return "LocalFlow could not process the meeting audio format."
        case .noAudio: return "No meeting audio was recorded."
        case .lengthLimit: return "The meeting exceeded the two-hour recording limit."
        }
    }
}

/// AVCaptureSession, stream callbacks, and writes all use the same serial queue.
private final class MeetingAudioSink: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate,
    SCStreamOutput, SCStreamDelegate, @unchecked Sendable
{
    let queue = DispatchQueue(label: "dev.localflow.meeting-audio")
    private let microphone = MeetingAudioTrack()
    private let system: MeetingAudioTrack?
    private let onInterruption: @Sendable () -> Void
    private var session: AVCaptureSession?
    private var runtimeObserver: (any NSObjectProtocol)?
    private var writeError: (any Error)?
    private var closed = false

    init(includeSystemAudio: Bool, onInterruption: @escaping @Sendable () -> Void) {
        system = includeSystemAudio ? MeetingAudioTrack() : nil
        self.onInterruption = onInterruption
    }

    func startMicrophone() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async {
                do {
                    guard let device = AVCaptureDevice.default(for: .audio) else {
                        throw MeetingCaptureError.microphoneUnavailable
                    }
                    let input = try AVCaptureDeviceInput(device: device)
                    let output = AVCaptureAudioDataOutput()
                    output.setSampleBufferDelegate(self, queue: self.queue)
                    let session = AVCaptureSession()
                    guard session.canAddInput(input), session.canAddOutput(output) else {
                        throw MeetingCaptureError.microphoneUnavailable
                    }
                    session.addInput(input)
                    session.addOutput(output)
                    self.session = session
                    self.runtimeObserver = NotificationCenter.default.addObserver(
                        forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil
                    ) { [onInterruption = self.onInterruption] _ in onInterruption() }
                    session.startRunning()
                    guard session.isRunning else { throw MeetingCaptureError.microphoneUnavailable }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onInterruption()
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        if #available(macOS 15.0, *), type == .microphone {
            append(sampleBuffer, to: microphone)
        } else if type == .audio, let system {
            append(sampleBuffer, to: system)
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        append(sampleBuffer, to: microphone)
    }

    private func append(_ sample: CMSampleBuffer, to track: MeetingAudioTrack) {
        guard !closed, writeError == nil else { return }
        do {
            try track.append(sample)
        } catch {
            writeError = error
            onInterruption()
        }
    }

    func finish(keep: Bool) async throws -> URL? {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.closed = true
                if let observer = self.runtimeObserver { NotificationCenter.default.removeObserver(observer) }
                self.runtimeObserver = nil
                self.session?.stopRunning()
                self.session = nil
                self.microphone.close()
                self.system?.close()
                do {
                    if keep, let writeError = self.writeError { throw writeError }
                    let result = try keep ? self.makeRecording() : nil
                    self.removeTrackFiles(except: result)
                    continuation.resume(returning: result)
                } catch {
                    self.removeTrackFiles(except: nil)
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func makeRecording() throws -> URL {
        let tracks = [microphone, system].compactMap { $0 }.filter { $0.frameCount > 0 }
        guard let firstTrack = tracks.first else { throw MeetingCaptureError.noAudio }
        guard tracks.count > 1, let secondTrack = tracks.last else { return firstTrack.url }
        return try MeetingAudioTrack.mix(firstTrack, secondTrack)
    }

    private func removeTrackFiles(except preserved: URL?) {
        for url in [microphone.url, system?.url].compactMap({ $0 }) where url != preserved {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

private final class MeetingAudioTrack {
    private static let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    private static let blockFrames: AVAudioFrameCount = 4_096
    private static let maxFrames = AVAudioFramePosition((2 * 3_600 + 10) * 16_000)

    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("LocalFlow-meeting-\(UUID().uuidString).caf")
    private(set) var frameCount: AVAudioFramePosition = 0
    private var firstTimestamp: Double?
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?

    func append(_ sample: CMSampleBuffer) throws {
        guard sample.isValid, sample.numSamples > 0, let description = sample.formatDescription else { return }
        let inputFormat = AVAudioFormat(cmAudioFormatDescription: description)
        let frames = AVAudioFrameCount(sample.numSamples)
        guard let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frames) else {
            throw MeetingCaptureError.audioFormat
        }
        input.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample, at: 0, frameCount: Int32(frames), into: input.mutableAudioBufferList
        ) == noErr else { throw MeetingCaptureError.audioFormat }

        let output = try convert(input)
        guard output.frameLength > 0 else { return }
        if file == nil { file = try Self.openForWriting(url) }
        guard let file else { throw MeetingCaptureError.audioFormat }

        let timestamp = sample.presentationTimeStamp.seconds
        if timestamp.isFinite {
            if firstTimestamp == nil { firstTimestamp = timestamp }
            if let firstTimestamp {
                let offset = (timestamp - firstTimestamp) * Self.format.sampleRate
                let gap = offset - Double(frameCount)
                // Ignore sub-buffer jitter and keep longer gaps aligned between the tracks.
                if gap > 320 {
                    guard offset <= Double(Self.maxFrames) else { throw MeetingCaptureError.lengthLimit }
                    try writeSilence(to: file, frames: AVAudioFramePosition(gap.rounded()))
                }
            }
        }
        guard frameCount + AVAudioFramePosition(output.frameLength) <= Self.maxFrames else {
            throw MeetingCaptureError.lengthLimit
        }
        try file.write(from: output)
        frameCount += AVAudioFramePosition(output.frameLength)
    }

    func close() {
        file = nil
        converter = nil
    }

    private func convert(_ input: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        if input.format == Self.format { return input }
        if converter?.inputFormat != input.format {
            converter = AVAudioConverter(from: input.format, to: Self.format)
            converter?.primeMethod = .none
        }
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * Self.format.sampleRate
            / input.format.sampleRate)) + 16
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: capacity)
        else { throw MeetingCaptureError.audioFormat }

        var sentInput = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, status in
            if sentInput {
                status.pointee = .noDataNow
                return nil
            }
            sentInput = true
            status.pointee = .haveData
            return input
        }
        if let error { throw error }
        guard status != .error else { throw MeetingCaptureError.audioFormat }
        return output
    }

    private static func openForWriting(_ url: URL) throws -> AVAudioFile {
        let diskFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16, sampleRate: format.sampleRate, channels: 1, interleaved: true
        )!
        return try AVAudioFile(
            forWriting: url, settings: diskFormat.settings, commonFormat: .pcmFormatFloat32, interleaved: false
        )
    }

    private func writeSilence(to file: AVAudioFile, frames: AVAudioFramePosition) throws {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: Self.blockFrames),
              let channel = buffer.floatChannelData?[0]
        else { throw MeetingCaptureError.audioFormat }
        channel.update(repeating: 0, count: Int(Self.blockFrames))
        var remaining = frames
        while remaining > 0 {
            buffer.frameLength = min(Self.blockFrames, AVAudioFrameCount(remaining))
            try file.write(from: buffer)
            frameCount += AVAudioFramePosition(buffer.frameLength)
            remaining -= AVAudioFramePosition(buffer.frameLength)
        }
    }

    static func mix(_ first: MeetingAudioTrack, _ second: MeetingAudioTrack) throws -> URL {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalFlow-meeting-\(UUID().uuidString).caf")
        do {
            let output = try openForWriting(destination)
            let firstFile = try AVAudioFile(forReading: first.url, commonFormat: .pcmFormatFloat32, interleaved: false)
            let secondFile = try AVAudioFile(forReading: second.url, commonFormat: .pcmFormatFloat32, interleaved: false)
            let startDelta = second.firstTimestamp.flatMap { secondStart in
                first.firstTimestamp.map { secondStart - $0 }
            } ?? 0
            let delta = AVAudioFramePosition((startDelta * format.sampleRate).rounded())
            let firstOffset = max(0, -delta)
            let secondOffset = max(0, delta)
            let length = max(firstOffset + first.frameCount, secondOffset + second.frameCount)
            guard length <= maxFrames,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: blockFrames),
                  let scratch = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: blockFrames),
                  let mixed = buffer.floatChannelData?[0],
                  let source = scratch.floatChannelData?[0]
            else { throw MeetingCaptureError.audioFormat }

            var position: AVAudioFramePosition = 0
            while position < length {
                buffer.frameLength = min(blockFrames, AVAudioFrameCount(length - position))
                mixed.update(repeating: 0, count: Int(buffer.frameLength))
                for (input, offset) in [(firstFile, firstOffset), (secondFile, secondOffset)] {
                    let start = max(position, offset)
                    let end = min(position + AVAudioFramePosition(buffer.frameLength), offset + input.length)
                    guard start < end else { continue }
                    try input.read(into: scratch, frameCount: AVAudioFrameCount(end - start))
                    let index = Int(start - position)
                    for frame in 0..<Int(scratch.frameLength) {
                        mixed[index + frame] = min(1, max(-1, mixed[index + frame] + source[frame]))
                    }
                }
                try output.write(from: buffer)
                position += AVAudioFramePosition(buffer.frameLength)
            }
            return destination
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }
}
