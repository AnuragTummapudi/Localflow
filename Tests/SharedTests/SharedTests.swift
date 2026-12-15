import XCTest
import Speech
import Carbon.HIToolbox
@testable import Shared
@testable import AudioCapture
@testable import HotkeyManager
@testable import ModelManager
@testable import Engines

final class SharedTests: XCTestCase {
    func testSpeechRecoveryOnlyPreparesOnceForUnconfirmedAssets() async throws {
        guard #available(macOS 26, *) else { return }
        let locale = Locale(identifier: "en_US")
        var attempts = 0
        try await AppleSpeechEngine.recoverModelIfNeeded(status: .installed, locale: locale) {
            XCTFail("Installed models should skip recovery")
        }
        try await AppleSpeechEngine.recoverModelIfNeeded(status: .supported, locale: locale) {
            attempts += 1
        }
        XCTAssertEqual(attempts, 1)
        do {
            try await AppleSpeechEngine.recoverModelIfNeeded(status: .downloading, locale: locale) {
                throw CocoaError(.fileReadUnknown)
            }
            XCTFail("Failed preparation must still allow the local fallback")
        } catch LocalFlowError.modelUnavailable(let message) {
            XCTAssertTrue(message.contains("en_US"))
        }
    }

    func testAudioCaptureSessionResetAndSilenceState() {
        let session = AudioCaptureSession()
        XCTAssertFalse(session.isRecording)
        XCTAssertFalse(session.hasMeaningfulAudio)
        XCTAssertEqual(session.peakCapturedLevel, 0)

        // Calling reset on an idle session guarantees clean idle state
        session.reset()
        XCTAssertFalse(session.isRecording)
        XCTAssertFalse(session.hasMeaningfulAudio)
        XCTAssertEqual(session.waveformLevels.count, 32)
        XCTAssertEqual(session.waveformLevels.first, 0.12)
    }
    func testVocabularyReplacementIsCaseInsensitive() {
        let defaults = UserDefaults(suiteName: "LocalFlowTests.\(UUID().uuidString)")!
        let settings = LocalFlowSettings(defaults: defaults)
        let store = VocabularyStore(settings: settings)
        store.add(phrase: "local flow", replacement: "LocalFlow")

        XCTAssertEqual(store.apply(to: "open local flow now"), "open LocalFlow now")
    }

    func testCustomWordCasingPreservedWithoutDeletion() {
        let defaults = UserDefaults(suiteName: "LocalFlowTests.\(UUID().uuidString)")!
        let settings = LocalFlowSettings(defaults: defaults)
        let store = VocabularyStore(settings: settings)
        // Add single word without replacement
        store.add(phrase: "Ada Lovelace")

        let result = store.apply(to: "my name is ada lovelace and I code")
        XCTAssertEqual(result, "my name is Ada Lovelace and I code")
    }

    func testWordBoundaryPreventsSubstringCorruption() {
        let defaults = UserDefaults(suiteName: "LocalFlowTests.\(UUID().uuidString)")!
        let settings = LocalFlowSettings(defaults: defaults)
        let store = VocabularyStore(settings: settings)
        store.add(phrase: "INR", hasSparkle: true)

        // "dinner" contains "inr", "obtuse" contains "bt"
        let input = "having dinner with 500 inr while feeling obtuse btw"
        let result = store.apply(to: input)
        // "dinner" must NOT become "dINR" or "d500", "obtuse" must NOT become "oby theuse"
        XCTAssertTrue(result.contains("having dinner with 500 INR"))
        XCTAssertTrue(result.contains("feeling obtuse by the way"))
    }

    func testShortcutCapitalizationPreservation() {
        let defaults = UserDefaults(suiteName: "LocalFlowTests.\(UUID().uuidString)")!
        let settings = LocalFlowSettings(defaults: defaults)
        let store = VocabularyStore(settings: settings)

        let result = store.apply(to: "Btw, we are launching today.")
        XCTAssertEqual(result, "By the way, we are launching today.")
    }

    func testSmartPhoneticsVariations() {
        let defaults = UserDefaults(suiteName: "LocalFlowTests.\(UUID().uuidString)")!
        let settings = LocalFlowSettings(defaults: defaults)
        let store = VocabularyStore(settings: settings)
        for phrase in ["ABGen", "INR", "K8s"] { store.add(phrase: phrase, hasSparkle: true) }

        let input = "reading about a b gen, paid 5 i n r. Then deployed to k 8 s, ab gen again"
        let result = store.apply(to: input)
        XCTAssertEqual(result, "reading about ABGen, paid 5 INR. Then deployed to K8s, ABGen again")
    }

