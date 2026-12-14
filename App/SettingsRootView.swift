import SwiftUI
import AppKit
import Shared
import PrivacyDashboard
import ModelManager
import Engines
import TextInjection
import HotkeyManager
import SmartFormatting

// MARK: - Settings Root

/// The complete LocalFlow settings window — sidebar + detail NavigationSplitView layout.
public struct SettingsRootView: View {
    /// The settings view model.
    @ObservedObject public var viewModel: SettingsViewModel
    @EnvironmentObject private var coordinator: DictationCoordinator

    /// Creates the settings root view.
    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    /// The view body.
    public var body: some View {
        // Avoid NavigationSplitView inside a custom NSWindow — it often renders
        // a blank white content area on macOS 26 menu-bar apps.
        HStack(spacing: 0) {
            SettingsSidebar(selection: $viewModel.selectedPane)
                .frame(width: 200)
                .frame(maxHeight: .infinity, alignment: .top)

            Divider()
                .background(LocalFlowDesign.hairline)

            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(LocalFlowDesign.canvas)
        }
        .frame(minWidth: LocalFlowDesign.settingsSize.width, minHeight: LocalFlowDesign.settingsSize.height)
        .background(LocalFlowDesign.canvas)
        .preferredColorScheme(.light)
    }

    @ViewBuilder
    private var detailPane: some View {
        Group {
            switch viewModel.selectedPane {
            case .dictation:
                DictationPane(
                    store: viewModel.historyStore,
                    hotkeyName: viewModel.settings.activeHotkey.displayName
                )
            case .meetingNotes:
                if #available(macOS 26, *) {
                    MeetingNotetakerView(meeting: AppServices.shared.meeting, coordinator: coordinator)
                }
            case .insights:
                InsightsPane(store: viewModel.historyStore)
            case .dictionary:
                DictionaryPane(store: viewModel.vocabularyStore)
            case .general:
                GeneralSettingsView(viewModel: viewModel)
            case .speech:
                SpeechSettingsView()
            case .smartFormatting:
                FormattingSettingsView(settings: viewModel.settings)
            case .commandMode:
                CommandModeSettingsView()
            case .privacyDashboard:
                PrivacySettingsView(model: viewModel.privacyModel, activeEngineName: viewModel.activeEngineName)
            }
        }
        .id(viewModel.selectedPane)
        .transition(.opacity)
    }
}

// MARK: - Sidebar

private struct SettingsSidebar: View {
    @Binding var selection: SettingsPane
    @ObservedObject private var updater = AppServices.shared.updater

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                LocalFlowDesign.logomark(size: CGSize(width: 22, height: 14), color: LocalFlowDesign.signal)
                Text("LocalFlow")
                    .font(LocalFlowDesign.generalSans(size: 14, weight: .semibold))
                    .foregroundStyle(LocalFlowDesign.ink)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider()
                .background(LocalFlowDesign.graphite.opacity(0.18))

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(SettingsPane.Group.allCases, id: \.self) { group in
                        Text(group.rawValue)
                            .font(LocalFlowDesign.generalSans(size: 11, weight: .medium))
                            .foregroundStyle(LocalFlowDesign.graphite.opacity(0.8))
                            .padding(.horizontal, 10)
                            .padding(.top, group == .activity ? 4 : 14)
                            .padding(.bottom, 4)
                        ForEach(SettingsPane.allCases.filter { $0.group == group && $0.isAvailable }) { pane in
                            SidebarRow(pane: pane, isSelected: selection == pane) {
                                withAnimation(.easeOut(duration: 0.15)) { selection = pane }
                            }
                        }
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 8)
            }

            Divider().background(LocalFlowDesign.hairline)
            VStack(alignment: .leading, spacing: 5) {
                if let version = updater.version {
                    Text("Version \(version)")
                        .font(LocalFlowDesign.fragmentMono(size: 11))
                        .foregroundStyle(LocalFlowDesign.graphite)
                }
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .font(LocalFlowDesign.generalSans(size: 12, weight: .medium))
                    .disabled(!updater.canCheckForUpdates)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
        .background(LocalFlowDesign.canvas.opacity(0.9))
    }
}

// MARK: - Sidebar row

