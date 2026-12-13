import AppKit
import ApplicationServices
import SwiftUI
import Combine
import OSLog
import Shared

/// Shows the floating listening pill while dictation is active.
///
/// Reuses a single nonactivating panel (create-once) so subsequent hotkey
/// presses remain reliable — tearing down/recreating the panel caused missed
/// shows and AppKit layout warnings.
@MainActor
public final class OverlayWindowController {
    private var window: DictationPanel?
    var targetPID: pid_t?
    private let model = WaveformOverlayModel()
    private var levelsCancellable: AnyCancellable?
    private var terminalDismissTask: Task<Void, Never>?

    /// Callbacks invoked when interactive overlay buttons are tapped.
    public var onCancel: (() -> Void)? {
        get { model.onCancel }
        set { model.onCancel = newValue }
    }

    public var onFinishAndPaste: (() -> Void)? {
        get { model.onFinishAndPaste }
        set { model.onFinishAndPaste = newValue }
    }

    public var onUndo: (() -> Void)? {
        get { model.onUndo }
        set { model.onUndo = newValue }
    }

    /// Creates an overlay controller.
    public init() {}

    /// Shows the listening pill and begins observing waveform levels.
    public func show(mode: DictationSessionMode = .pushToTalk, levelsPublisher: AnyPublisher<[Float], Never>) {
        cancelTerminalDismissal()
        levelsCancellable?.cancel()
        model.resetCancellation()
        model.mode = mode
        model.pillState = .listening
        model.update(levels: Array(repeating: 0.15, count: WaveformOverlayModel.barCount))

        let size = mode == .handsFree ? LocalFlowDesign.handsFreeWindowSize : LocalFlowDesign.overlaySize
        let panel = ensurePanel(size: size)
        panel.ignoresMouseEvents = (mode == .pushToTalk)
        panel.setContentSize(size)
        panel.present(targetPID: targetPID)

        levelsCancellable = levelsPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] levels in
                self?.model.update(levels: levels)
            }
    }

    /// Convenience for one-shot initial levels without a live publisher.
    public func show(mode: DictationSessionMode = .pushToTalk, levels: [Float]) {
        model.mode = mode
        model.update(levels: levels)
        show(mode: mode, levelsPublisher: Just(levels).eraseToAnyPublisher())
    }

    /// Displays the "Transcript cancelled" state with Undo button and animated progress bar.
    public func showCancelled(
        title: String = "Transcript cancelled",
        actionTitle: String = "Undo",
        durationSeconds: Double = 3.5,
        onDismiss: @escaping () -> Void
    ) {
        cancelTerminalDismissal()
        levelsCancellable?.cancel()
        levelsCancellable = nil

        let size = LocalFlowDesign.cancelledPillSize
        let panel = ensurePanel(size: size)
        panel.ignoresMouseEvents = false
        panel.setContentSize(size)
        panel.present(targetPID: targetPID)

        model.triggerCancelled(title: title, actionTitle: actionTitle, durationSeconds: durationSeconds) { [weak self] in
            self?.hide()
            onDismiss()
        }
    }

    /// Displays the "Polished ✨" state at the bottom center of the screen (same anchor as speaking pill).
    public func showPolished(message: String = "Polished", durationSeconds: Double = 1.6) {
        showTerminal(message: message, kind: .success, durationSeconds: durationSeconds)
    }

    public func showNoChanges() { showTerminal(message: "Already clean", kind: .unchanged, durationSeconds: 1.8) }
    public func showError(_ message: String) { showTerminal(message: message, kind: .error, durationSeconds: 3.0) }
    public func showPolishing(message: String = "Rewriting privately on this Mac…") { showWorking(state: .polishing, message: message) }

    private func showTerminal(message: String, kind: WaveformOverlayModel.TerminalKind, durationSeconds: Double) {
        levelsCancellable?.cancel()
        levelsCancellable = nil
        cancelTerminalDismissal()

        model.resetAll()
        model.isPolished = true
        model.polishMessage = message
        model.pillState = .terminal(kind)

        let size = LocalFlowDesign.polishPillSize(for: message)
        let panel = ensurePanel(size: size)
        panel.ignoresMouseEvents = true
        panel.setContentSize(size)
        panel.present(targetPID: targetPID)

        terminalDismissTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(durationSeconds * 1_000_000_000)) } catch { return }
            guard let self, self.model.pillState == .terminal(kind) else { return }
            self.hide()
        }
    }

    /// Keeps a compact progress indicator visible between recording and insertion.
    public func showProcessing() {
        showWorking(state: .transcribing, message: "Transcribing")
    }

    private func showWorking(state: WaveformOverlayModel.PillState, message: String) {
        cancelTerminalDismissal()
        levelsCancellable?.cancel()
        levelsCancellable = nil

        model.resetAll()
        model.isProcessing = true
        model.pillState = state
        model.polishMessage = message

        let size = LocalFlowDesign.processingPillSize(for: message)
        let panel = ensurePanel(size: size)
        panel.ignoresMouseEvents = true
        panel.setContentSize(size)
        panel.present(targetPID: targetPID)
    }

    /// Hides the overlay without destroying the panel (keeps it ready for reuse).
    public func hide() {
        cancelTerminalDismissal()
        levelsCancellable?.cancel()
        levelsCancellable = nil
        model.resetAll()
        window?.dismiss()
    }

    // MARK: - Private

    private func ensurePanel(size: CGSize) -> DictationPanel {
        if let window {
            return window
        }

        let hosting = NSHostingController(rootView: WaveformOverlayView(model: model))
        let panel = DictationPanel(size: size, isPill: true)
        panel.ignoresMouseEvents = true
        panel.acceptsMouseMovedEvents = true
        panel.contentViewController = hosting
        panel.setContentSize(size)
        self.window = panel
        return panel
    }

    private func cancelTerminalDismissal() {
        terminalDismissTask?.cancel()
        terminalDismissTask = nil
    }
}

