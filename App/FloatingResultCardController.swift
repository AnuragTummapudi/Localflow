import AppKit
import SwiftUI
import Combine

/// Displays a floating card with transcribed text when dictation completes without a focused text target.
@MainActor
public final class FloatingResultCardController {
    private var window: DictationPanel?
    var targetPID: pid_t?
    private var dismissTask: Task<Void, Never>?
    private let autoDismissDuration: TimeInterval = 12.0
    private let copiedDismissDuration: TimeInterval = 1.0

    /// Creates a floating result card controller.
    public init() {}

    /// Shows the floating result card at the same bottom-center anchor as the listening pill.
    public func show(text: String, status: String = "No text field selected", persistent: Bool = false) {
        dismissTask?.cancel()

        let view = FloatingResultCardView(
            text: text,
            status: status,
            onCopy: { [weak self] in
                // Keep the confirmation visible long enough to be read, then remove the card.
                self?.scheduleDismiss(after: self?.copiedDismissDuration ?? 1.0)
            },
            onClose: { [weak self] in
                self?.hide()
            }
        )

        let hosting = NSHostingController(rootView: view)
        let cardSize = CGSize(
            width: FloatingResultCardView.cardWidth,
            height: FloatingResultCardView.cardHeight(for: text)
        )

        let panel = ensurePanel(contentViewController: hosting, size: cardSize)
        panel.present(targetPID: targetPID)

        if !persistent { scheduleDismiss(after: autoDismissDuration) }
    }

    /// Hides the card and cancels pending timers.
    public func hide() {
        dismissTask?.cancel()
        dismissTask = nil
        window?.dismiss()
    }

    private func scheduleDismiss(after seconds: TimeInterval) {
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.hide()
            } catch {}
        }
    }

    private func ensurePanel(contentViewController: NSViewController, size: CGSize) -> DictationPanel {
        if let existing = window {
            existing.contentViewController = contentViewController
            existing.setContentSize(size)
            return existing
        }

        let panel = DictationPanel(size: size)
        panel.ignoresMouseEvents = false
        panel.contentViewController = contentViewController
        panel.setContentSize(size)
        self.window = panel
        return panel
    }

}
