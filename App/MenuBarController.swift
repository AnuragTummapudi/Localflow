import AppKit
import Combine
import SwiftUI
import Shared
import ModelManager
import PrivacyDashboard

/// Owns LocalFlow's menu bar item and menu actions.
/// Also directly manages the settings and history windows so the actions
/// never depend on the SwiftUI private `showSettingsWindow:` selector
/// (which is greyed-out when no SwiftUI Settings scene responder is installed).
@MainActor
public final class MenuBarController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var observer: (any NSObjectProtocol)?
    private var settingsWindowController: NSWindowController?
    private var meetingWindowController: NSWindowController?
    private var meetingActivity: AnyCancellable?

    /// Creates and configures a menu bar item.
    public override init() {
        super.init()
        configure()
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Updates the visible activity state.
    public func update(state: LocalFlowActivityState) {
        statusItem.button?.image = Self.image(for: state)
    }

    // MARK: - NSMenuDelegate

    public func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu(menu)
    }

    // MARK: - Private

    private func configure() {
        statusItem.button?.image = Self.image(for: .idle)
        statusItem.button?.toolTip = "LocalFlow"
        observer = NotificationCenter.default.addObserver(
            forName: .localFlowActivityStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let state = notification.object as? LocalFlowActivityState else { return }
            Task { @MainActor in
                self?.update(state: state)
                let tip: String
                switch state {
                case .idle: tip = "LocalFlow — Hold your dictation shortcut to speak"
                case .listening: tip = "Listening…"
                case .processing: tip = "Transcribing…"
                case .error:
                    tip = AppServices.shared.coordinator.lastErrorMessage
                        ?? "LocalFlow hit an error — try again"
                }
                self?.statusItem.button?.toolTip = tip
                if let menu = self?.statusItem.menu {
                    self?.rebuildMenu(menu)
                }
            }
        }

        let menu = NSMenu()
        menu.delegate = self
        rebuildMenu(menu)
        statusItem.menu = menu
    }

    private func rebuildMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        let coordinator = AppServices.shared.coordinator
        let currentState = coordinator.state

        if #available(macOS 26, *), AppServices.shared.meeting.phase.isBusy {
            if case .recording = AppServices.shared.meeting.phase {
                let stopItem = NSMenuItem(title: "Stop Meeting & Transcribe", action: #selector(stopMeetingAction), keyEquivalent: "")
                stopItem.target = self
                menu.addItem(stopItem)
            }
        } else if currentState == .listening || currentState == .processing {
            let statusTitle = currentState == .listening ? "● Listening…" : "◌ Transcribing…"
            let statusItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
            statusItem.isEnabled = false
            menu.addItem(statusItem)

            let stopItem = NSMenuItem(title: "Stop & Transcribe", action: #selector(stopDictationAction), keyEquivalent: "")
            stopItem.target = self
            menu.addItem(stopItem)

            let cancelItem = NSMenuItem(title: "Cancel Dictation", action: #selector(cancelDictationAction), keyEquivalent: "")
            cancelItem.target = self
            menu.addItem(cancelItem)

            menu.addItem(.separator())
        } else {
            // For keyboards without Fn/Right Option: starts hands-free; stop from this menu or the hotkey.
            let startItem = NSMenuItem(title: "Start Dictation", action: #selector(startDictationAction), keyEquivalent: "")
            startItem.target = self
            menu.addItem(startItem)
            menu.addItem(.separator())
        }

        if #available(macOS 26, *) {
            let meetingItem = NSMenuItem(title: "Meeting Notes…", action: #selector(openMeetingWindow), keyEquivalent: "")
            meetingItem.target = self
            menu.addItem(meetingItem)
            menu.addItem(.separator())
        }

        // ── Settings ──────────────────────────────────────────────────
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.target = self   // MUST be explicit — MenuBarController is not in the responder chain
        menu.addItem(settingsItem)

        // ── History (opens Settings at Dictation pane) ────────────────
        let historyItem = NSMenuItem(title: "History…", action: #selector(showHistory), keyEquivalent: "h")
        historyItem.target = self
        menu.addItem(historyItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit LocalFlow", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func stopMeetingAction() {
        if #available(macOS 26, *) {
            openMeetingWindow()
            Task { await AppServices.shared.meeting.stop() }
        }
    }

    @objc func openMeetingWindow() {
        guard #available(macOS 26, *) else { return }
        let services = AppServices.shared
        let meeting = services.meeting
        if meetingWindowController == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 620, height: 460),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "LocalFlow — Meeting Notes"
            window.contentViewController = NSHostingController(
                rootView: MeetingNotetakerView(meeting: meeting, coordinator: services.coordinator)
            )
            window.isReleasedWhenClosed = false
            window.center()
            meetingWindowController = NSWindowController(window: window)
            meetingActivity = meeting.$phase.sink { [weak self] phase in
                guard let self else { return }
                switch phase {
                case .ready:
                    self.update(state: services.coordinator.state)
                    self.statusItem.button?.toolTip = "LocalFlow"
                case .recording:
                    self.statusItem.button?.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "Recording meeting")
                    self.statusItem.button?.toolTip = "Recording meeting"
                default:
                    self.update(state: .processing)
                    self.statusItem.button?.toolTip = "Meeting Notes"
                }
            }
        }

        meetingWindowController?.showWindow(nil)
        meetingWindowController?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func startDictationAction() {
        Task { @MainActor in
            await AppServices.shared.coordinator.beginDictation(mode: .handsFree)
        }
    }

    @objc private func stopDictationAction() {
        Task { @MainActor in
            await AppServices.shared.coordinator.endDictation()
        }
    }

    @objc private func cancelDictationAction() {
        Task { @MainActor in
            AppServices.shared.coordinator.teardownSession(errorMessage: nil, clearErrorMessage: true)
        }
    }

    @objc private func showSettings() {
        openSettingsWindow()
    }

    @objc private func showHistory() {
        openSettingsWindow()
    }

    /// Creates (or recreates) the settings NSWindow with a SwiftUI hosting controller.
    public func openSettingsWindow() {
        // Reuse the open window: rebuilding it on every click made Settings blink and lose its scroll position.
        if let window = settingsWindowController?.window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let coordinator = AppServices.shared.coordinator
        let viewModel   = AppServices.shared.settingsViewModel

        let rootView = SettingsRootView(viewModel: viewModel)
            .environmentObject(coordinator)

        let hosting = NSHostingController(rootView: rootView)
        hosting.view.frame = NSRect(origin: .zero, size: LocalFlowDesign.settingsSize)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: LocalFlowDesign.settingsSize),
            styleMask: [.titled, .closable, .miniaturizable],
            backing:   .buffered,
            defer:     false
        )
        window.title = "LocalFlow — Settings"
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = LocalFlowDesign.nsCanvas
        window.titlebarAppearsTransparent = true
        window.contentMinSize = LocalFlowDesign.settingsSize
        window.styleMask.insert(.resizable)
        window.contentViewController = hosting
        window.setFrameAutosaveName("LocalFlowSettings")
        if !window.setFrameUsingName("LocalFlowSettings") { window.center() }
        window.isReleasedWhenClosed = false

        let controller = NSWindowController(window: window)
        settingsWindowController = controller
        controller.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Menu bar icon drawing

    private static func image(for state: LocalFlowActivityState) -> NSImage {
        let image = NSImage(size: NSSize(width: 22, height: 18))
        image.lockFocus()
        let color: NSColor = switch state {
        case .idle:       NSColor.labelColor
        case .listening:  LocalFlowDesign.nsMarker
        case .processing: LocalFlowDesign.nsSignal
        case .error:      NSColor.systemRed
        }
        color.setFill()
        LocalFlowDesign.resolvedWaveformPath(in: NSRect(x: 1, y: 4, width: 20, height: 10)).fill()
        image.unlockFocus()
        image.isTemplate = state == .idle
        return image
    }
}