private struct SidebarRow: View {
    let pane: SettingsPane
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                SidebarSymbol(name: pane.icon, isSelected: isSelected)

                Text(pane.title)
                    .font(LocalFlowDesign.generalSans(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? LocalFlowDesign.ink : LocalFlowDesign.graphite)

                Spacer()
                if #available(macOS 26, *), pane == .meetingNotes {
                    MeetingActivityIndicator(meeting: AppServices.shared.meeting)
                }
            }
            .frame(height: 34)
            .padding(.horizontal, 10)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(LocalFlowDesign.signal.opacity(0.075))
                } else if isHovering {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(LocalFlowDesign.graphite.opacity(0.045))
                }
            }
            .overlay(alignment: .leading) {
                if isSelected {
                    Capsule()
                        .fill(LocalFlowDesign.signal)
                        .frame(width: 3, height: 18)
                        .padding(.leading, 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

@available(macOS 26, *)
private struct MeetingActivityIndicator: View {
    @ObservedObject var meeting: MeetingNotetaker

    var body: some View {
        if case .recording = meeting.phase {
            Circle().fill(LocalFlowDesign.marker).frame(width: 8, height: 8)
                .accessibilityLabel("Recording")
        } else if meeting.phase.isBusy {
            ProgressView().controlSize(.mini).accessibilityLabel("Processing meeting")
        }
    }
}

/// A quiet, consistent symbol container keeps navigation legible without turning the sidebar
/// into a collection of unrelated glyph weights.
private struct SidebarSymbol: View {
    let name: String
    let isSelected: Bool

    var body: some View {
        Image(systemName: name)
            .symbolRenderingMode(.hierarchical)
            .font(.system(size: 14, weight: isSelected ? .semibold : .medium))
            .foregroundStyle(isSelected ? LocalFlowDesign.signal : LocalFlowDesign.graphite.opacity(0.8))
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }
}

// MARK: - Pane enum

enum SettingsPane: String, CaseIterable, Identifiable {
    case dictation
    case meetingNotes
    case insights
    case dictionary
    case general
    case speech
    case smartFormatting
    case commandMode
    case privacyDashboard

    enum Group: String, CaseIterable {
        case activity = "Activity"
        case preferences = "Preferences"
        case privacy = "Privacy"
    }

    var id: String { rawValue }

    var isAvailable: Bool {
        if #available(macOS 26, *) { return true }
        return self != .meetingNotes
    }

    var group: Group {
        switch self {
        case .dictation, .meetingNotes, .insights, .dictionary: .activity
        case .general, .speech, .smartFormatting, .commandMode: .preferences
        case .privacyDashboard: .privacy
        }
    }

    var title: String {
        switch self {
        case .dictation: "History"
        case .meetingNotes: "Meeting Notes"
        case .insights: "Insights"
        case .dictionary: "Dictionary"
        case .general: "General"
        case .speech: "Speech & AI"
        case .smartFormatting: "Tone & Style"
        case .commandMode: "Command Mode"
        case .privacyDashboard: "Privacy & Data"
        }
    }

    var icon: String {
        switch self {
        case .dictation: "clock.arrow.circlepath"
        case .meetingNotes: "note.text"
        case .insights: "chart.xyaxis.line"
        case .dictionary: "character.book.closed"
        case .general: "gearshape"
        case .speech: "waveform"
        case .smartFormatting: "text.badge.checkmark"
        case .commandMode: "command"
        case .privacyDashboard: "hand.raised.fill"
        }
    }
}

// MARK: - Speech & AI pane

/// Dictation source, Smart Polish provider, and every provider's API key in one place.
private struct SpeechSettingsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                LFPaneTitle("Speech & AI", subtitle: "Choose how LocalFlow transcribes and polishes. On-device options need no key.")
                    .padding(.top, 8)

                SourceConfigurationView(inlineKeyEditors: false)

                VStack(alignment: .leading, spacing: 12) {
                    LFSectionHeader("API keys", detail: "Bring your own key for any cloud provider. Keys are stored only in this Mac's Keychain and sent only to that provider.")
                    ForEach(CloudProvider.allCases) { provider in
                        ProviderKeyEditor(provider: provider)
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 16)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(LocalFlowDesign.canvas)
    }
}

// MARK: - Command Mode

private struct CommandModeSettingsView: View {
    @ObservedObject private var settings = LocalFlowSettings.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                LFPaneTitle("Command Mode", subtitle: "Hold your dictation shortcut and say a command on its own.")

                SettingsToggleRow(
                    title: "Voice commands",
                    subtitle: "Turn this off to type commands as ordinary dictation.",
                    isOn: Binding(get: { settings.voiceCommandsEnabled }, set: { settings.voiceCommandsEnabled = $0 })
                )
                .background(LocalFlowDesign.cardBackground(cornerRadius: 14))

                commandGroup("Apps", [
                    ("open [app name]", "Open an app"),
                    ("quit [app name]", "Quit an app"),
                    ("switch to [app name]", "Bring an app to the front")
                ])
                commandGroup("System", [
                    ("mute / unmute", "Mute or restore system audio"),
                    ("sleep display", "Put the display to sleep"),
                    ("lock it", "Lock this Mac")
                ])
                commandGroup("Web", [
                    ("open [URL]", "Open an address in your default browser"),
                    ("open [query] in [site]", "Search directly on a site like YouTube or GitHub"),
                    ("search [query] on [site]", "Search a named platform or domain")
                ])
                commandGroup("Spotify", [
                    ("play [song] on Spotify", "Open Spotify search results for a song"),
                    ("pause / resume Spotify", "Pause or resume playback in the desktop app"),
                    ("next / previous Spotify track", "Skip forward or back in the queue")
                ])
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(LocalFlowDesign.canvas)
    }

    private func commandGroup(_ title: String, _ commands: [(phrase: String, action: String)]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(LocalFlowDesign.generalSans(size: 13, weight: .semibold))
                .foregroundStyle(LocalFlowDesign.graphite)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                ForEach(commands, id: \.phrase) { command in
                    if command.phrase != commands.first?.phrase {
                        Rectangle()
                            .fill(LocalFlowDesign.hairline)
                            .frame(height: 0.5)
                            .padding(.horizontal, 14)
                            .accessibilityHidden(true)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text(command.phrase)
                            .font(LocalFlowDesign.fragmentMono(size: 12))
                            .foregroundStyle(LocalFlowDesign.ink)
                            .frame(width: 236, alignment: .leading)

                        Text(command.action)
                            .font(LocalFlowDesign.generalSans(size: 13))
                            .foregroundStyle(LocalFlowDesign.graphite)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 14)
                    .accessibilityElement(children: .combine)
                }
            }
            .background(LocalFlowDesign.cardBackground(cornerRadius: 12))
        }
    }
}

