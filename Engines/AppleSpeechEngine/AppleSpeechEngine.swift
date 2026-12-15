import AVFoundation
import Foundation
import Shared
import Speech
import OSLog

// MARK: - Availability check

/// Returns true when the Apple Speech engine API is available on this OS.
public func appleSpeechEngineIsAvailable() -> Bool {
    if #available(macOS 26, *) {
        return true
    }
    return false
}

// MARK: - AppleSpeechEngine

/// An STT engine backed by Apple's on-device SpeechAnalyzer (macOS 26+).
///
/// Critical: do **not** call `start(inputSequence:)` and then yield into that
/// stream on the same task — `start` can wait for the stream and deadlock
/// (LocalFlow stuck on blue "Transcribing…" forever; logs stop after convert).
///
/// Working path: convert mic PCM → `bestAvailableAudioFormat`, write a temp
/// CAF, then `start(inputAudioFile:finishAfterFile: true)` (same pattern as
/// production SpeechAnalyzer helpers). Hard timeout so UI never hangs.
public final class AppleSpeechEngine: STTEngine, @unchecked Sendable {

    private let meetingMode: Bool

    /// Meeting segments can be silent and must use installed assets.
    public init(meetingMode: Bool = false) {
        self.meetingMode = meetingMode
    }

    /// Longer recordings get longer, up to 95 s at the 10-minute limit: under the app's own 120 s cutoff.
    static func timeout(forAudioSeconds seconds: Double) -> Double { 20 + seconds / 8 }

    /// Transcribes captured audio using SpeechAnalyzer.
    public func transcribe(audio: CapturedAudio) async throws -> STTResult {
        if #available(macOS 26, *) {
            return try await withTimeout(seconds: Self.timeout(forAudioSeconds: Double(audio.samples.count) / max(audio.sampleRate, 1))) {
                try await self.transcribeOnMacOS26(audio: audio)
            }
        } else {
            throw LocalFlowError.modelUnavailable("Apple Speech requires macOS 26 or later.")
        }
    }

    private static let log = Logger(subsystem: "dev.localflow.LocalFlow", category: "AppleSpeech")

    // A stale inventory result can disagree with the analyzer's ability to load the model.
    @available(macOS 26, *)
    static func recoverModelIfNeeded(
        status: AssetInventory.Status, locale: Locale, prepare: () async throws -> Void
    ) async throws {
        guard status != .installed else { return }
        log.warning("Speech asset status after installation: \(String(describing: status), privacy: .public)")
        try await Task.sleep(for: .milliseconds(350))
        do {
            try await prepare()
            log.info("Speech model preparation recovered")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let failure = error as NSError
            log.error("Speech model preparation failed: \(failure.domain, privacy: .public) \(failure.code)")
            throw LocalFlowError.modelUnavailable(
                "Apple Speech couldn't load its \(locale.identifier) model. Try again in a moment; if it keeps failing, quit and reopen LocalFlow, or choose Local models in Settings → General."
            )
        }
    }

    private func withTimeout<T: Sendable>(
        seconds: Double,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw LocalFlowError.transcriptionFailed(
                    "Apple Speech timed out. Try again — if this keeps happening, download Parakeet in Settings as a fallback."
                )
            }
            let value = try await group.next()!
            group.cancelAll()
            return value
        }
    }
}

// MARK: - macOS 26 implementation

@available(macOS 26, *)
private extension AppleSpeechEngine {
    static var cachedAnalyzerFormat: AVAudioFormat?
    static var cachedLocale: Locale?

