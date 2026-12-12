import AppKit
import AVFoundation
import SwiftUI
import Combine
import Shared
import ModelManager
import Engines
import TextInjection
import HotkeyManager

/// First-run setup: welcome, permissions, processing choice, provider/model setup, and a "you're ready" card.
public struct OnboardingView: View {
    @EnvironmentObject private var coordinator: DictationCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step: Step = LocalFlowSettings.shared.didPlayLaunchAnimation ? .welcome : .logo
    @State private var forward = true
    @State private var chosenSource = LocalFlowSettings.shared.dictationSource
    @State private var chosenHotkey: HotkeyDescriptor?
    @StateObject private var permissions = PermissionStatus()

    public init() {}

    public var body: some View {
        ZStack {
            LocalFlowDesign.canvas.ignoresSafeArea()
            if step == .logo {
                LaunchLogoView { go(.welcome) }
                    .transition(.opacity)
            } else {
                VStack(spacing: 0) {
                    header
                    ZStack {
                        content
                            .id(step)
                            .transition(stepTransition)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    footer
                }
                .transition(.opacity)
            }
        }
        .frame(width: LocalFlowDesign.onboardingSize.width, height: LocalFlowDesign.onboardingSize.height)
        .foregroundStyle(LocalFlowDesign.ink)
        .preferredColorScheme(.light)
    }

    // MARK: Chrome

    private var header: some View {
        HStack(spacing: 9) {
            LocalFlowDesign.logomark(size: CGSize(width: 22, height: 14), color: LocalFlowDesign.signal)
            Text("LocalFlow").font(LocalFlowDesign.generalSans(size: 14, weight: .semibold))
            Spacer()
            if let index = step.progressIndex {
                Text("Step \(index + 1) of \(Step.progressCount)")
                    .font(LocalFlowDesign.generalSans(size: 12))
                    .foregroundStyle(LocalFlowDesign.graphite)
                HStack(spacing: 5) {
                    ForEach(0..<Step.progressCount, id: \.self) { dot in
                        Capsule()
                            .fill(dot <= index ? LocalFlowDesign.signal : LocalFlowDesign.graphite.opacity(0.2))
                            .frame(width: dot == index ? 18 : 6, height: 6)
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .animation(.easeInOut(duration: 0.25), value: step)
    }

    @ViewBuilder private var footer: some View {
        if step != .done {
            HStack {
                if let back = step.back {
                    Button { go(back) } label: { Label("Back", systemImage: "chevron.left") }
                        .buttonStyle(.plain)
                        .foregroundStyle(LocalFlowDesign.graphite)
                        .keyboardShortcut(.cancelAction)
                }
                Spacer()
                switch step {
                case .welcome:
                    LFPrimaryButton("Get started") { go(.permissions) }
                        .keyboardShortcut(.defaultAction)
                case .permissions:
                    if !permissions.allGranted {
                        Text("You can grant these later in Settings.")
                            .font(LocalFlowDesign.generalSans(size: 12))
                            .foregroundStyle(LocalFlowDesign.graphite)
                    }
                    LFPrimaryButton(permissions.allGranted ? "Continue" : "Skip for now") { go(.shortcut) }
                        .keyboardShortcut(.defaultAction)
                case .shortcut:
                    LFPrimaryButton("Continue", enabled: chosenHotkey != nil) {
                        guard let chosenHotkey else { return }
                        LocalFlowSettings.shared.selectDictationHotkey(chosenHotkey)
                        go(.source)
                    }
                    .keyboardShortcut(.defaultAction)
                case .source:
                    LFPrimaryButton("Continue") { go(.setup) }
                        .keyboardShortcut(.defaultAction)
                default:
                    EmptyView()
                }
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 16)
            .overlay(alignment: .top) { Divider().background(LocalFlowDesign.hairline) }
        }
    }

    private var stepTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        // The old page fades out quickly and the new one slides in just after, so the two never read on top of each other.
        return .asymmetric(
            insertion: .offset(x: forward ? 36 : -36).combined(with: .opacity)
                .animation(.spring(response: 0.42, dampingFraction: 0.9).delay(0.1)),
            removal: .offset(x: forward ? -16 : 16).combined(with: .opacity)
                .animation(.easeOut(duration: 0.12))
        )
    }

    private func go(_ next: Step) {
        forward = next.rawValue > step.rawValue
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.9)) {
            step = next
        }
    }

    // MARK: Steps

    @ViewBuilder private var content: some View {
        switch step {
        case .logo:
            EmptyView()
        case .welcome:
            welcome
        case .permissions:
            stepPage(title: "Two quick permissions",
                     subtitle: "LocalFlow listens only while you hold the hotkey, then types where your cursor is.") {
                VStack(spacing: 12) {
                    PermissionRow(permission: .microphone, granted: permissions.microphone) {
                        Task { await permissions.requestMicrophone(using: coordinator) }
                    }
                    PermissionRow(permission: .accessibility, granted: permissions.accessibility) {
                        permissions.requestAccessibility()
                    }
                }
            }
        case .shortcut:
            stepPage(title: "Choose your dictation shortcut",
                     subtitle: "Hold the key to talk, then release to insert. Double-tap it for hands-free dictation.") {
                HStack(spacing: 12) {
                    HotkeyOptionCard(title: "Right Option", subtitle: "Hold ⌥ and speak", isSelected: chosenHotkey == .rightOption) {
                        chosenHotkey = .rightOption
                    }
                    HotkeyOptionCard(title: "Fn", subtitle: "Hold Fn and speak", isSelected: chosenHotkey == .functionKey) {
                        chosenHotkey = .functionKey
                    }
                }
                if chosenHotkey == .functionKey && GlobeKeySetting.conflictsWithFn {
                    Text("If Fn opens Emoji & Symbols, set “Press 🌐 key to” to “Do Nothing” in macOS Keyboard Settings.")
                        .font(LocalFlowDesign.generalSans(size: 12))
                        .foregroundStyle(LocalFlowDesign.graphite)
                }
            }
        case .source:
            stepPage(title: "Your voice. Your choice.",
                     subtitle: "Choose where LocalFlow turns speech into text. You can change this anytime in Settings.") {
                VStack(spacing: 10) {
                    ForEach(DictationSource.allCases) { source in
                        sourceOption(source)
                    }
                }
            }
        case .setup:
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    titleBlock(title: chosenSource == .cloud ? "Connect your provider" : "Make LocalFlow yours",
                               subtitle: chosenSource == .cloud
                               ? "Pick a provider, paste its API key, and you're done. Keys never leave this Mac's Keychain."
                               : "Confirm your setup. Smart Polish is optional and can stay on-device.")
                    SourceConfigurationView(onboarding: true, initialSource: chosenSource) {
                        LocalFlowSettings.shared.didCompleteOnboarding = true
                        go(.done)
                    }
                }
                .padding(.horizontal, 40)
                .padding(.vertical, 20)
            }
        case .done:
            done
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 26) {
            Spacer(minLength: 0)
            LocalFlowDesign.logomark(size: CGSize(width: 64, height: 42), color: LocalFlowDesign.signal)
            titleBlock(title: "Set up LocalFlow in about 3 minutes",
                       subtitle: "Hold a key, speak, and your words appear in any app — cleaned up and ready to send.")
            VStack(alignment: .leading, spacing: 14) {
                highlight("lock.shield", "Private by default", "Use Apple Speech or a local model and audio never leaves this Mac.")
                highlight("keyboard", "Works in every app", "Mail, Slack, Notes, your editor — wherever the cursor is.")
                highlight("key", "No account needed", "Bring your own key for Groq, OpenAI, Gemini, Claude or Sarvam if you want the cloud.")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var done: some View {
        let hotkey = LocalFlowSettings.shared.activeHotkey.displayName
        return VStack(spacing: 22) {
            Spacer(minLength: 0)
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(LocalFlowDesign.success)
                .symbolEffect(.bounce, value: step)
            VStack(spacing: 8) {
                Text("You're all set").font(LocalFlowDesign.instrumentSerif(size: 32))
                Text("LocalFlow lives in your menu bar. Try it now in any text field.")
                    .font(LocalFlowDesign.generalSans(size: 14))
                    .foregroundStyle(LocalFlowDesign.graphite)
            }
            VStack(alignment: .leading, spacing: 12) {
                shortcutRow(hotkey, "Hold and speak, release to insert")
                shortcutRow("\(hotkey) ×2", "Double-tap for hands-free dictation")
                shortcutRow("⌥1", "Polish the text you've selected")
            }
            .padding(18)
            .background(LocalFlowDesign.cardBackground(cornerRadius: 16))
            Text("Change shortcuts and providers anytime in Settings (⌘,).")
                .font(LocalFlowDesign.generalSans(size: 12))
                .foregroundStyle(LocalFlowDesign.graphite)
            LFPrimaryButton("Start dictating") { NSApp.keyWindow?.close() }
                .keyboardShortcut(.defaultAction)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 40)
    }

    // MARK: Pieces

    private func stepPage<Body: View>(title: String, subtitle: String, @ViewBuilder body: () -> Body) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            titleBlock(title: title, subtitle: subtitle)
            body()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 40)
        .padding(.top, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func titleBlock(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(LocalFlowDesign.instrumentSerif(size: 30))
            Text(subtitle)
                .font(LocalFlowDesign.generalSans(size: 14))
                .foregroundStyle(LocalFlowDesign.graphite)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func highlight(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(LocalFlowDesign.signal)
                .frame(width: 34, height: 34)
                .background(Circle().fill(LocalFlowDesign.signal.opacity(0.09)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(LocalFlowDesign.generalSans(size: 14, weight: .medium))
                Text(detail)
                    .font(LocalFlowDesign.generalSans(size: 12))
                    .foregroundStyle(LocalFlowDesign.graphite)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func shortcutRow(_ keys: String, _ action: String) -> some View {
        HStack(spacing: 14) {
            Text(keys)
                .font(LocalFlowDesign.fragmentMono(size: 12))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(width: 170, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(LocalFlowDesign.signal.opacity(0.08)))
            Text(action).font(LocalFlowDesign.generalSans(size: 13))
        }
    }

    private func sourceOption(_ source: DictationSource) -> some View {
        let available = source != .apple || appleSpeechEngineIsAvailable()
        let selected = chosenSource == source
        return Button {
            chosenSource = source
        } label: {
            HStack(spacing: 14) {
                Image(systemName: source.symbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(LocalFlowDesign.signal)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(LocalFlowDesign.signal.opacity(0.09)))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(source.displayName).font(LocalFlowDesign.generalSans(size: 14, weight: .medium))
                        if source == .apple && available {
                            Text("Recommended")
                                .font(LocalFlowDesign.generalSans(size: 10, weight: .medium))
                                .foregroundStyle(LocalFlowDesign.signal)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(LocalFlowDesign.signal.opacity(0.1)))
                        }
                    }
                    Text(available ? source.pitch : "Requires macOS 26.")
                        .font(LocalFlowDesign.generalSans(size: 12))
                        .foregroundStyle(LocalFlowDesign.graphite)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(selected ? LocalFlowDesign.signal : LocalFlowDesign.graphite.opacity(0.35))
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(selected ? LocalFlowDesign.signal.opacity(0.05) : LocalFlowDesign.card)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(selected ? LocalFlowDesign.signal : LocalFlowDesign.hairline, lineWidth: selected ? 1.5 : 1))
            )
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.15), value: selected)
        }
        .buttonStyle(.plain)
        .disabled(!available)
        .opacity(available ? 1 : 0.5)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private enum Step: Int {
        case logo, welcome, permissions, shortcut, source, setup, done

        static let progressCount = 5

        /// Position in the dots; nil for the splash and the finish card.
        var progressIndex: Int? {
            switch self {
            case .welcome: 0
            case .permissions: 1
            case .shortcut: 2
            case .source: 3
            case .setup: 4
            case .logo, .done: nil
            }
        }

        var back: Step? {
            switch self {
            case .permissions: .welcome
            case .shortcut: .permissions
            case .source: .shortcut
            case .setup: .source
            default: nil
            }
        }
    }
}

// MARK: - Permissions

/// Live microphone / Accessibility status; both are granted outside the app, so it re-checks every second.
@MainActor
final class PermissionStatus: ObservableObject {
    @Published private(set) var microphone = false
    @Published private(set) var accessibility = false
    private var timer: AnyCancellable?

    var allGranted: Bool { microphone && accessibility }

    init() {
        refresh()
        timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let ax = TextInjection().isAccessibilityTrusted(prompt: false)
        if mic != microphone { microphone = mic }
        if ax != accessibility { accessibility = ax }
    }

    func requestMicrophone(using coordinator: DictationCoordinator) async {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await coordinator.requestMicrophonePermission()
        } else {
            // Once denied, macOS never re-prompts; the switch lives in System Settings.
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
        }
        refresh()
    }

    func requestAccessibility() {
        _ = TextInjection().isAccessibilityTrusted(prompt: true)
        TextInjection().openAccessibilitySettings()
    }
}

enum AppPermission {
    case microphone, accessibility

    var symbol: String { self == .microphone ? "mic.fill" : "accessibility" }
    var title: String { self == .microphone ? "Microphone" : "Accessibility" }
    var detail: String {
        self == .microphone
            ? "Hears you only while the hotkey is held or hands-free is on."
            : "Lets LocalFlow type the transcript into the app you're using."
    }
    var actionTitle: String { self == .microphone ? "Allow" : "Open Settings" }
}

/// One permission with a short explanation, live status, and the button that grants it.
struct PermissionRow: View {
    let permission: AppPermission
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: permission.symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(granted ? LocalFlowDesign.success : LocalFlowDesign.signal)
                .frame(width: 38, height: 38)
                .background(Circle().fill((granted ? LocalFlowDesign.success : LocalFlowDesign.signal).opacity(0.1)))
            VStack(alignment: .leading, spacing: 3) {
                Text(permission.title).font(LocalFlowDesign.generalSans(size: 14, weight: .medium))
                Text(permission.detail)
                    .font(LocalFlowDesign.generalSans(size: 12))
                    .foregroundStyle(LocalFlowDesign.graphite)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if granted {
                LFStatusBadge("Allowed", ok: true)
            } else {
                Button(permission.actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .tint(LocalFlowDesign.signal)
                    .controlSize(.regular)
            }
        }
        .padding(16)
        .background(LocalFlowDesign.cardBackground(cornerRadius: 14))
        .animation(.easeOut(duration: 0.2), value: granted)
    }
}