// MARK: - General settings pane

/// General settings for hotkeys, models, and login behavior.
public struct GeneralSettingsView: View {
    /// The settings view model.
    @ObservedObject public var viewModel: SettingsViewModel
    /// Observed separately because the view model intentionally owns the settings service.
    /// Without this, a UserDefaults write changes the hotkey but leaves the selection card stale.
    @ObservedObject private var observedSettings: LocalFlowSettings
    @EnvironmentObject private var coordinator: DictationCoordinator

    @StateObject private var permissions = PermissionStatus()
    @State private var globeKeyConflict = GlobeKeySetting.conflictsWithFn

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
        _observedSettings = ObservedObject(wrappedValue: viewModel.settings)
    }

    /// The view body.
    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                LFPaneTitle("General", subtitle: "Permissions, shortcuts and startup.")
                    .padding(.top, 8)

                VStack(alignment: .leading, spacing: 12) {
                    LFSectionHeader("Permissions", detail: "Both are granted in System Settings. Status updates here automatically.")
                    PermissionRow(permission: .microphone, granted: permissions.microphone) {
                        Task { await permissions.requestMicrophone(using: coordinator) }
                    }
                    PermissionRow(permission: .accessibility, granted: permissions.accessibility) {
                        permissions.requestAccessibility()
                    }
                }

                // Hotkey — custom card selector (not stock Picker)
                VStack(alignment: .leading, spacing: 12) {
                    LFSectionHeader("Dictation hotkey", detail: "Hold the key and speak; release to insert.")

                    HStack(spacing: 12) {
                        HotkeyOptionCard(
                            title: "Right Option",
                            subtitle: "Hold ⌥ and speak",
                            isSelected: !viewModel.settings.useFnAsAlternateHotkey
                        ) {
                            viewModel.settings.selectDictationHotkey(.rightOption)
                        }
                        HotkeyOptionCard(
                            title: "Fn",
                            subtitle: "Hold Fn and speak",
                            isSelected: viewModel.settings.useFnAsAlternateHotkey
                        ) {
                            viewModel.settings.selectDictationHotkey(.functionKey)
                        }
                    }

                    Text("Double-tap your selected key for hands-free dictation.")
                        .font(LocalFlowDesign.generalSans(size: 12))
                        .foregroundStyle(LocalFlowDesign.graphite)

                    if viewModel.settings.useFnAsAlternateHotkey && globeKeyConflict {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("macOS also uses Fn to open Emoji & Symbols. Set \u{201C}Press 🌐 key to\u{201D} to Do Nothing so only LocalFlow responds.")
                                .font(LocalFlowDesign.generalSans(size: 12))
                                .foregroundStyle(LocalFlowDesign.graphite)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Turn off") {
                                GlobeKeySetting.setDoNothing()
                                globeKeyConflict = GlobeKeySetting.conflictsWithFn
                            }
                            Button("Keyboard Settings") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                            }
                        }
                        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
                            globeKeyConflict = GlobeKeySetting.conflictsWithFn
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    LFSectionHeader("Startup")
                    SettingsToggleRow(
                        title: "Launch at login",
                        subtitle: "Start LocalFlow when you sign in to this Mac.",
                        isOn: Binding(
                            get: { viewModel.settings.launchAtLogin },
                            set: {
                                viewModel.settings.launchAtLogin = $0
                                LaunchAtLoginController.setEnabled($0)
                            }
                        )
                    )
                    .background(LocalFlowDesign.cardBackground(cornerRadius: 16))
                }

                Spacer(minLength: 24)
            }
            .padding(.horizontal, 28)
            .padding(.top, 16)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(LocalFlowDesign.canvas)
        .onAppear {
            viewModel.activeEngineName = coordinator.activeEngineName
        }
        .onReceive(NotificationCenter.default.publisher(for: .localFlowEngineDidChange)) { note in
            if let name = note.object as? String {
                viewModel.activeEngineName = name
            }
        }
    }

}