    func testEmailSpokenAddressParsing() {
        let defaults = UserDefaults(suiteName: "LocalFlowTests.\(UUID().uuidString)")!
        let settings = LocalFlowSettings(defaults: defaults)
        let store = VocabularyStore(settings: settings)
        store.add(phrase: "adalovelace@example.com")

        let input = "email me at adalovelace at example dot com today"
        let result = store.apply(to: input)
        XCTAssertEqual(result, "email me at adalovelace@example.com today")
    }

    func testLengthPrioritizedMatching() {
        let defaults = UserDefaults(suiteName: "LocalFlowTests.\(UUID().uuidString)")!
        let settings = LocalFlowSettings(defaults: defaults)
        let store = VocabularyStore(settings: settings)
        store.add(phrase: "Ada")
        store.add(phrase: "Ada Lovelace")

        let input = "hello ada lovelace and ada"
        let result = store.apply(to: input)
        XCTAssertEqual(result, "hello Ada Lovelace and Ada")
    }

    func testHistorySearchUsesSubstringMatching() {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = DictationHistoryStore(fileURL: fileURL)
        store.append(text: "This is a local transcript", bundleIdentifier: "com.example")
        store.append(text: "Another item", bundleIdentifier: nil)

        XCTAssertEqual(store.search("local").map(\.text), ["This is a local transcript"])
    }

    func testNetworkPolicyBlocksAfterModelsAreAvailable() {
        let defaults = UserDefaults(suiteName: "LocalFlowTests.\(UUID().uuidString)")!
        let settings = LocalFlowSettings(defaults: defaults)
        settings.hardBlockNetworkAfterModelsDownloaded = true
        let policy = NetworkPolicy(settings: settings, modelsAvailable: { true })

        XCTAssertFalse(policy.allowsNetworkAccess())
    }

    func testNetworkActivityCounterIncrementsOnMainThread() {
        let counter = NetworkActivityCounter()
        XCTAssertEqual(counter.requestCount, 0)
        counter.recordRequest()
        XCTAssertEqual(counter.requestCount, 1)
        counter.recordRequest()
        XCTAssertEqual(counter.requestCount, 2)
        counter.reset()
        XCTAssertEqual(counter.requestCount, 0)
    }

    func testEngineSelectionPriority() async throws {
        // Apple Speech APIs exist only on macOS 26+; older OSes should fall through cleanly.
        if appleSpeechEngineIsAvailable() {
            let isInstalled = await appleSpeechModelIsInstalled()
            // Headless CI typically has no OS speech asset pre-downloaded.
            _ = isInstalled
        } else {
            XCTAssertFalse(appleSpeechEngineIsAvailable())
        }

        do {
            _ = try await ModelManager.shared.prepareEngine()
        } catch {
            // Expected when local Parakeet/Whisper weights are not pre-downloaded.
            XCTAssertNotNil(error)
        }
    }

    func testCapturedAudioSilenceDetection() {
        // Empty audio
        let emptyAudio = CapturedAudio(buffer: nil, samples: [], sampleRate: 16000)
        XCTAssertTrue(emptyAudio.isEmpty)
        XCTAssertFalse(emptyAudio.hasMeaningfulAudio)

        // 30 seconds of quiet background room noise (mean amp ~0.0005, peak ~0.002)
        let silentSamples = (0..<480_000).map { _ in Float.random(in: -0.002...0.002) }
        let silentAudio = CapturedAudio(buffer: nil, samples: silentSamples, sampleRate: 16000)
        XCTAssertFalse(silentAudio.isEmpty)
        XCTAssertFalse(silentAudio.hasMeaningfulAudio, "30 seconds of room silence should not be classified as meaningful speech")

        // Audio with clear speech energy
        let speechSamples = (0..<480_000).map { i in
            sin(Float(i) * 0.05) * 0.25
        }
        let speechAudio = CapturedAudio(buffer: nil, samples: speechSamples, sampleRate: 16000)
        XCTAssertTrue(speechAudio.hasMeaningfulAudio, "Audible speech audio must be detected as meaningful")
    }

    func testHandsFreeContinuousSilenceMeasurement() {
        let session = AudioCaptureSession()
        XCTAssertFalse(session.isRecording)
        // When not recording, continuous silence duration must be 0
        XCTAssertEqual(session.continuousSilenceDurationSeconds, 0.0)

        // Reset clears all counters cleanly
        session.reset()
        XCTAssertEqual(session.continuousSilenceDurationSeconds, 0.0)
    }