/// Shared by the listening pill and the copy card so they follow the same display and Spaces.
@MainActor
final class DictationPanel: NSPanel {
    private static let log = Logger(subsystem: "dev.localflow.LocalFlow", category: "DictationPill")
    private let isPill: Bool
    private var targetPID: pid_t?
    private var isPresented = false
    private var visibilityCheck: Task<Void, Never>?
    private var screenChanges = Set<AnyCancellable>()

    init(size: CGSize, isPill: Bool = false) {
        self.isPill = isPill
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true

        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshPosition() }
            .store(in: &screenChanges)

        if isPill {
            NSApplication.shared.publisher(for: \.currentSystemPresentationOptions)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refreshPosition() }
                .store(in: &screenChanges)
        }
    }

    func present(targetPID: pid_t?) {
        self.targetPID = targetPID
        isPresented = true
        refreshPosition()
        guard isPill else { return }
        visibilityCheck?.cancel()
        visibilityCheck = Task { @MainActor [weak self] in
            // Give AppKit time to place the panel in the newly active Space.
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard let self, self.isPresented, !Task.isCancelled else { return }
            guard !self.isVisible || !self.isOnActiveSpace || !self.occlusionState.contains(.visible) else { return }
            Self.log.notice("Dictation pill was hidden after ordering; retrying on the active Space.")
            self.orderOut(nil)
            self.refreshPosition()
        }
    }

    func dismiss() {
        visibilityCheck?.cancel()
        visibilityCheck = nil
        isPresented = false
        orderOut(nil)
    }

    private func refreshPosition() {
        guard isPresented else { return }
        let screens = NSScreen.screens
        let mouse = NSEvent.mouseLocation
        let target = targetPID.flatMap { Self.targetDisplay(pid: $0, screens: screens, detectFullscreen: isPill) }
        let screen = target?.screen
            ?? screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? screens.first
        guard let screen else { return }
        let visible = screen.visibleFrame
        let isFullScreen = target?.isFullScreen
            ?? NSApplication.shared.currentSystemPresentationOptions.contains(.fullScreen)
        let origin = isPill
            ? Self.pillOrigin(width: frame.width, screen: screen.frame, visible: visible,
                              isFullScreen: isFullScreen)
            : NSPoint(x: visible.midX - frame.width / 2, y: visible.minY + 4)
        setFrameOrigin(origin)
        orderFrontRegardless()
    }

    static func pillOrigin(width: CGFloat, screen: NSRect, visible: NSRect, isFullScreen: Bool) -> NSPoint {
        let edge = screen.minY + 14
        let y = isFullScreen ? edge : max(edge, visible.minY + 4)
        return NSPoint(x: screen.midX - width / 2, y: y)
    }

    private static func targetDisplay(pid: pid_t, screens: [NSScreen], detectFullscreen: Bool)
        -> (screen: NSScreen, isFullScreen: Bool?)? {
        guard let primary = screens.first else { return nil }
        if screens.count == 1 && !detectFullscreen { return (primary, nil) }
        let frames = screens.map(\.frame)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var focusedScreenIndex: Int?
        var window: CFTypeRef?
        var position: CFTypeRef?
        var size: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
           let window, CFGetTypeID(window) == AXUIElementGetTypeID(),
           AXUIElementCopyAttributeValue(window as! AXUIElement, kAXPositionAttribute as CFString, &position) == .success,
           AXUIElementCopyAttributeValue(window as! AXUIElement, kAXSizeAttribute as CFString, &size) == .success,
           let position, CFGetTypeID(position) == AXValueGetTypeID(),
           let size, CFGetTypeID(size) == AXValueGetTypeID() {
            var origin = CGPoint.zero
            var dimensions = CGSize.zero
            if AXValueGetValue(position as! AXValue, .cgPoint, &origin),
               AXValueGetValue(size as! AXValue, .cgSize, &dimensions) {
                let bounds = CGRect(x: origin.x, y: primary.frame.maxY - origin.y - dimensions.height,
                                    width: dimensions.width, height: dimensions.height)
                if let index = screenIndex(for: bounds, screenFrames: frames) {
                    let screen = screens[index]
                    if !detectFullscreen { return (screen, nil) }
                    var fullScreen: CFTypeRef?
                    AXUIElementCopyAttributeValue(window as! AXUIElement, "AXFullScreen" as CFString, &fullScreen)
                    if (fullScreen as? Bool) == true || fillsDisplay(bounds, screen.frame) {
                        return (screen, true)
                    }
                    focusedScreenIndex = index
                }
            }
        }
        // The focused AX window can report transient bounds during a Space transition.
        if let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] {
            for window in windows where (window[kCGWindowOwnerPID as String] as? Int32) == pid
                && (window[kCGWindowLayer as String] as? Int) == 0 {
                guard let coordinates = window[kCGWindowBounds as String] as? [String: Any],
                      let rect = CGRect(dictionaryRepresentation: coordinates as CFDictionary)
                else { continue }
                let bounds = CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY,
                                    width: rect.width, height: rect.height)
                if let index = screenIndex(for: bounds, screenFrames: frames),
                   focusedScreenIndex == nil || focusedScreenIndex == index {
                    let screen = screens[index]
                    return (screen, fillsDisplay(bounds, screen.frame))
                }
            }
        }
        if let focusedScreenIndex { return (screens[focusedScreenIndex], false) }
        if screens.count == 1 { return (primary, nil) }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, let screen = NSScreen.main {
            return (screen, nil)
        }
        return nil
    }

    // Chromium can omit AXFullScreen. A desktop window maximized to the work area
    // still has a menu-bar inset, so require the window to reach all four display edges.
    static func fillsDisplay(_ window: CGRect, _ display: CGRect) -> Bool {
        let tolerance: CGFloat = 2
        return abs(window.minX - display.minX) <= tolerance
            && abs(window.maxX - display.maxX) <= tolerance
            && abs(window.minY - display.minY) <= tolerance
            && abs(window.maxY - display.maxY) <= tolerance
    }

    static func screenIndex(for window: CGRect, screenFrames: [CGRect]) -> Int? {
        let overlaps = screenFrames.map { window.intersection($0) }
        let areas = overlaps.map { $0.isNull ? 0 : $0.width * $0.height }
        guard let index = areas.indices.max(by: { areas[$0] < areas[$1] }), areas[index] > 0 else { return nil }
        return index
    }
}