struct HotkeyOptionCard: View {
    let title: String
    let subtitle: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(title)
                        .font(LocalFlowDesign.generalSans(size: 14, weight: .medium))
                        .foregroundStyle(LocalFlowDesign.ink)
                    Spacer()
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? LocalFlowDesign.signal : LocalFlowDesign.graphite.opacity(0.4))
                }
                Text(subtitle)
                    .font(LocalFlowDesign.fragmentMono(size: 11))
                    .foregroundStyle(LocalFlowDesign.graphite)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LocalFlowDesign.card)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(
                                isSelected ? LocalFlowDesign.signal : LocalFlowDesign.hairline,
                                lineWidth: isSelected ? 1.5 : 1
                            )
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct SettingsToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(LocalFlowDesign.generalSans(size: 14, weight: .medium))
                    .foregroundStyle(LocalFlowDesign.ink)
                Text(subtitle)
                    .font(LocalFlowDesign.generalSans(size: 12))
                    .foregroundStyle(LocalFlowDesign.graphite)
            }
            Spacer()
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(LocalFlowDesign.signal)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}

private struct SettingsSubToggleRow: View {
    let title: String
    @Binding var isOn: Bool
    let isEnabled: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Text(title)
                .font(LocalFlowDesign.generalSans(size: 13, weight: .regular))
                .foregroundStyle(isEnabled ? LocalFlowDesign.ink : LocalFlowDesign.graphite)
            Spacer()
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(LocalFlowDesign.signal)
                .disabled(!isEnabled)
        }
        .padding(.leading, 32)
        .padding(.trailing, 16)
        .padding(.vertical, 12)
        .opacity(isEnabled ? 1.0 : 0.45)
    }
}

// MARK: - Formatting settings pane