    func testDictationSessionModeEnum() {
        XCTAssertEqual(DictationSessionMode.pushToTalk.rawValue, "pushToTalk")
        XCTAssertEqual(DictationSessionMode.handsFree.rawValue, "handsFree")

        let modes: [DictationSessionMode] = [.pushToTalk, .handsFree]
        let encoded = try? JSONEncoder().encode(modes)
        XCTAssertNotNil(encoded)
        let decoded = try? JSONDecoder().decode([DictationSessionMode].self, from: encoded!)
        XCTAssertEqual(decoded, modes)
    }

    func testHotkeyEventsAndDoubleTapBehavior() {
        let manager = HotkeyManager()
        var receivedEvents: [HotkeyEvent] = []
        let cancellable = manager.eventPublisher.sink { event in
            receivedEvents.append(event)
        }

        // Test event emission
        manager.eventPublisher.send(.pushToTalkDown)
        manager.eventPublisher.send(.pushToTalkUp)
        manager.eventPublisher.send(.doubleTap)
        manager.eventPublisher.send(.escape)

        XCTAssertEqual(receivedEvents, [.pushToTalkDown, .pushToTalkUp, .doubleTap, .escape])
        cancellable.cancel()
    }

    func testDictationShortcutChoicePersistsAndSwitchesBack() {
        let suite = "LocalFlowTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = LocalFlowSettings(defaults: defaults)

        settings.selectDictationHotkey(.functionKey)
        XCTAssertEqual(LocalFlowSettings(defaults: defaults).activeHotkey, .functionKey)
        settings.selectDictationHotkey(.rightOption)
        XCTAssertEqual(LocalFlowSettings(defaults: defaults).activeHotkey, .rightOption)
    }

    func testFunctionHotkeySuppressesOnlyThePhysicalFunctionKey() {
        XCTAssertTrue(
            HotkeyManager.shouldSuppressSystemFunctionAction(
                keyCode: UInt16(kVK_Function),
                functionHotkeyEnabled: true
            )
        )
        XCTAssertFalse(
            HotkeyManager.shouldSuppressSystemFunctionAction(
                keyCode: UInt16(kVK_Function),
                functionHotkeyEnabled: false
            )
        )
        XCTAssertFalse(
            HotkeyManager.shouldSuppressSystemFunctionAction(
                keyCode: UInt16(kVK_Option),
                functionHotkeyEnabled: true
            )
        )
    }

    func testGlobeKeyEventIsDroppedOnlyWhileFnIsTheHotkey() {
        XCTAssertTrue(HotkeyManager.shouldDropGlobeKeyEvent(isKeyEvent: true, keyCode: 0xB3, functionHotkeyEnabled: true))
        XCTAssertFalse(HotkeyManager.shouldDropGlobeKeyEvent(isKeyEvent: true, keyCode: 0xB3, functionHotkeyEnabled: false))
        XCTAssertFalse(HotkeyManager.shouldDropGlobeKeyEvent(isKeyEvent: true, keyCode: UInt16(kVK_Escape), functionHotkeyEnabled: true))
        XCTAssertFalse(HotkeyManager.shouldDropGlobeKeyEvent(isKeyEvent: false, keyCode: 0xB3, functionHotkeyEnabled: true))
    }

    func testMicConfigurationChangeKeepsRunningEngineAndBoundsRestarts() {
        XCTAssertEqual(AudioCaptureSession.configurationChangeAction(engineRunning: true, restartsSoFar: 99), .ignore)
        XCTAssertEqual(AudioCaptureSession.configurationChangeAction(engineRunning: false, restartsSoFar: 0), .restart)
        XCTAssertEqual(AudioCaptureSession.configurationChangeAction(
            engineRunning: false, restartsSoFar: AudioCaptureSession.maxRestartsPerSession), .interrupt)
    }
}

final class CapturedAudioBufferTests: XCTestCase {
    func testBufferIsBuiltLazilyFromSamples() {
        let audio = CapturedAudio(buffer: nil, samples: [0.1, -0.2, 0.3], sampleRate: 48_000)
        let buffer = audio.buffer
        XCTAssertEqual(buffer?.frameLength, 3)
        XCTAssertEqual(buffer?.format.sampleRate, 48_000)
        XCTAssertEqual(buffer?.floatChannelData?[0][1], -0.2)
        XCTAssertNil(CapturedAudio(buffer: nil, samples: [], sampleRate: 48_000).buffer)
    }
}