    func transcribeOnMacOS26(audio: CapturedAudio) async throws -> STTResult {
        guard SpeechTranscriber.isAvailable else {
            throw LocalFlowError.modelUnavailable(
                "Apple Speech is unavailable on this Mac. Download Parakeet in Settings as a fallback."
            )
        }

        guard let buffer = audio.buffer, buffer.frameLength > 0 else {
            throw LocalFlowError.transcriptionFailed(
                "AppleSpeechEngine requires a captured PCM buffer."
            )
        }

        let seconds = Double(buffer.frameLength) / max(buffer.format.sampleRate, 1)
        guard seconds >= 0.12 else {
            throw LocalFlowError.transcriptionFailed(
                "No speech captured. Hold the hotkey while you speak."
            )
        }


        let locale = await preferredLocale()
        let initial = SpeechTranscriber(locale: locale, preset: .transcription)
        var status = await AssetInventory.status(forModules: [initial])
        if status != .installed {
            guard !meetingMode else {
                throw LocalFlowError.modelUnavailable("The Apple Speech model must be installed before transcribing offline.")
            }
            try await installAssetsIfNeeded(modules: [initial], locale: locale)
            status = await AssetInventory.status(forModules: [initial])
        }
        let transcriber = status == .installed ? initial : SpeechTranscriber(locale: locale, preset: .transcription)
        let modules: [any SpeechModule] = [transcriber]

        let analyzerFormat: AVAudioFormat
        if let cached = Self.cachedAnalyzerFormat {
            analyzerFormat = cached
        } else if let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) {
            Self.cachedAnalyzerFormat = format
            analyzerFormat = format
        } else {
            throw LocalFlowError.transcriptionFailed(
                "Apple Speech could not provide a compatible audio format."
            )
        }

        let converted = try convert(buffer, to: analyzerFormat)


        let fileURL = try writeTemporaryAudioFile(from: converted, format: analyzerFormat)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let audioFile = try AVAudioFile(forReading: fileURL)
        let analyzer = SpeechAnalyzer(modules: modules)

        try await Self.recoverModelIfNeeded(status: status, locale: locale) {
            try await analyzer.prepareToAnalyze(in: analyzerFormat)
        }

        let resultsTask = Task<String, Error> {
            var best = ""
            var lastPartial = ""
            for try await result in transcriber.results {
                let plain = String(result.text.characters)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !plain.isEmpty else { continue }
                if result.isFinal {
                    if !best.isEmpty { best.append(" ") }
                    best.append(plain)
                } else {
                    lastPartial = plain
                }
            }
            let trimmed = best.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
            return lastPartial
        }

        do {

            try await analyzer.start(inputAudioFile: audioFile, finishAfterFile: true)
            // Cancelling matters: without it the timeout above would wait for this task forever.
            let fullText = try await withTaskCancellationHandler {
                try await resultsTask.value
            } onCancel: {
                resultsTask.cancel()
            }

            guard meetingMode || !fullText.isEmpty else {
                throw LocalFlowError.transcriptionFailed(
                    "Apple Speech returned empty text. Try speaking a bit longer."
                )
            }
            return STTResult(text: fullText, confidence: 1.0)
        } catch let error as LocalFlowError {
            resultsTask.cancel()
            throw error
        } catch {
            resultsTask.cancel()
            throw LocalFlowError.transcriptionFailed(
                "Apple SpeechAnalyzer failed: \(error.localizedDescription)"
            )
        }
    }

    func preferredLocale() async -> Locale {
        if let cached = Self.cachedLocale { return cached }
        let supported = await SpeechTranscriber.supportedLocales
        let systemLocale = Locale.current
        let resolved: Locale
        if let match = await SpeechTranscriber.supportedLocale(equivalentTo: systemLocale) {
            resolved = match
        } else {
            let enUS = Locale(identifier: "en-US")
            if let match = await SpeechTranscriber.supportedLocale(equivalentTo: enUS) {
                resolved = match
            } else {
                resolved = supported.first ?? enUS
            }
        }
        Self.cachedLocale = resolved
        return resolved
    }

    func installAssetsIfNeeded(modules: [any SpeechModule], locale: Locale) async throws {
        let reserved = await AssetInventory.reservedLocales
        if !reserved.contains(where: { $0.identifier == locale.identifier }),
           reserved.count >= AssetInventory.maximumReservedLocales,
           let oldest = reserved.last {
            await AssetInventory.release(reservedLocale: oldest)
        }
        _ = try await AssetInventory.reserve(locale: locale)

        if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
            try await request.downloadAndInstall()
        }
    }

    func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        if buffer.format == format { return buffer }
        guard let converter = AVAudioConverter(from: buffer.format, to: format) else {
            throw LocalFlowError.transcriptionFailed("Could not create AVAudioConverter for Apple Speech.")
        }

        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = max(1, AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64)
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw LocalFlowError.transcriptionFailed("Could not allocate converted PCM buffer.")
        }

        var consumed = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        if let conversionError {
            throw LocalFlowError.transcriptionFailed(
                "Audio conversion failed: \(conversionError.localizedDescription)"
            )
        }
        guard status != .error, output.frameLength > 0 else {
            throw LocalFlowError.transcriptionFailed("Audio conversion failed or produced empty audio.")
        }
        return output
    }

    func writeTemporaryAudioFile(from buffer: AVAudioPCMBuffer, format: AVAudioFormat) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("localflow-apple-speech-\(UUID().uuidString).caf")
        let file = try AVAudioFile(
            forWriting: url,
            settings: format.settings,
            commonFormat: format.commonFormat,
            interleaved: format.isInterleaved
        )
        try file.write(from: buffer)
        return url
    }
}