/// Formatting override settings.
public struct FormattingSettingsView: View {
    /// The shared settings store.
    @ObservedObject public var settings: LocalFlowSettings
    @State private var availabilityRevision = 0

    /// Creates a formatting settings view.
    public init(settings: LocalFlowSettings) {
        self.settings = settings
    }

    /// The view body.
    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                LFPaneTitle("Tone & Style", subtitle: "How your words are cleaned up, formatted and polished before they're inserted.")
                    .padding(.top, 8)

                // Smart Formatting & Autocorrect section
                VStack(alignment: .leading, spacing: 12) {
                    Text("Smart Formatting & Spelling")
                        .font(LocalFlowDesign.instrumentSerif(size: 18))
                        .foregroundStyle(LocalFlowDesign.ink)

                    VStack(spacing: 0) {
                        SettingsToggleRow(
                            title: "Format text automatically",
                            subtitle: "Applies smart capitalization, punctuation, and app-specific structure.",
                            isOn: Binding(
                                get: { settings.smartFormattingEnabled },
                                set: { settings.smartFormattingEnabled = $0 }
                            )
                        )

                        Divider().background(LocalFlowDesign.hairline)

                        SettingsSubToggleRow(
                            title: "Fix spelling & common typos (NSSpellChecker)",
                            isOn: Binding(
                                get: { settings.smartFormattingAutocorrect },
                                set: { settings.smartFormattingAutocorrect = $0 }
                            ),
                            isEnabled: settings.smartFormattingEnabled
                        )

                        Divider().background(LocalFlowDesign.hairline)

                        SettingsSubToggleRow(
                            title: "Smart typography (curly quotes, em-dashes, clean spacing)",
                            isOn: Binding(
                                get: { settings.smartFormattingSmartPunctuation },
                                set: { settings.smartFormattingSmartPunctuation = $0 }
                            ),
                            isEnabled: settings.smartFormattingEnabled
                        )
                    }
                    .background(LocalFlowDesign.cardBackground(cornerRadius: 16))

                    Text("Local spelling and typography cleanup respects your vocabulary and preserves technical literals. Gmail separates spoken greetings and closings, and Slack uses light chat punctuation when LocalFlow can identify the destination.")
                        .font(LocalFlowDesign.generalSans(size: 12))
                        .foregroundStyle(LocalFlowDesign.graphite)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Smart Polish (Option + 1) section
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Text("Smart Polish")
                            .font(LocalFlowDesign.instrumentSerif(size: 18))
                            .foregroundStyle(LocalFlowDesign.ink)

                        Text("⌥1")
                            .font(LocalFlowDesign.fragmentMono(size: 11))
                            .fontWeight(.bold)
                            .foregroundStyle(LocalFlowDesign.signal)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(LocalFlowDesign.signal.opacity(0.12))
                            )
                    }

                    VStack(spacing: 0) {
                        SettingsToggleRow(
                            title: "Enable Option + 1 Polish Shortcut",
                            subtitle: "Select text in any app and press ⌥1 to rewrite it in place.",
                            isOn: Binding(
                                get: { settings.smartPolishShortcutEnabled },
                                set: { settings.smartPolishShortcutEnabled = $0 }
                            )
                        )

                        Divider().background(LocalFlowDesign.hairline)

                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Default tone")
                                    .font(LocalFlowDesign.generalSans(size: 13, weight: .medium))
                                Text("Used whenever you press ⌥1.")
                                    .font(LocalFlowDesign.generalSans(size: 12))
                                    .foregroundStyle(LocalFlowDesign.graphite)
                            }
                            Spacer()
                            Picker("Default tone", selection: Binding(get: { PolishTone(rawValue: settings.smartPolishTone) ?? .natural }, set: { settings.smartPolishTone = $0.rawValue })) {
                                ForEach(PolishTone.allCases) { tone in Text(tone.displayName).tag(tone) }
                            }
                            .labelsHidden()
                            .frame(width: 140)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                    }
                    .background(LocalFlowDesign.cardBackground(cornerRadius: 16))

                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(settings.polishProvider.map { "Smart Polish: \($0.displayName)" } ?? "Apple on-device model status")
                                .font(LocalFlowDesign.generalSans(size: 13, weight: .medium))
                            Text(settings.polishProvider == nil ? LocalWritingAssistant.availabilityDescription : "Change the provider in Speech & AI.")
                                .id(availabilityRevision)
                                .font(LocalFlowDesign.generalSans(size: 12))
                                .foregroundStyle(LocalFlowDesign.graphite)
                            if settings.polishProvider == nil && LocalWritingAssistant.isAvailable {
                                Text("Runs privately on this Mac. No API key or usage fee.")
                                    .font(LocalFlowDesign.generalSans(size: 12))
                                    .foregroundStyle(LocalFlowDesign.graphite)
                            }
                        }
                        Spacer()
                        Button("Refresh") { availabilityRevision += 1 }
                            .buttonStyle(.plain)
                            .foregroundStyle(LocalFlowDesign.signal)
                    }
                    .onAppear { availabilityRevision += 1 }
                    .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)) { _ in
                        availabilityRevision += 1
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Text("Prompt Engineer")
                            .font(LocalFlowDesign.instrumentSerif(size: 18))
                            .foregroundStyle(LocalFlowDesign.ink)
                        Text("⌥2")
                            .font(LocalFlowDesign.fragmentMono(size: 11))
                            .fontWeight(.bold)
                            .foregroundStyle(LocalFlowDesign.signal)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(LocalFlowDesign.signal.opacity(0.12)))
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Build a structured prompt from selected text")
                            .font(LocalFlowDesign.generalSans(size: 13, weight: .medium))
                        Text("Select rough text in any app and press ⌥2. LocalFlow privately turns it into a grounded role, objective, context, requirements, constraints, and expected result, then replaces the selection in place.")
                            .font(LocalFlowDesign.generalSans(size: 12))
                            .foregroundStyle(LocalFlowDesign.graphite)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LocalFlowDesign.cardBackground(cornerRadius: 16))
                }

                // Speech Cleanup section
                VStack(alignment: .leading, spacing: 12) {
                    Text("Speech Cleanup")
                        .font(LocalFlowDesign.instrumentSerif(size: 18))
                        .foregroundStyle(LocalFlowDesign.ink)

                    VStack(spacing: 0) {
                        SettingsToggleRow(
                            title: "Clean speech before inserting",
                            subtitle: "Deterministic cleanup for raw transcribed speech.",
                            isOn: Binding(
                                get: { settings.cleanSpeechEnabled },
                                set: { settings.cleanSpeechEnabled = $0 }
                            )
                        )

                        Divider().background(LocalFlowDesign.hairline)

                        SettingsSubToggleRow(
                            title: "Remove filler words (um, uh, etc.)",
                            isOn: Binding(
                                get: { settings.removeFillerWords },
                                set: { settings.removeFillerWords = $0 }
                            ),
                            isEnabled: settings.cleanSpeechEnabled
                        )

                        Divider().background(LocalFlowDesign.hairline)

                        SettingsSubToggleRow(
                            title: "Collapse repeated words",
                            isOn: Binding(
                                get: { settings.collapseRepeatedWords },
                                set: { settings.collapseRepeatedWords = $0 }
                            ),
                            isEnabled: settings.cleanSpeechEnabled
                        )

                        Divider().background(LocalFlowDesign.hairline)

                        SettingsSubToggleRow(
                            title: "Handle self-corrections (\"no wait\", \"scratch that\")",
                            isOn: Binding(
                                get: { settings.handleSelfCorrections },
                                set: { settings.handleSelfCorrections = $0 }
                            ),
                            isEnabled: settings.cleanSpeechEnabled
                        )
                    }
                    .background(LocalFlowDesign.cardBackground(cornerRadius: 16))

                    Text("Runs deterministic, rule-based cleanup on transcribed text. Does not use an AI model or change the meaning of your words.")
                        .font(LocalFlowDesign.generalSans(size: 12))
                        .foregroundStyle(LocalFlowDesign.graphite)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 16)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(LocalFlowDesign.canvas)
    }
}

