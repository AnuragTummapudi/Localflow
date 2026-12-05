import AppKit
import SwiftUI
import Shared
import ModelManager
import Engines

/// Shared by first-run setup and Settings → Speech & AI so both paths configure the same pipeline.
struct SourceConfigurationView: View {
    @EnvironmentObject private var coordinator: DictationCoordinator
    @ObservedObject private var settings = LocalFlowSettings.shared
    @ObservedObject private var manager = ModelManager.shared
    @ObservedObject private var keys = ProviderKeyStatus.shared
    @State private var source = LocalFlowSettings.shared.dictationSource
    @State private var tier = LocalFlowSettings.shared.modelOverride ?? .automatic
    @State private var speechProvider = LocalFlowSettings.shared.transcriptionProvider
    @State private var polishProvider = LocalFlowSettings.shared.polishProvider
    @State private var speechModelID = LocalFlowSettings.shared.speechModel(for: LocalFlowSettings.shared.transcriptionProvider)
    @State private var polishModelID = LocalFlowSettings.shared.polishProvider.map { LocalFlowSettings.shared.polishModel(for: $0) } ?? ""
    @State private var cloudConsent = false
    @State private var working = false
    @State private var applyTask: Task<Void, Never>?
    @State private var message: String?
    @State private var failed = false
    var onboarding = false
    /// Settings lists every provider's key in its own section, so the inline editors are only for setup.
    var inlineKeyEditors = true
    var onComplete: (() -> Void)?

    init(onboarding: Bool = false, initialSource: DictationSource? = nil, inlineKeyEditors: Bool = true, onComplete: (() -> Void)? = nil) {
        self.onboarding = onboarding
        self.inlineKeyEditors = inlineKeyEditors
        self.onComplete = onComplete
        _source = State(initialValue: initialSource ?? LocalFlowSettings.shared.dictationSource)
    }

    private var usesCloud: Bool { source == .cloud || polishProvider != nil }
    private var busy: Bool { working || !coordinator.canConfigureEngine }
    private var requiredProviders: [CloudProvider] {
        CloudProvider.allCases.filter { (source == .cloud && $0 == speechProvider) || $0 == polishProvider }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
          VStack(alignment: .leading, spacing: 22) {
            if !onboarding {
                HStack(spacing: 8) {
                    Image(systemName: "waveform").foregroundStyle(LocalFlowDesign.signal)
                    Text("Active now: \(coordinator.activeEngineName)")
                        .font(LocalFlowDesign.generalSans(size: 12, weight: .medium))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Capsule().fill(LocalFlowDesign.signal.opacity(0.08)))
            }

            VStack(alignment: .leading, spacing: 12) {
                LFSectionHeader("Dictation", detail: "Where your voice is turned into text.")
                if !onboarding {
                    HStack(spacing: 10) {
                        ForEach(DictationSource.allCases) { item in
                            SourceChip(source: item, isSelected: source == item) { source = item }
                                .disabled(item == .apple && !appleSpeechEngineIsAvailable())
                        }
                    }
                }
                sourceDetail
            }

            VStack(alignment: .leading, spacing: 12) {
                LFSectionHeader("Smart Polish", detail: "Select text in any app and press ⌥1 to rewrite it. Optional — dictation works without it.")
                FlowChips {
                    ProviderChip(title: "Apple Intelligence", logo: nil, isSelected: polishProvider == nil, needsKey: false) { polishProvider = nil }
                    ForEach(CloudProvider.allCases) { provider in
                        ProviderChip(title: provider.displayName, logo: provider, isSelected: polishProvider == provider,
                                     needsKey: !keys.saved.contains(provider)) { polishProvider = provider }
                    }
                }
                helper(polishProvider.map { "Only the text you select for ⌥1 is sent to \($0.displayName)." }
                       ?? "Runs on-device with Apple Intelligence on supported Macs. No key, no fee.")
                if let polishProvider {
                    advancedModelField(value: $polishModelID, placeholder: polishProvider.polishModel,
                                       label: "\(polishProvider.displayName) Smart Polish model ID")
                }
            }

            if inlineKeyEditors && !requiredProviders.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    LFSectionHeader("API key", detail: "Paste a key from the provider's console. It's stored only in this Mac's Keychain.")
                    ForEach(requiredProviders) { provider in
                        ProviderKeyEditor(provider: provider).id(provider)
                    }
                }
            }

