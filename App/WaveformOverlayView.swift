import AppKit
import SwiftUI
import Shared

/// Live waveform levels driving the listening pill bars.
@MainActor
public final class WaveformOverlayModel: ObservableObject {
    public enum PillState: Equatable { case listening, transcribing, polishing, terminal(TerminalKind), cancelled }
    public enum TerminalKind: Equatable { case success, unchanged, error }
    public static let barCount = 11
    private static let envelope: [CGFloat] = [0.42, 0.60, 0.78, 0.92, 0.98, 1.00, 0.98, 0.92, 0.78, 0.60, 0.42]

    /// Normalized bar heights in 0…1 (left → right), 11 bars.
    @Published public var levels: [CGFloat] = Array(repeating: 0.15, count: 11)

    /// The active session mode (push-to-talk vs. locked hands-free).
    @Published public var mode: DictationSessionMode = .pushToTalk

    /// Whether the session is in the "Transcript cancelled" undo state.
    @Published public var isCancelled: Bool = false

    /// Text and button label of the countdown pill (also used for "Transcription failed" + Retry).
    @Published public var cancelledTitle = "Transcript cancelled"
    @Published public var cancelledActionTitle = "Undo"

    /// Whether the session is in the "Polished" state.
    @Published public var isPolished: Bool = false

    /// Whether recorded audio is being transcribed before insertion.
    @Published public var isProcessing: Bool = false
    @Published public var pillState: PillState = .listening

    /// Message to display in the polish state.
    @Published public var polishMessage: String = "Polished"

    /// Progress ratio (1.0 down to 0.0) for the cancellation countdown line.
    @Published public var cancelProgress: Double = 1.0

    /// Callbacks triggered from interactive buttons.
    public var onCancel: (() -> Void)?
    public var onFinishAndPaste: (() -> Void)?
    public var onUndo: (() -> Void)?

    private var countdownTask: Task<Void, Never>?

    /// Creates a waveform model.
    public init() {}

    /// Updates bars from microphone waveform samples.
    public func update(levels raw: [Float]) {
        guard !raw.isEmpty else {
            levels = Array(repeating: 0.15, count: Self.barCount)
            return
        }
        var next: [CGFloat] = []
        next.reserveCapacity(Self.barCount)
        for index in 0..<Self.barCount {
            let src = raw[index % raw.count]
            let env = Self.envelope[index]
            // Keep a visible idle floor so bars still breathe naturally between syllables.
            let boosted = min(1.0, max(0.12, CGFloat(src) * 1.45 + 0.10)) * env
            next.append(boosted)
        }
        // Light smoothing against the previous frame to keep waves fluid and professional.
        if levels.count == next.count {
            levels = zip(levels, next).map { prev, neu in prev * 0.40 + neu * 0.60 }
        } else {
            levels = next
        }
    }

    /// Triggers the "Transcript cancelled" countdown timer.
    public func triggerCancelled(
        title: String = "Transcript cancelled",
        actionTitle: String = "Undo",
        durationSeconds: Double = 3.5,
        onDismiss: @escaping () -> Void
    ) {
        countdownTask?.cancel()
        cancelledTitle = title
        cancelledActionTitle = actionTitle
        isCancelled = true
        pillState = .cancelled
        cancelProgress = 1.0

        let startTime = Date()
        countdownTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 30_000_000)
                } catch {
                    break
                }
                guard !Task.isCancelled, let self else { break }
                let elapsed = Date().timeIntervalSince(startTime)
                let remaining = max(0.0, 1.0 - (elapsed / durationSeconds))
                self.cancelProgress = remaining
                if remaining <= 0.0 {
                    self.countdownTask = nil
                    onDismiss()
                    break
                }
            }
        }
    }

    /// Resets from the cancelled state back to active.
    public func resetCancellation() {
        countdownTask?.cancel()
        countdownTask = nil
        isCancelled = false
        pillState = .listening
        cancelProgress = 1.0
    }

    /// Resets all temporary states (cancelled, polished) back to active.
    public func resetAll() {
        countdownTask?.cancel()
        countdownTask = nil
        isCancelled = false
        isPolished = false
        isProcessing = false
        pillState = .listening
        cancelProgress = 1.0
    }
}

/// Floating listening pill with rhythmic voice-reactive waveform bars, hands-free controls, and cancellation states.
public struct WaveformOverlayView: View {
    @ObservedObject public var model: WaveformOverlayModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredButton: HoveredButton?
    @State private var isUndoHovered = false

    private let signalTint = Color(red: 0.68, green: 0.73, blue: 1)

    public enum HoveredButton: Equatable, Sendable {
        case cancel
        case finish
    }

    private var initialHover: HoveredButton? = nil

    /// Creates the listening overlay.
    public init(model: WaveformOverlayModel, initialHover: HoveredButton? = nil) {
        self.model = model
        self.initialHover = initialHover
    }

    public var body: some View {
        Group {
            if model.pillState == .transcribing || model.pillState == .polishing {
                processingView
            } else if case .terminal = model.pillState {
                polishedView
            } else if model.pillState == .cancelled {
                cancelledView
            } else if model.mode == .handsFree {
                handsFreeView
            } else {
                pushToTalkView
            }
        }
    }

    // MARK: - Listening

