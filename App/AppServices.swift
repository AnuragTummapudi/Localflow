import Foundation
import Combine
import Shared
#if canImport(Sparkle)
import Sparkle
#endif

/// Shared long-lived app services used by SwiftUI scenes and AppKit delegates.
@MainActor
public final class AppServices {
    /// The shared service container.
    public static let shared = AppServices()

    /// Single history store shared by dictation and Settings panes.
    public let historyStore: DictationHistoryStore

    /// Single vocabulary store shared by dictation and Settings panes.
    public let vocabularyStore: VocabularyStore

    /// The dictation coordinator for the running app.
    public let coordinator: DictationCoordinator

    /// The settings view model for the running app.
    public let settingsViewModel: SettingsViewModel
    let updater: AppUpdater
    private var _meeting: AnyObject?

    @available(macOS 26, *)
    var meeting: MeetingNotetaker {
        if let existing = _meeting as? MeetingNotetaker { return existing }
        let meeting = MeetingNotetaker()
        _meeting = meeting
        coordinator.meetingIsActive = { [weak meeting] in meeting?.phase.isBusy == true }
        return meeting
    }

    private init() {
        let historyStore = DictationHistoryStore()
        let vocabularyStore = VocabularyStore()
        self.historyStore = historyStore
        self.vocabularyStore = vocabularyStore
        self.coordinator = DictationCoordinator(
            historyStore: historyStore,
            vocabularyStore: vocabularyStore
        )
        self.settingsViewModel = SettingsViewModel(
            historyStore: historyStore,
            vocabularyStore: vocabularyStore
        )
        self.updater = AppUpdater(coordinator: coordinator)
    }
}

@MainActor
final class AppUpdater: NSObject, ObservableObject {
    @Published private(set) var canCheckForUpdates = false
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

    #if canImport(Sparkle)
    private let coordinator: DictationCoordinator
    private var controller: SPUStandardUpdaterController?
    private var observation: AnyCancellable?
    private var pendingRestart: Task<Void, Never>?

    init(coordinator: DictationCoordinator) {
        self.coordinator = coordinator
    }

    func start() {
        guard controller == nil,
              let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed), isAllowedFeed(url),
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32
        else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        observation = controller.updater.publisher(for: \.canCheckForUpdates, options: [.initial, .new])
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.canCheckForUpdates = $0 }
    }

    func checkForUpdates() {
        guard let controller, controller.updater.canCheckForUpdates else { return }
        controller.checkForUpdates(nil)
    }

    private func isAllowedFeed(_ url: URL) -> Bool {
        #if LOCALFLOW_DEBUG_UPDATE_FEED
        if url.scheme == "http", url.host == "localhost" { return true }
        #endif
        return url.scheme == "https" && url.host != nil
    }
    #else
    init(coordinator: DictationCoordinator) {}
    func start() {}
    func checkForUpdates() {}
    #endif
}

#if canImport(Sparkle)
extension AppUpdater: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        pendingRestart?.cancel()
        pendingRestart = Task { @MainActor in
            while !coordinator.prepareToRestartForUpdate() {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
            await coordinator.historyStore.waitForPendingWrites()
            guard !Task.isCancelled else { return }
            installHandler()
        }
        return true
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        pendingRestart?.cancel()
        pendingRestart = nil
        coordinator.cancelUpdateRestart()
    }
}
#endif