            if usesCloud {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Allow the selected audio / text to be sent to these providers", isOn: $cloudConsent)
                        .toggleStyle(.checkbox)
                    helper("Internet required. Your provider's usage charges and data policies apply.")
                    if settings.hardBlockNetworkAfterModelsDownloaded {
                        Text("Cloud requests are blocked. Turn off the network block in Privacy & Data, or choose on-device options.")
                            .font(LocalFlowDesign.generalSans(size: 12))
                            .foregroundStyle(LocalFlowDesign.marker)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LocalFlowDesign.cardBackground(cornerRadius: 14))
            }
          }
          .disabled(working)

            if working {
                HStack {
                    if let fraction = manager.progress?.fractionCompleted {
                        ProgressView(manager.progress?.stage ?? "Preparing…", value: fraction)
                    } else {
                        ProgressView(manager.progress?.stage ?? "Preparing your selection…").controlSize(.small)
                    }
                    Button("Cancel") { applyTask?.cancel() }
                }
                .transition(.opacity)
            }
            if let message {
                Label(message, systemImage: failed ? "exclamationmark.triangle" : "checkmark.circle")
                    .foregroundStyle(failed ? LocalFlowDesign.marker : LocalFlowDesign.success)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
            LFPrimaryButton(onboarding ? "Finish setup" : "Apply & prepare",
                            enabled: !(busy || (usesCloud && (!cloudConsent || settings.hardBlockNetworkAfterModelsDownloaded)) || (source == .apple && !appleSpeechEngineIsAvailable()))) {
                applyTask = Task { await apply() }
            }
        }
        .font(LocalFlowDesign.generalSans(size: 13))
        .foregroundStyle(LocalFlowDesign.ink)
        .animation(.easeOut(duration: 0.2), value: source)
        .animation(.easeOut(duration: 0.2), value: polishProvider)
        .animation(.easeOut(duration: 0.2), value: working)
        .onChange(of: source) { _, _ in message = nil; cloudConsent = false }
        .onChange(of: speechProvider) { _, provider in
            message = nil; cloudConsent = false; speechModelID = settings.speechModel(for: provider)
        }
        .onChange(of: polishProvider) { _, provider in
            message = nil; cloudConsent = false; polishModelID = provider.map { settings.polishModel(for: $0) } ?? ""
        }
    }

    @ViewBuilder private var sourceDetail: some View {
        switch source {
        case .apple:
            helper(appleSpeechEngineIsAvailable()
                   ? "Built into macOS. Audio stays on this Mac. Apple may download language assets once. No key, no fee."
                   : "Apple Speech requires macOS 26. On this Mac, choose a local model or your API key.")
        case .local:
            HStack {
                Text("Model")
                Picker("Speech model", selection: $tier) {
                    Text("Recommended for this Mac").tag(ModelTier.automatic)
                    if manager.isAppleSilicon { Text("Parakeet TDT").tag(ModelTier.parakeetTDT) }
                    Text("Whisper Large v3 Turbo").tag(ModelTier.whisperLargeV3Turbo)
                }
                .labelsHidden()
                .frame(maxWidth: 260)
            }
            helper("Downloads a model once, then transcribes on this Mac. No key or usage fee. Parakeet requires Apple Silicon.")
        case .cloud:
            FlowChips {
                ForEach(CloudProvider.transcriptionProviders) { provider in
                    ProviderChip(title: provider.displayName, logo: provider, isSelected: speechProvider == provider,
                                 needsKey: !keys.saved.contains(provider)) { speechProvider = provider }
                }
            }
            helper("\(speechProvider.tagline) Recorded audio is sent to \(speechProvider.displayName) after you finish speaking.")
            advancedModelField(value: $speechModelID, placeholder: speechProvider.speechModel,
                               label: "\(speechProvider.displayName) dictation model ID")
        }
    }

    private func helper(_ text: String) -> some View {
        Text(text)
            .font(LocalFlowDesign.generalSans(size: 12))
            .foregroundStyle(LocalFlowDesign.graphite)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func advancedModelField(value: Binding<String>, placeholder: String, label: String) -> some View {
        DisclosureGroup("Advanced: model ID") {
            TextField("Model ID", text: value, prompt: Text(placeholder))
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(label)
                .padding(.top, 4)
        }
        .font(LocalFlowDesign.generalSans(size: 12))
        .foregroundStyle(LocalFlowDesign.graphite)
    }

    @MainActor private func apply() async {
        guard coordinator.canConfigureEngine else { return }
        working = true
        message = nil
        failed = false
        defer { working = false }
        let previous = (settings.dictationSource, settings.modelOverride, settings.transcriptionProvider, settings.polishProvider)
        do {
            for provider in requiredProviders {
                guard try ProviderKeyStore().read(provider) != nil else {
                    throw LocalFlowError.modelUnavailable(inlineKeyEditors
                        ? "Save your \(provider.displayName) key first."
                        : "Add your \(provider.displayName) key under API keys below first.")
                }
            }
            settings.dictationSource = source
            settings.modelOverride = tier
            settings.transcriptionProvider = speechProvider
            settings.polishProvider = polishProvider
            if source == .cloud { settings.setSpeechModel(speechModelID, for: speechProvider) }
            if let polishProvider { settings.setPolishModel(polishModelID, for: polishProvider) }
            try await coordinator.prepareModelsWithError()
            message = "Ready — \(coordinator.activeEngineName)"
            onComplete?()
        } catch {
            // Saved settings must keep describing the engine that is still running.
            (settings.dictationSource, settings.modelOverride, settings.transcriptionProvider, settings.polishProvider) = previous
            failed = true
            message = (error is CancellationError || (error as? URLError)?.code == .cancelled)
                ? "Cancelled. Your previous setup is unchanged; finished files are kept for next time."
                : error.localizedDescription
        }
    }
}

