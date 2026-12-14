import AppKit
import AVFoundation
import Engines
import ModelManager
import Shared
import SwiftUI
import UniformTypeIdentifiers

private struct SarvamMeetingEngine: STTEngine {
    private let client = CloudAPIClient()

    func transcribe(audio: CapturedAudio) async throws -> STTResult {
        let text = try await client.transcribe(audio, provider: .sarvam, preferRawTranscript: true)
        return STTResult(text: text)
    }
}

@available(macOS 26, *)
@MainActor
final class MeetingNotetaker: ObservableObject {
    enum Phase: Equatable {
        case ready, starting, recording(Date), stopping, transcribing, makingNotes

        var isBusy: Bool { self != .ready }
    }

    // The sidebar recreates detail views on navigation. Keep meeting choices with the session.
    enum Output { case summary, notes, transcript }
    @Published var output = Output.summary
    @Published var includeSystemAudio = false
    @Published var useSarvam = false

    @Published private(set) var phase = Phase.ready
    @Published private(set) var transcript = ""
    @Published private(set) var summary = ""
    @Published private(set) var notes = ""
    @Published private(set) var message: String?
    @Published private(set) var recordingURL: URL?
    @Published private(set) var progress = 0.0

    @Published private(set) var needsExport = false
    private let recorder = MeetingAudioRecorder()
    private var engine: (any STTEngine)?
    private var recordingLimit: Task<Void, Never>?

    init() {
        recorder.onInterruption = { [weak self] in
            Task { await self?.stop(interrupted: true) }
        }
    }