// MARK: - Privacy settings pane

/// Privacy dashboard and credits.
public struct PrivacySettingsView: View {
    /// The privacy dashboard model.
    @ObservedObject public var model: PrivacyDashboardModel
    /// The name of the engine currently in use.
    public var activeEngineName: String

    /// The view body.
    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LFPaneTitle("Privacy & Data", subtitle: "What runs on this Mac, what goes to your providers, and a switch to block the network.")
                .padding(.top, 24)
                .padding(.horizontal, 28)
                .padding(.bottom, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 10) {
                        Image(systemName: "cpu")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(LocalFlowDesign.signal)
                        Text("Currently using:")
                            .font(LocalFlowDesign.generalSans(size: 13))
                            .foregroundStyle(LocalFlowDesign.graphite)
                        Text(activeEngineName)
                            .font(LocalFlowDesign.fragmentMono(size: 13))
                            .foregroundStyle(LocalFlowDesign.ink)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LocalFlowDesign.cardBackground(cornerRadius: 16))

                    if activeEngineName.contains("Apple Speech") {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 13))
                                .foregroundStyle(LocalFlowDesign.signal)
                                .padding(.top, 1)
                            Text("Apple's on-device speech model is downloaded and managed by macOS itself, not by LocalFlow directly. Apple Speech processes your audio on this Mac.")
                                .font(LocalFlowDesign.generalSans(size: 12))
                                .foregroundStyle(LocalFlowDesign.graphite)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(16)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(LocalFlowDesign.signal.opacity(0.07))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .strokeBorder(LocalFlowDesign.signal.opacity(0.2), lineWidth: 1)
                                )
                        )
                    }

                    HStack(spacing: 10) {
                        Image(systemName: "network.slash")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(LocalFlowDesign.signal)
                        Text("Network requests this session:")
                            .font(LocalFlowDesign.generalSans(size: 13))
                            .foregroundStyle(LocalFlowDesign.graphite)
                        Text("\(model.networkRequestCount)")
                            .font(LocalFlowDesign.fragmentMono(size: 13))
                            .foregroundStyle(LocalFlowDesign.ink)
                    }
                    .padding(16)
                    .background(LocalFlowDesign.cardBackground(cornerRadius: 16))

                    Text("Cloud dictation sends recordings to your chosen provider. Cloud Smart Polish sends only your selected text. On-device modes keep that content on this Mac. Provider usage fees and retention policies apply.")
                        .font(LocalFlowDesign.generalSans(size: 12))
                        .foregroundStyle(LocalFlowDesign.graphite)
                    Toggle("Block cloud requests (and model downloads once models are available)", isOn: $model.hardBlockNetwork)
                        .font(LocalFlowDesign.generalSans(size: 13))
                        .toggleStyle(.switch)
                        .tint(LocalFlowDesign.signal)

                    Divider()
                        .background(LocalFlowDesign.hairline)

                    HStack(spacing: 9) {
                        LocalFlowDesign.logomark(size: CGSize(width: 20, height: 13), color: LocalFlowDesign.signal)
                        Text("About & Credits")
                            .font(LocalFlowDesign.instrumentSerif(size: 18))
                            .foregroundStyle(LocalFlowDesign.ink)
                    }

                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(LocalFlowDesign.graphite)
                        Text(model.buildIdentifier)
                            .font(LocalFlowDesign.fragmentMono(size: 11))
                            .foregroundStyle(LocalFlowDesign.graphite)
                            .textSelection(.enabled)
                    }

                    HStack(spacing: 18) {
                        Link(destination: URL(string: "https://github.com/AnuragTummapudi/Localflow")!) {
                            Label("Source code", systemImage: "arrow.up.right.square")
                        }
                        Link(destination: URL(string: "https://github.com/AnuragTummapudi/Localflow/issues")!) {
                            Label("Report an issue", systemImage: "exclamationmark.bubble")
                        }
                    }
                    .font(LocalFlowDesign.generalSans(size: 12, weight: .medium))
                    .foregroundStyle(LocalFlowDesign.signal)

                    ForEach(model.credits, id: \.self) { credit in
                        Text(credit)
                            .font(LocalFlowDesign.generalSans(size: 12))
                            .foregroundStyle(LocalFlowDesign.graphite)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 28)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(LocalFlowDesign.canvas)
        .onAppear { model.refresh() }
    }
}