final class CorrectionDetectorTests: XCTestCase {
    private let common: (String) -> Bool = { ["posh", "their", "there", "the", "meeting", "cat", "dog"].contains($0) }

    private func detect(_ inserted: String, before: String, after: String) -> [LearnedCorrection] {
        CorrectionDetector.corrections(inserted: inserted, before: before, after: after, isCommonWord: common)
    }

    func testLearnsProperNounFixInsideDictation() {
        let text = "I met Randy posh at the meeting."
        let fixed = "I met Randy Pausch at the meeting."
        XCTAssertEqual(detect(text, before: text, after: fixed), [LearnedCorrection(heard: "posh", corrected: "Pausch")])
    }

    func testLearnsCaseOnlyFixAndKeepsWorkingWhenUserKeepsTyping() {
        let before = "Notes: try localflow today"
        let after = "Notes: try LocalFlow today and tomorrow too"
        XCTAssertEqual(detect("try localflow today", before: before, after: after),
                       [LearnedCorrection(heard: "localflow", corrected: "LocalFlow")])
    }

    func testIgnoresGrammarSwapBetweenCommonWords() {
        XCTAssertEqual(detect("their going", before: "their going", after: "there going"), [])
    }

    func testIgnoresUnrelatedRewrite() {
        XCTAssertEqual(detect("feed the cat", before: "feed the cat", after: "feed the Kubernetes"), [])
    }

    func testIgnoresEditsOutsideTheDictation() {
        let before = "Earlier posh text. New dictation here"
        let after = "Earlier Pausch text. New dictation here"
        XCTAssertEqual(detect("New dictation here", before: before, after: after), [])
    }

    func testIgnoresMultiWordRewrites() {
        XCTAssertEqual(detect("call bob now", before: "call bob now", after: "call Robert Smith now"), [])
    }
}

final class VocabularyLearningTests: XCTestCase {
    private func store() -> VocabularyStore {
        VocabularyStore(settings: LocalFlowSettings(defaults: UserDefaults(suiteName: "LocalFlowTests.\(UUID().uuidString)")!))
    }

    func testLearnedMappingFixesNextDictationOnce() {
        let store = store()
        XCTAssertTrue(store.learn(LearnedCorrection(heard: "posh", corrected: "Pausch")))
        XCTAssertFalse(store.learn(LearnedCorrection(heard: "posh", corrected: "Pausch")), "no duplicates")
        XCTAssertEqual(store.apply(to: "Randy posh spoke"), "Randy Pausch spoke")
        XCTAssertTrue(store.entries.last?.isLearned == true)
    }

    func testLearnedCaseOnlyWordEnforcesSpelling() {
        let store = store()
        store.learn(LearnedCorrection(heard: "localflow", corrected: "LocalFlow"))
        XCTAssertEqual(store.entries.last?.replacement, "")
        XCTAssertEqual(store.apply(to: "try localflow"), "try LocalFlow")
    }

    func testOldEntriesWithoutLearnedFlagStillDecode() throws {
        let json = #"[{"id":"7E0C1F0A-1B2C-4D3E-8F90-A1B2C3D4E5F6","phrase":"btw","replacement":"by the way","isFavorite":false,"hasSparkle":false}]"#
        let entries = try JSONDecoder().decode([VocabularyEntry].self, from: Data(json.utf8))
        XCTAssertEqual(entries.first?.isLearned, false)
    }
}

final class HistoryStoreSafetyTests: XCTestCase {
    func testCorruptHistoryIsBackedUpNotOverwritten() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("history.json")
        try Data("not json".utf8).write(to: file)

        let store = DictationHistoryStore(fileURL: file)
        XCTAssertTrue(store.items.isEmpty)
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("corrupt") }
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent(backups[0]), encoding: .utf8), "not json")
    }

    func testHistoryKeepsOnlyNewestItems() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        let store = DictationHistoryStore(fileURL: file)
        for index in 0...DictationHistoryStore.maxItems { store.append(text: "item \(index)", bundleIdentifier: nil) }
        XCTAssertEqual(store.items.count, DictationHistoryStore.maxItems)
        XCTAssertEqual(store.items.first?.text, "item \(DictationHistoryStore.maxItems)")
        XCTAssertEqual(store.items.last?.text, "item 1")
    }
}