    func start(includeSystemAudio: Bool, useSarvam: Bool, coordinator: DictationCoordinator) async {
        guard phase == .ready, recordingURL == nil else { return }
        guard coordinator.canStartMeeting else {
            message = "Finish the current LocalFlow task before starting a meeting."
            return
        }

        phase = .starting
        message = nil
        do {
            let engine: any STTEngine
            if useSarvam {
                guard !LocalFlowSettings.shared.hardBlockNetworkAfterModelsDownloaded else {
                    throw LocalFlowError.networkBlocked
                }
                guard try ProviderKeyStore().read(.sarvam) != nil else {
                    throw LocalFlowError.providerFailed("Add your Sarvam API key in Settings → Speech & AI.")
                }
                engine = SarvamMeetingEngine()
            } else {
                engine = try await Self.offlineEngine()
            }
            try await recorder.start(includeSystemAudio: includeSystemAudio)
            self.engine = engine
            needsExport = false
            summary = ""
            transcript = ""
            notes = ""
            progress = 0
            phase = .recording(.now)
            recordingLimit = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(120 * 60)) } catch { return }
                self?.recordingLimit = nil
                await self?.stop()
            }
        } catch {
            await recorder.cancel()
            message = error.localizedDescription
            phase = .ready
        }
    }

    func stop(interrupted: Bool = false) async {
        guard case .recording = phase else { return }
        phase = .stopping
        recordingLimit?.cancel()
        recordingLimit = nil
        do {
            recordingURL = try await recorder.stop()
            await transcribeRecording()
            if interrupted, message == nil {
                message = "Audio capture was interrupted. These notes cover the audio recorded before it stopped."
            }
        } catch {
            await recorder.cancel()
            engine = nil
            message = error.localizedDescription
            phase = .ready
        }
    }

    func retryTranscription() async {
        guard phase == .ready else { return }
        await transcribeRecording()
    }

    func discardRecording() {
        guard phase == .ready else { return }
        if let recordingURL { try? FileManager.default.removeItem(at: recordingURL) }
        recordingURL = nil
        engine = nil
        message = nil
    }

    func generateNotes() async {
        guard phase == .ready, !transcript.isEmpty else { return }
        await summarize()
    }

    func exportNotes() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "LocalFlow Meeting.md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var sections: [String] = []
        if !summary.isEmpty { sections.append("# Summary\n\n\(summary)") }
        if !notes.isEmpty { sections.append("# Meeting notes\n\n\(notes)") }
        sections.append("# Transcript\n\n\(transcript)")
        let content = sections.joined(separator: "\n\n")
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            needsExport = false
        } catch {
            message = error.localizedDescription
        }
    }

    private func transcribeRecording() async {
        guard let recordingURL, let engine else { return }
        phase = .transcribing
        message = nil
        progress = 0
        do {
            transcript = try await Self.transcribe(recordingURL, using: engine) { [weak self] progress in
                self?.progress = progress
            }
            needsExport = true
            try? FileManager.default.removeItem(at: recordingURL)
            self.recordingURL = nil
            self.engine = nil
            await summarize()
        } catch {
            message = error.localizedDescription
            phase = .ready
        }
    }

    private func summarize() async {
        phase = .makingNotes
        message = nil
        do {
            (summary, notes) = try await MeetingNotesGenerator.generate(from: transcript)
            output = summary.isEmpty ? .notes : .summary
            if summary.isEmpty { message = "Summary unavailable. Notes and transcript are ready." }
        } catch {
            message = error.localizedDescription
        }
        phase = .ready
    }

    private static func offlineEngine() async throws -> any STTEngine {
        if await appleSpeechModelIsInstalled() { return AppleSpeechEngine(meetingMode: true) }
        let manager = ModelManager.shared
        let whisper = ModelTier.whisperLargeV3Turbo
        if manager.localModelExists(for: whisper) {
            return WhisperEngine(
                modelDirectory: manager.modelDirectory(for: whisper),
                modelName: "openai_whisper-large-v3_turbo"
            )
        }
        throw LocalFlowError.modelUnavailable(
            "Prepare Apple Speech or download Whisper Large v3 Turbo in Settings → Speech & AI before recording a meeting."
        )
    }

    nonisolated static func transcribe(
        _ url: URL,
        using engine: any STTEngine,
        progress: @MainActor (Double) -> Void
    ) async throws -> String {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate * 28)) else {
            throw LocalFlowError.transcriptionFailed("The meeting recording could not be read.")
        }

        var transcript: [String] = []
        while file.framePosition < file.length {
            try Task.checkCancellation()
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] else { break }
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            let audio = CapturedAudio(buffer: nil, samples: samples, sampleRate: format.sampleRate)
            if audio.hasMeaningfulAudio, Double(buffer.frameLength) / format.sampleRate >= 0.12 {
                let result = try await engine.transcribe(audio: audio)
                let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { transcript.append(text) }
            }
            await progress(Double(file.framePosition) / Double(file.length))
        }
        guard !transcript.isEmpty else {
            throw LocalFlowError.transcriptionFailed("No speech was recognized in this meeting.")
        }
        return transcript.joined(separator: "\n\n")
    }
}

@available(macOS 26, *)
struct MeetingNotetakerView: View {
    @ObservedObject var meeting: MeetingNotetaker
    let coordinator: DictationCoordinator
    private var displayedText: String {
        if meeting.notes.isEmpty { return meeting.transcript }
        switch meeting.output {
        case .summary: return meeting.summary.isEmpty ? meeting.notes : meeting.summary
        case .notes: return meeting.notes
        case .transcript: return meeting.transcript
        }
    }