// MARK: - Asset readiness helpers

/// Checks whether the Apple Speech on-device model is installed and ready.
public func appleSpeechModelIsInstalled() async -> Bool {
    if #available(macOS 26, *) {
        guard SpeechTranscriber.isAvailable else { return false }
        let locale = await resolvePreferredAppleSpeechLocale()
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        let status = await AssetInventory.status(forModules: [transcriber])
        return status == .installed
    }
    return false
}

/// Downloads and installs Apple's on-device speech asset when missing.
public func ensureAppleSpeechModelInstalled() async throws {
    if #available(macOS 26, *) {
        guard SpeechTranscriber.isAvailable else {
            throw LocalFlowError.modelUnavailable(
                "Apple Speech is unavailable on this Mac. Download Parakeet in Settings as a fallback."
            )
        }
        let locale = await resolvePreferredAppleSpeechLocale()
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        let modules: [any SpeechModule] = [transcriber]

        let reserved = await AssetInventory.reservedLocales
        if !reserved.contains(where: { $0.identifier == locale.identifier }),
           reserved.count >= AssetInventory.maximumReservedLocales,
           let oldest = reserved.last {
            await AssetInventory.release(reservedLocale: oldest)
        }
        _ = try await AssetInventory.reserve(locale: locale)

        if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
            try await request.downloadAndInstall()
        }
        let status = await AssetInventory.status(forModules: modules)
        guard status == .installed else {
            throw LocalFlowError.modelUnavailable(
                "Apple Speech model is not installed yet. Check System Settings → Apple Intelligence / Language, then retry."
            )
        }
        return
    }
    throw LocalFlowError.modelUnavailable("Apple Speech requires macOS 26 or later.")
}

/// Triggers Apple's own on-device model download for the preferred locale (best-effort).
public func requestAppleSpeechModelInstallation() async {
    try? await ensureAppleSpeechModelInstalled()
}

@available(macOS 26, *)
private func resolvePreferredAppleSpeechLocale() async -> Locale {
    let systemLocale = Locale.current
    if let match = await SpeechTranscriber.supportedLocale(equivalentTo: systemLocale) {
        return match
    }
    let enUS = Locale(identifier: "en-US")
    if let match = await SpeechTranscriber.supportedLocale(equivalentTo: enUS) {
        return match
    }
    let supported = await SpeechTranscriber.supportedLocales
    return supported.first ?? enUS
}