    private var handsFreeView: some View {
        HStack(spacing: 12) {
            recordingButton(.cancel, label: "Cancel recording", symbol: "xmark", action: model.onCancel)
            waveform
            recordingButton(.finish, label: "Finish and paste", symbol: "checkmark", action: model.onFinishAndPaste)
        }
        .frame(width: LocalFlowDesign.handsFreePillSize.width, height: LocalFlowDesign.handsFreePillSize.height)
        .background(pillBackground(cornerRadius: LocalFlowDesign.handsFreePillSize.height / 2))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Hands-free recording")
    }

    private var waveform: some View {
        let levels = Array(model.levels.dropFirst().dropLast())
        return HStack(spacing: 2.5) {
            ForEach(Array(levels.enumerated()), id: \.offset) { index, level in
                let isCenter = (3...5).contains(index)
                Capsule(style: .continuous)
                    .fill(isCenter ? signalTint : LocalFlowDesign.inkDark.opacity(0.85))
                    .frame(width: 2, height: reduceMotion ? (isCenter ? 7 : 4) : max(3, level * 16))
            }
        }
        .frame(width: 42, height: 18)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: levels)
        .accessibilityHidden(true)
    }

    private func recordingButton(_ role: HoveredButton, label: String, symbol: String, action: (() -> Void)?) -> some View {
        let hovered = (hoveredButton ?? initialHover) == role
        return Button(action: { action?() }) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(role == .finish ? signalTint : LocalFlowDesign.inkDark)
                .frame(width: 30, height: 30)
                .background {
                    Circle()
                        .fill(hovered ? Color.white.opacity(0.12) : Color.clear)
                        .padding(4)
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
        .onHover { inside in
            if inside { hoveredButton = role }
            else if hoveredButton == role { hoveredButton = nil }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
    }

    private func pillBackground(cornerRadius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(LocalFlowDesign.darkSurface)
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
            }
    }

    // MARK: - "Polished ✨" State (Option + 1)

    private var processingView: some View {
        let size = LocalFlowDesign.processingPillSize(for: model.polishMessage)
        return HStack(spacing: 7) {
            ProgressView()
                .controlSize(.mini)
                .tint(Color.white)

            Text(model.polishMessage)
                .font(LocalFlowDesign.generalSans(size: 12.5, weight: .medium))
                .lineLimit(size.height > 40 ? 2 : 1)
                .multilineTextAlignment(.leading)
                .foregroundStyle(Color.white)
        }
        .padding(.horizontal, 13)
        .frame(width: size.width, height: size.height)
        .background(pillBackground(cornerRadius: size.height / 2))
        .accessibilityLabel(model.polishMessage)
    }

    private var polishedView: some View {
        let isError: Bool = { if case .terminal(.error) = model.pillState { return true }; return false }()
        let isUnchanged: Bool = { if case .terminal(.unchanged) = model.pillState { return true }; return false }()
        let size = LocalFlowDesign.polishPillSize(for: model.polishMessage)
        return HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : (isUnchanged ? "minus.circle" : "checkmark"))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(isError ? LocalFlowDesign.marker : signalTint)

            Text(model.polishMessage)
                .font(LocalFlowDesign.generalSans(size: 12.5, weight: .medium))
                .lineLimit(size.height > 40 ? 2 : 1)
                .multilineTextAlignment(.leading)
                .foregroundStyle(Color.white)
        }
        .padding(.horizontal, 13)
        .frame(width: size.width, height: size.height)
        .background(pillBackground(cornerRadius: size.height / 2))
        .accessibilityLabel(model.polishMessage)
    }

    // MARK: - "Transcript cancelled" State with Undo & Progress Countdown

    private var cancelledView: some View {
        ZStack(alignment: .bottomLeading) {
            HStack(spacing: 10) {
                Text(model.cancelledTitle)
                    .font(LocalFlowDesign.generalSans(size: 13.5, weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(Color.white)

                Spacer(minLength: 8)

                Button(action: { model.onUndo?() }) {
                    Text(model.cancelledActionTitle)
                        .font(LocalFlowDesign.generalSans(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isUndoHovered ? Color.white.opacity(0.24) : Color.white.opacity(0.15))
                        )
                }
                .buttonStyle(.plain)
                .onHover { isUndoHovered = $0 }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .frame(width: LocalFlowDesign.cancelledPillSize.width, height: LocalFlowDesign.cancelledPillSize.height)

            // Progress countdown line along the bottom edge
            GeometryReader { geo in
                VStack(alignment: .leading) {
                    Spacer(minLength: 0)
                    Rectangle()
                        .fill(Color(white: 0.92))
                        .frame(width: max(0, geo.size.width * CGFloat(model.cancelProgress)), height: 2)
                }
            }
            .frame(width: LocalFlowDesign.cancelledPillSize.width, height: LocalFlowDesign.cancelledPillSize.height)
            .clipShape(Capsule(style: .continuous))
        }
        .frame(width: LocalFlowDesign.cancelledPillSize.width, height: LocalFlowDesign.cancelledPillSize.height)
        .background(pillBackground(cornerRadius: LocalFlowDesign.cancelledPillSize.height / 2))
        .accessibilityLabel("\(model.cancelledTitle). Tap \(model.cancelledActionTitle).")
    }

    private var pushToTalkView: some View {
        waveform
            .frame(width: LocalFlowDesign.overlaySize.width, height: LocalFlowDesign.overlaySize.height)
            .background(pillBackground(cornerRadius: LocalFlowDesign.overlaySize.height / 2))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Listening")
    }
}

/// Back-compat name used by older call sites.
public typealias ListeningOrbOverlayView = WaveformOverlayView
public typealias ListeningOrbModel = WaveformOverlayModel