    @State private var confirmRecording = false
    @State private var confirmDiscard = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                LFPaneTitle("Meeting Notes", subtitle: meeting.useSarvam
                    ? "Sarvam transcribes the audio. Apple Intelligence writes notes on this Mac."
                    : "Audio and notes stay on this Mac.")
                Spacer()
                if case .recording(let started) = meeting.phase {
                    Label { Text(started, style: .timer).monospacedDigit() } icon: {
                        Image(systemName: "record.circle.fill").foregroundStyle(.red)
                    }
                    .accessibilityLabel("Recording")
                }
            }

            if let message = meeting.message {
                Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
            }

            if meeting.phase == .ready && meeting.recordingURL == nil {
                VStack(alignment: .leading, spacing: 14) {
                    Picker("Transcription", selection: $meeting.useSarvam) {
                        Text("On this Mac").tag(false)
                        Text("Sarvam Dictate · Cloud").tag(true)
                    }
                    Divider()
                    Toggle("Include Mac audio for online meetings", isOn: $meeting.includeSystemAudio)
                        .toggleStyle(.switch)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
                .background(LocalFlowDesign.card, in: RoundedRectangle(cornerRadius: 12))
            }

            if meeting.transcript.isEmpty {
                Spacer()
                status
                Spacer()
            } else {
                if meeting.notes.isEmpty {
                    Text("Transcript").font(.headline)
                } else {
                    Picker("Meeting output", selection: $meeting.output) {
                        if !meeting.summary.isEmpty { Text("Summary").tag(MeetingNotetaker.Output.summary) }
                        Text("Notes").tag(MeetingNotetaker.Output.notes)
                        Text("Transcript").tag(MeetingNotetaker.Output.transcript)
                    }
                    .pickerStyle(.segmented)
                }
                if meeting.phase == .makingNotes { status }

                ScrollView {
                    Text(displayedText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }

            if meeting.needsExport {
                Text("Export to keep this meeting after quitting LocalFlow.").font(.caption).foregroundStyle(.secondary)
            }
            Divider()

            HStack {
                if meeting.phase == .ready, meeting.recordingURL != nil {
                    Button("Discard Recording", role: .destructive) { confirmDiscard = true }
                    Spacer()
                    Button("Retry Transcription") { Task { await meeting.retryTranscription() } }
                        .buttonStyle(.borderedProminent)
                } else if case .recording = meeting.phase {
                    Spacer()
                    Button("Stop & Transcribe") { Task { await meeting.stop() } }
                        .buttonStyle(.borderedProminent)
                } else if meeting.phase == .ready {
                    if !meeting.transcript.isEmpty {
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(displayedText, forType: .string)
                        }
                        Button("Export Markdown…") { meeting.exportNotes() }
                        if meeting.notes.isEmpty {
                            Button("Generate Notes") { Task { await meeting.generateNotes() } }
                        }
                    }
                    Spacer()
                    Button(meeting.transcript.isEmpty ? "Start Recording" : "Record New Meeting") {
                        confirmRecording = true
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .tint(LocalFlowDesign.signal)
        .confirmationDialog("Start recording this meeting?", isPresented: $confirmRecording, titleVisibility: .visible) {
            Button(meeting.useSarvam ? "Record & Send Audio to Sarvam" : "Start Recording") {
                Task { await meeting.start(includeSystemAudio: meeting.includeSystemAudio, useSarvam: meeting.useSarvam, coordinator: coordinator) }
            }
        } message: {
            Text("Let everyone know before recording. Recording stops after two hours. "
                 + (meeting.useSarvam ? "Audio will be sent to Sarvam for transcription using your API key. Usage charges may apply. " : "")
                 + (meeting.transcript.isEmpty ? "" : "Export the current meeting first to keep it."))
        }
        .confirmationDialog("Discard this recording?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard Recording", role: .destructive) { meeting.discardRecording() }
        }
    }

    @ViewBuilder private var status: some View {
        switch meeting.phase {
        case .starting: ProgressView("Preparing audio capture…")
        case .stopping: ProgressView("Finishing recording…")
        case .transcribing: ProgressView(meeting.useSarvam ? "Transcribing with Sarvam…" : "Transcribing on this Mac…", value: meeting.progress)
        case .makingNotes: ProgressView("Generating notes on this Mac…")
        case .recording: Text("Recording continues when you switch panes or close this window.")
        case .ready:
            if meeting.recordingURL == nil && meeting.transcript.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "waveform")
                        .font(.system(size: 32))
                        .foregroundStyle(LocalFlowDesign.signal)
                    Text("Ready to record").font(LocalFlowDesign.instrumentSerif(size: 23))
                    Text("After recording, review the transcript and use Apple Intelligence for notes and a summary.")
                        .foregroundStyle(LocalFlowDesign.graphite)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}