// MARK: - Source presentation

extension DictationSource {
    var symbol: String {
        switch self {
        case .apple: "apple.logo"
        case .local: "desktopcomputer"
        case .cloud: "key.fill"
        }
    }

    var pitch: String {
        switch self {
        case .apple: "Built into macOS 26+. No API key. Audio stays on this Mac."
        case .local: "Download Parakeet or Whisper once, then dictate fully offline."
        case .cloud: "Bring your own Groq, OpenAI, Gemini or Sarvam key. Fastest on older Macs."
        }
    }
}

private struct SourceChip: View {
    let source: DictationSource
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(source.displayName, systemImage: source.symbol)
                .font(LocalFlowDesign.generalSans(size: 13, weight: .medium))
                .foregroundStyle(isSelected ? LocalFlowDesign.signal : LocalFlowDesign.ink)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(chipBackground(isSelected))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Selectable provider pill: logo, name, and a dot when no key is saved yet.
private struct ProviderChip: View {
    let title: String
    let logo: CloudProvider?
    let isSelected: Bool
    let needsKey: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let logo { ProviderLogo(provider: logo, size: 20) } else {
                    Image(systemName: "sparkles").frame(width: 20, height: 20)
                }
                Text(title).font(LocalFlowDesign.generalSans(size: 13, weight: .medium))
                if logo != nil && needsKey {
                    Text("needs key").font(LocalFlowDesign.generalSans(size: 10)).foregroundStyle(LocalFlowDesign.graphite)
                }
            }
            .foregroundStyle(isSelected ? LocalFlowDesign.signal : LocalFlowDesign.ink)
            .padding(.leading, 7)
            .padding(.trailing, 12)
            .frame(height: 34)
            .background(chipBackground(isSelected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(needsKey && logo != nil ? "\(title), no key saved" : title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private func chipBackground(_ isSelected: Bool) -> some View {
    Capsule(style: .continuous)
        .fill(isSelected ? LocalFlowDesign.signal.opacity(0.09) : LocalFlowDesign.card)
        .overlay(Capsule(style: .continuous)
            .strokeBorder(isSelected ? LocalFlowDesign.signal : LocalFlowDesign.hairline, lineWidth: isSelected ? 1.5 : 1))
}

/// Wraps chips onto as many rows as the width needs.
private struct FlowChips<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View { WrapLayout(spacing: 8) { content } }
}

private struct WrapLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0,
                      height: rows.last.map { $0.y + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [(indices: [Int], y: CGFloat, width: CGFloat, height: CGFloat)] {
        var rows: [(indices: [Int], y: CGFloat, width: CGFloat, height: CGFloat)] = []
        var current: [Int] = [], x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !current.isEmpty && x + size.width > width {
                rows.append((current, y, x - spacing, height))
                y += height + spacing
                current = []; x = 0; height = 0
            }
            current.append(index)
            x += size.width + spacing
            height = max(height, size.height)
        }
        if !current.isEmpty { rows.append((current, y, x - spacing, height)) }
        return rows
    }
}

// MARK: - Provider logos and keys

/// The provider's own mark on a white tile; falls back to a monogram when no logo ships.
struct ProviderLogo: View {
    let provider: CloudProvider
    var size: CGFloat = 32

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous).fill(Color.white)
            if let image = NSImage(named: "Provider-\(provider.rawValue.lowercased())") {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    // Groq is a full-bleed square; Gemini's and Sarvam's thin marks need most of the tile to read at chip size.
                    .padding(provider == .groq ? 0 : size * ([.gemini, .sarvam].contains(provider) ? 0.08 : 0.18))
            } else {
                Text(String(provider.displayName.prefix(1)))
                    .font(LocalFlowDesign.generalSans(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(LocalFlowDesign.signal)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous).strokeBorder(LocalFlowDesign.hairline, lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// Which providers have a key in the Keychain, shared so chips and editors agree without re-reading per view.
@MainActor
final class ProviderKeyStatus: ObservableObject {
    static let shared = ProviderKeyStatus()
    @Published private(set) var saved: Set<CloudProvider> = []

    private init() { refresh() }

    func refresh() {
        saved = Set(CloudProvider.allCases.filter { ((try? ProviderKeyStore().read($0)) ?? nil) != nil })
    }
}

struct ProviderKeyEditor: View {
    let provider: CloudProvider
    @ObservedObject private var status = ProviderKeyStatus.shared
    @State private var key = ""
    @State private var testing = false
    @State private var message: String?
    @State private var failed = false

    private var saved: Bool { status.saved.contains(provider) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                ProviderLogo(provider: provider, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.displayName).font(LocalFlowDesign.generalSans(size: 14, weight: .medium))
                    Text(provider.tagline)
                        .font(LocalFlowDesign.generalSans(size: 12))
                        .foregroundStyle(LocalFlowDesign.graphite)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                LFStatusBadge(saved ? "Key saved" : "No key", ok: saved)
            }
            HStack(spacing: 8) {
                SecureField(saved ? "Paste a new key to replace the saved one" : "Paste your \(provider.displayName) API key", text: $key)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("\(provider.displayName) API key")
                    .onSubmit(save)
                Button("Save", action: save)
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            HStack(spacing: 14) {
                Link(destination: provider.keyURL) {
                    Label("Get a key", systemImage: "arrow.up.right.square")
                }
                .help(provider.keyURL.absoluteString)
                if saved {
                    Button(testing ? "Checking…" : "Check connection") {
                        testing = true
                        failed = false
                        message = nil
                        Task { @MainActor in
                            defer { testing = false }
                            do {
                                try await CloudAPIClient().validateKey(provider)
                                message = "Key accepted. Model availability and billing are checked when used."
                            } catch { failed = true; message = error.localizedDescription }
                        }
                    }
                    .disabled(!key.isEmpty)
                    Button("Remove", role: .destructive) {
                        perform {
                            try ProviderKeyStore().delete(provider)
                            key = ""
                            message = "Key removed."
                        }
                    }
                }
                Spacer()
            }
            .buttonStyle(.link)
            .font(LocalFlowDesign.generalSans(size: 12, weight: .medium))
            .foregroundStyle(LocalFlowDesign.signal)
            if let message {
                Text(message).font(LocalFlowDesign.generalSans(size: 12))
                    .foregroundStyle(failed ? LocalFlowDesign.marker : LocalFlowDesign.graphite)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .background(LocalFlowDesign.cardBackground(cornerRadius: 14))
        .disabled(testing)
    }

    private func save() {
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        perform {
            try ProviderKeyStore().save(key, for: provider)
            key = ""
            message = "Saved in Keychain."
        }
    }

    private func perform(_ operation: () throws -> Void) {
        failed = false
        do { try operation() } catch { failed = true; message = error.localizedDescription }
        status.refresh()
    }
}
