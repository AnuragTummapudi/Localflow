import AppKit
import ApplicationServices
import Carbon
import Foundation
import Shared

/// The outcome of attempting text injection into a target application.
public enum TextInjectionOutcome: Equatable, Sendable {
    /// Text was successfully injected into a focused text field.
    case inserted
    /// The paste shortcut was sent to an editor whose value could not be read back.
    case sentUnverified
    /// No focused or editable text target was found.
    case noFocusedTarget
}

/// Immutable selection identity captured at the moment Smart Polish begins.
/// Retained AX handles identify the selection. Accessibility calls using them stay on the main actor.
public struct SelectedTextSnapshot: @unchecked Sendable, Equatable {
    public enum Method: String, Sendable { case accessibility, clipboard }
    public let requestID: UUID
    public let processIdentifier: Int32
    public let bundleIdentifier: String?
    public let text: String
    public let range: NSRange?
    public let method: Method
    fileprivate let element: AXUIElement?
    fileprivate let window: AXUIElement?

    public init(requestID: UUID = UUID(), processIdentifier: Int32, bundleIdentifier: String?, text: String, range: NSRange?, method: Method) {
        self.init(requestID: requestID, processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
                  text: text, range: range, method: method, element: nil, window: nil)
    }

    fileprivate init(requestID: UUID = UUID(), processIdentifier: Int32, bundleIdentifier: String?, text: String,
                     range: NSRange?, method: Method, element: AXUIElement?, window: AXUIElement?) {
        self.requestID = requestID
        self.processIdentifier = processIdentifier
        self.bundleIdentifier = bundleIdentifier
        self.text = text
        self.range = range
        self.method = method
        self.element = element
        self.window = window
    }
}

public enum SelectedTextCaptureResult: Sendable, Equatable {
    case captured(SelectedTextSnapshot)
    case noSelection
    case permissionDenied
    case unsupported
    case secureInput
    case failed(String)
}

public enum SelectionReplacementResult: Sendable, Equatable {
    case verified
    case sentUnverified
    case selectionChanged
    case targetChanged
    case unsupported
    case failed
}

public protocol SelectedTextCapturing: Sendable {
    func captureCurrentSelection() async -> SelectedTextCaptureResult
}

public protocol SelectedTextReplacing: Sendable {
    func replaceCapturedSelection(_ snapshot: SelectedTextSnapshot, with text: String) async -> SelectionReplacementResult
}

/// Inserts text into the focused field of a target application.
///
public final class TextInjection: @unchecked Sendable {
    @MainActor private var pendingPasteboardRestore: (snapshot: PasteboardSnapshot, changeCount: Int)?
    /// Creates a text injection service.
    public init() {}

    /// Returns whether the process is trusted for Accessibility API use.
    public func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [promptKey: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Inserts text into the app captured when recording started.
    ///
    /// - Parameters:
    ///   - text: The transcript to insert.
    ///   - targetApp: The app that was frontmost when the user started holding the hotkey.
    /// - Returns: Whether insertion was verified, sent unverified, or skipped due to focus.
    @MainActor @discardableResult
    public func insert(_ text: String, into targetApp: NSRunningApplication?) async throws -> TextInjectionOutcome {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .inserted }
        guard let targetApp, !targetApp.isTerminated, targetApp.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return .noFocusedTarget }

        var trusted = isAccessibilityTrusted(prompt: false)
        if !trusted {
            // Show the system Accessibility prompt once, then open Settings if still denied.
            trusted = isAccessibilityTrusted(prompt: true)
        }

        guard trusted else {
            openAccessibilitySettings()
            // Keep transcript on clipboard so the user can ⌘V manually.
            let pasteboard = NSPasteboard.general
            pasteboard.declareTypes([.string], owner: nil)
            pasteboard.setString(trimmed, forType: .string)
            throw LocalFlowError.accessibilityPermissionMissing
        }

        let pid = targetApp.processIdentifier
        guard await activateTargetIfNeeded(targetApp), await waitForModifiersToClear()
        else { return .noFocusedTarget }
        try await Task.sleep(for: .milliseconds(55))

        // An active Electron/Chromium editor may be temporarily absent from the AX tree.
        var focused = focusedElement(preferredPID: pid)
        for _ in 0..<3 where focused == nil {
            try await Task.sleep(for: .milliseconds(45))
            guard isFrontmost(pid) else { return .noFocusedTarget }
            focused = focusedElement(preferredPID: pid)
        }
        guard canPaste(in: pid) else { return .noFocusedTarget }
        let readableField = focused.flatMap { isEditableTextElement($0) ? $0 : nil }
        let before = readableField.flatMap { axString($0, attribute: kAXValueAttribute as String) }
        let expected: String? = if let before, let readableField, let range = selectedUTF16Range(of: readableField) {
            Self.splicing(current: before, utf16Location: range.location, utf16Length: range.length, insertion: trimmed)?.value
        } else { nil }

        try Task.checkCancellation()
        do {
            try paste(trimmed, into: pid) {
                focused == nil || self.focusedElement(preferredPID: pid) == focused
            }
        } catch is PasteTargetChanged {
            return .noFocusedTarget
        } catch {
            if canPaste(in: pid), let readableField,
               focusedElement(preferredPID: pid) == readableField,
               insertViaAccessibility(trimmed, into: readableField) {
                return .inserted
            }
            throw error
        }

        guard let readableField, let before else { return .sentUnverified }
        var after = before
        for _ in 0..<4 {
            try await Task.sleep(for: .milliseconds(45))
            guard isFrontmost(pid), focusedElement(preferredPID: pid) == readableField,
                  let value = axString(readableField, attribute: kAXValueAttribute as String)
            else { return .sentUnverified }
            after = value
            if after != before, after == expected { return .inserted }
        }
        if after == before, expected.map({ $0 != before }) ?? !before.contains(trimmed) {
            throw LocalFlowError.textInjectionFailed
        }
        return .sentUnverified
    }

    @MainActor @discardableResult
    public func insert(_ text: String) async throws -> TextInjectionOutcome {
        try await insert(text, into: NSWorkspace.shared.frontmostApplication)
    }

    /// Replaces recent text with polished text in the target application in-place.
    /// - If the user explicitly highlighted text, replaces the selection.
    /// - If no text was highlighted, matches the unpolished text in the field to replace it without duplicating.
    @discardableResult
    @MainActor public func replace(recent: String, with polished: String, hadExplicitSelection: Bool, in targetApp: NSRunningApplication? = nil) async throws -> TextInjectionOutcome {
        let trimmedPolished = polished.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPolished.isEmpty else { return .inserted }
        guard let targetApp = targetApp ?? NSWorkspace.shared.frontmostApplication else { return .noFocusedTarget }
        let pid = targetApp.processIdentifier

        // If user explicitly highlighted text, inserting directly replaces the selection
        if hadExplicitSelection {
            return try await insert(trimmedPolished, into: targetApp)
        }

        var trusted = isAccessibilityTrusted(prompt: false)
        if !trusted {
            trusted = isAccessibilityTrusted(prompt: true)
        }
        guard trusted else {
            return try await insert(trimmedPolished, into: targetApp)
        }

        guard await activateTargetIfNeeded(targetApp), await waitForModifiersToClear(),
              canPaste(in: pid) else { return .noFocusedTarget }

        guard let element = focusedElement(preferredPID: pid) else {
            return try await insert(trimmedPolished, into: targetApp)
        }

        let beforeValue = axString(element, attribute: kAXValueAttribute as String)
        let trimmedRecent = recent.trimmingCharacters(in: .whitespacesAndNewlines)

        // Case 1: The field's entire text equals the recent dictation (or only differs by whitespace)
        if let before = beforeValue,
           (before.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedRecent || before == recent) {
            try postSelectAll()
            try await Task.sleep(nanoseconds: 20_000_000)
            try paste(trimmedPolished, into: pid)
            return .sentUnverified
        }

        // Case 2: Field ends with the recent text
        if let before = beforeValue, before.hasSuffix(recent) || before.hasSuffix(trimmedRecent) {
            let match = before.hasSuffix(recent) ? recent : trimmedRecent
            let loc = (before as NSString).length - (match as NSString).length
            let len = (match as NSString).length
            var rangeValue = CFRange(location: loc, length: len)
            if let axValue = AXValueCreate(.cfRange, &rangeValue) {
                _ = AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, axValue)
                try await Task.sleep(nanoseconds: 15_000_000)
            }
            try paste(trimmedPolished, into: pid)
            return .sentUnverified
        }

        // Case 3: Recent text is found anywhere in the field
        if let before = beforeValue, !before.isEmpty {
            let nsBefore = before as NSString
            let range = nsBefore.range(of: trimmedRecent, options: .backwards)
            if range.location != NSNotFound {
                var rangeValue = CFRange(location: range.location, length: range.length)
                if let axValue = AXValueCreate(.cfRange, &rangeValue) {
                    _ = AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, axValue)
                    try await Task.sleep(nanoseconds: 15_000_000)
                }
                try paste(trimmedPolished, into: pid)
                return .sentUnverified
            }
        }

        // Default fallback: standard insert
        return try await insert(trimmedPolished, into: targetApp)
    }

    /// Returns whether the target application or system currently has a focused, editable text target.
    public func hasFocusedTextTarget(preferredPID: pid_t?) -> Bool {
        guard let element = focusedElement(preferredPID: preferredPID) else {
            return false
        }
        return isEditableTextElement(element)
    }

    /// Retrieves currently selected/highlighted text in the target application or system focus.
    public func selectedText(preferredPID: pid_t? = nil) -> String? {
        guard let element = focusedElement(preferredPID: preferredPID) else { return nil }
        var selectedValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selectedValue) == .success,
           let text = selectedValue as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
        return nil
    }

    /// Captures only the live selection owned by the current external frontmost app.
    /// It never consults dictation history or a previous target application.
    @MainActor public func captureCurrentSelection() async -> SelectedTextCaptureResult {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier,
              !app.isTerminated else { return .unsupported }
        guard isAccessibilityTrusted(prompt: false) else { return .permissionDenied }

        let pid = app.processIdentifier
        let element = focusedElement(preferredPID: pid)
        let window = focusedWindow(in: pid)
        guard canPaste(in: pid) else { return isFrontmost(pid) ? .secureInput : .unsupported }

        if let element,
           let selected = selectedText(from: element),
           !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .captured(SelectedTextSnapshot(
                processIdentifier: app.processIdentifier,
                bundleIdentifier: app.bundleIdentifier,
                text: selected,
                range: selectedRange(from: element),
                method: .accessibility, element: element, window: window
            ))
        }

        // Some Chromium/Electron editors expose no AX selected text. A bounded, restored
        // clipboard transaction is the only safe fallback; if it cannot prove a new copy,
        // treat it as no selection rather than using stale clipboard data.
        return await captureSelectionViaClipboard(from: app)
    }

    /// Replaces a previously captured live selection only when the same app and selection
    /// are still focused. It intentionally never inserts at an arbitrary cursor.
    @MainActor public func replaceCapturedSelection(_ snapshot: SelectedTextSnapshot, with polished: String) async -> SelectionReplacementResult {
        let replacement = polished.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !replacement.isEmpty else { return .failed }
        let pid = snapshot.processIdentifier
        guard await waitForModifiersToClear() else { return .failed }
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier == pid,
              !front.isTerminated else { return .targetChanged }
        guard isAccessibilityTrusted(prompt: false), canPaste(in: pid) else { return .unsupported }
        guard selectionHasSameFocus(snapshot) else { return .selectionChanged }

        switch snapshot.method {
        case .accessibility:
            guard let element = focusedElement(preferredPID: pid),
                  selectedText(from: element) == snapshot.text,
                  snapshot.range == nil || selectedRange(from: element) == snapshot.range
            else { return .selectionChanged }

            // Direct AX replacement is preferred and can be verified against the text value.
            let before = axString(element, attribute: kAXValueAttribute as String)
            guard isFrontmost(pid) else { return .targetChanged }
            guard selectionHasSameFocus(snapshot) else { return .selectionChanged }
            let sent = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, replacement as CFString) == .success
            if sent {
                let after = axString(element, attribute: kAXValueAttribute as String)
                if let before, let after, after != before, after.contains(replacement) {
                    return .verified
                }
            }
            guard selectedText(from: element) == snapshot.text,
                  snapshot.range == nil || selectedRange(from: element) == snapshot.range
            else { return sent ? .sentUnverified : .selectionChanged }

        case .clipboard:
            // Opaque Chromium/Electron editors cannot expose their live selection through
            // AX. Re-copy it immediately before replacement and require an exact match;
            // this preserves the same safety guarantee without pretending AX can see it.
            let recapture = await captureSelectionViaClipboard(from: front)
            guard case .captured(let current) = recapture,
                  current.text == snapshot.text,
                  selectionHasSameFocus(current)
            else { return isFrontmost(pid) ? .selectionChanged : .targetChanged }
        }

        guard isFrontmost(pid) else { return .targetChanged }
        guard selectionHasSameFocus(snapshot) else { return .selectionChanged }
        do {
            try paste(replacement, into: pid) {
                guard self.selectionHasSameFocus(snapshot) else { return false }
                guard snapshot.method == .accessibility else { return true }
                guard let element = self.focusedElement(preferredPID: pid) else { return false }
                return self.selectedText(from: element) == snapshot.text
                    && (snapshot.range == nil || self.selectedRange(from: element) == snapshot.range)
            }
            // Opaque editors cannot reliably expose their post-paste value. The snapshot
            // was rechecked immediately before sending the paste, so report this honestly.
            return .sentUnverified
        } catch is PasteTargetChanged {
            return isFrontmost(pid) ? .selectionChanged : .targetChanged
        } catch {
            return .failed
        }
    }

    /// Determines if an accessibility element is an editable text field.
    public func isEditableTextElement(_ element: AXUIElement) -> Bool {
        let role = axString(element, attribute: kAXRoleAttribute as String) ?? ""
        let subrole = axString(element, attribute: kAXSubroleAttribute as String) ?? ""

        let textRoles: Set<String> = [
            kAXTextFieldRole as String,
            kAXTextAreaRole as String,
            kAXComboBoxRole as String
        ]

        if textRoles.contains(role) {
            var enabledRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabledRef) == .success,
               let enabled = enabledRef as? Bool, !enabled {
                return false
            }
            return true
        }

        if subrole == "AXStandardText" || subrole == "AXSearchField" {
            return true
        }

        var rangeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success {
            return true
        }

        var isSettable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &isSettable) == .success,
           isSettable.boolValue {
            return true
        }

        let nonTextRoles: Set<String> = [
            kAXScrollBarRole as String,
            kAXSliderRole as String,
            kAXProgressIndicatorRole as String,
            kAXButtonRole as String,
            kAXCheckBoxRole as String,
            kAXRadioButtonRole as String,
            kAXColorWellRole as String,
            kAXScrollAreaRole as String,
            kAXWindowRole as String,
            kAXApplicationRole as String,
            "AXDesktop",
            kAXListRole as String,
            kAXTableRole as String,
            kAXOutlineRole as String
        ]

        if !nonTextRoles.contains(role),
           AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &isSettable) == .success,
           isSettable.boolValue {
            return true
        }

        return false
    }

    /// Opens System Settings → Privacy → Accessibility for this Debug build.
    public func openAccessibilitySettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.Settings.PrivacySecurity.extension"
        ]
        for candidate in candidates {
            if let url = URL(string: candidate), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    /// Pure string splice used by the Accessibility path — exposed for tests.
    public static func splicing(
        current: String,
        utf16Location: Int,
        utf16Length: Int,
        insertion: String
    ) -> (value: String, caretUTF16Location: Int)? {
        let nsCurrent = current as NSString
        let length = nsCurrent.length
        guard utf16Location >= 0,
              utf16Length >= 0,
              utf16Location <= length,
              utf16Location + utf16Length <= length
        else {
            return nil
        }

        let before = nsCurrent.substring(to: utf16Location)
        let after = nsCurrent.substring(from: utf16Location + utf16Length)
        let insertedUTF16Length = (insertion as NSString).length
        return (before + insertion + after, utf16Location + insertedUTF16Length)
    }

    // MARK: - Target activation

    @MainActor private func activateTargetIfNeeded(_ targetApp: NSRunningApplication) async -> Bool {
        // Never leave LocalFlow/Settings as the paste target.
        resignLocalFlowKeyWindows()

        guard !targetApp.isTerminated else { return false }
        let pid = targetApp.processIdentifier
        if isFrontmost(pid) { return true }
        targetApp.activate()

        for _ in 0..<25 {
            if isFrontmost(pid) { return true }
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return false }
        }
        return isFrontmost(pid)
    }

    @MainActor private func resignLocalFlowKeyWindows() {
        for window in NSApp.windows where window.isVisible && window.canBecomeKey {
            if window.isKeyWindow { window.resignKey() }
            if window.isMainWindow { window.resignMain() }
        }
    }

    private func waitForModifiersToClear() async -> Bool {
        for _ in 0..<60 {
            let flags = CGEventSource.flagsState(.combinedSessionState)
            let blockers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn]
            if flags.intersection(blockers).isEmpty {
                return !Task.isCancelled
            }
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return false }
        }
        return false
    }

    // MARK: - Accessibility

    private func insertViaAccessibility(_ text: String, into element: AXUIElement) -> Bool {
        let role = axString(element, attribute: kAXRoleAttribute as String)
        let textRoles: Set<String> = [kAXTextFieldRole as String, kAXTextAreaRole as String]
        // Still attempt AX on unknown roles, but require a verified value change.

        let before = axString(element, attribute: kAXValueAttribute as String)

        if AXUIElementSetAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            text as CFString
        ) == .success {
            let after = axString(element, attribute: kAXValueAttribute as String)
            // Notes / VS Code / Google Docs often report success without changing value.
            if let before, let after, after != before, after.contains(text) || after.hasSuffix(text) {
                return true
            }
            if before == nil, let after, after.contains(text) {
                return true
            }
        }

        if let role, textRoles.contains(role), insertBySplicingValue(into: element, text: text) {
            let after = axString(element, attribute: kAXValueAttribute as String)
            if let after, after.contains(text) {
                return true
            }
        }

        return false
    }

    private func focusedElement(preferredPID: pid_t?) -> AXUIElement? {
        // Prefer system-wide focus — more accurate than frontmost app alone.
        let systemWide = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        if AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focused
        ) == .success, let element = Self.axElement(focused) {
            if preferredPID == nil { return element }
            var pid: pid_t = 0
            if AXUIElementGetPid(element, &pid) == .success, pid == preferredPID { return element }
        }
        guard let pid = preferredPID ?? NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        return focusedElement(in: pid)
    }

    @MainActor
    public func focusedWebDomain(in target: NSRunningApplication?) -> String? {
        guard let target,
              ["com.google.Chrome", "com.apple.Safari", "com.microsoft.edgemac", "org.mozilla.firefox", "com.brave.Browser"]
                  .contains(target.bundleIdentifier ?? ""),
              isFrontmost(target.processIdentifier),
              isAccessibilityTrusted(),
              var element = focusedElement(preferredPID: target.processIdentifier) else { return nil }

        // Use the document containing the focused field. Browser chrome and other tabs stay out of scope.
        var document: AXUIElement?
        for _ in 0..<24 {
            if axString(element, attribute: kAXRoleAttribute) == "AXWebArea" {
                document = element
            }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parent) == .success,
                  let next = Self.axElement(parent), next != element else { break }
            element = next
        }
        guard let document, isFrontmost(target.processIdentifier) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(document, kAXURLAttribute as CFString, &value) == .success,
              let url = (value as? URL) ?? (value as? String).flatMap({ URL(string: $0) }),
              url.scheme == "https" else { return nil }
        return url.host
    }

    /// The focused field's full text, for learning corrections. Nil for password fields,
    /// fields that don't expose their value (many Electron editors), or very large documents.
    public func focusedFieldText(preferredPID: pid_t?) -> (element: AXUIElement, text: String)? {
        guard isAccessibilityTrusted(prompt: false),
              let element = focusedElement(preferredPID: preferredPID),
              !Self.isSecureTextField(element) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
              let text = value as? String, text.utf16.count <= 50_000 else { return nil }
        return (element, text)
    }

    private static func isSecureTextField(_ element: AXUIElement) -> Bool {
        var subrole: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) == .success else { return false }
        return (subrole as? String) == (kAXSecureTextFieldSubrole as String)
    }

    private func isFrontmost(_ pid: pid_t) -> Bool {
        pid != ProcessInfo.processInfo.processIdentifier
            && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    private func canPaste(in pid: pid_t) -> Bool {
        guard isFrontmost(pid), !IsSecureEventInputEnabled() else { return false }
        if let focused = focusedElement(preferredPID: pid), Self.isSecureTextField(focused) { return false }
        return isFrontmost(pid)
    }

    private func focusedElement(in pid: pid_t) -> AXUIElement? {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.15)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focused) == .success else { return nil }
        return Self.axElement(focused)
    }

    private func focusedWindow(in pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success else { return nil }
        return Self.axElement(window)
    }

    private func selectionHasSameFocus(_ snapshot: SelectedTextSnapshot) -> Bool {
        let pid = snapshot.processIdentifier
        return isFrontmost(pid)
            && (snapshot.window == nil || focusedWindow(in: pid) == snapshot.window)
            && (snapshot.element == nil || focusedElement(preferredPID: pid) == snapshot.element)
    }

    private func selectedText(from element: AXUIElement) -> String? {
        var selectedValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selectedValue) == .success,
              let text = selectedValue as? String else { return nil }
        return text
    }

    private func selectedRange(from element: AXUIElement) -> NSRange? {
        guard let range = selectedUTF16Range(of: element) else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    /// Checked CF bridge: AX attributes are untyped, so verify before treating one as an element.
    private static func axElement(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private struct PasteboardSnapshot {
        let items: [NSPasteboardItem]

        init(_ pasteboard: NSPasteboard) {
            items = (pasteboard.pasteboardItems ?? []).map { source in
                let item = NSPasteboardItem()
                for type in source.types {
                    if let data = source.data(forType: type) { item.setData(data, forType: type) }
                }
                return item
            }
        }

        func restore(to pasteboard: NSPasteboard) {
            pasteboard.clearContents()
            if !items.isEmpty { pasteboard.writeObjects(items) }
        }
    }

    @MainActor private func captureSelectionViaClipboard(from app: NSRunningApplication) async -> SelectedTextCaptureResult {
        let pid = app.processIdentifier
        // Carbon reports Option+1/2 on key-down. Wait for the physical Option key to be
        // released so the synthetic copy is ⌘C rather than an unintended ⌥⌘C chord.
        guard await waitForModifiersToClear(), canPaste(in: pid) else { return .unsupported }

        let element = focusedElement(preferredPID: pid)
        let window = focusedWindow(in: pid)
        let pasteboard = NSPasteboard.general
        let snapshot = originalContents(of: pasteboard)
        let initialChangeCount = pasteboard.changeCount
        guard isFrontmost(pid) else { return .unsupported }
        do { try postCommandC() } catch { return .failed("Could not copy the selected text.") }

        for _ in 0..<12 {
            do { try await Task.sleep(for: .milliseconds(25)) } catch { return .unsupported }
            let copiedChangeCount = pasteboard.changeCount
            guard copiedChangeCount != initialChangeCount else { continue }
            guard isFrontmost(pid), element == focusedElement(preferredPID: pid), window == focusedWindow(in: pid)
            else { return .unsupported }
            guard let text = pasteboard.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                if pasteboard.changeCount == copiedChangeCount { snapshot.restore(to: pasteboard) }
                return .noSelection
            }
            // Restore only the clipboard state created by our own copy transaction. If its
            // change count has moved again, another user/app action owns the clipboard now.
            if pasteboard.changeCount == copiedChangeCount { snapshot.restore(to: pasteboard) }
            return .captured(SelectedTextSnapshot(
                processIdentifier: app.processIdentifier,
                bundleIdentifier: app.bundleIdentifier,
                text: text,
                range: nil,
                method: .clipboard, element: element, window: window
            ))
        }
        return .noSelection
    }

    private func insertBySplicingValue(into element: AXUIElement, text: String) -> Bool {
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            kAXValueAttribute as CFString,
            &valueRef
        ) == .success,
              let current = valueRef as? String
        else {
            return false
        }

        let range = selectedUTF16Range(of: element) ?? CFRange(location: (current as NSString).length, length: 0)
        guard let spliced = Self.splicing(
            current: current,
            utf16Location: range.location,
            utf16Length: range.length,
            insertion: text
        ) else {
            return false
        }

        guard AXUIElementSetAttributeValue(
            element,
            kAXValueAttribute as CFString,
            spliced.value as CFString
        ) == .success else {
            return false
        }

        var caret = CFRange(location: spliced.caretUTF16Location, length: 0)
        if let axRange = AXValueCreate(.cfRange, &caret) {
            _ = AXUIElementSetAttributeValue(
                element,
                kAXSelectedTextRangeAttribute as CFString,
                axRange
            )
        }
        return true
    }

    private func selectedUTF16Range(of element: AXUIElement) -> CFRange? {
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeRef
        ) == .success,
              let rangeRef, CFGetTypeID(rangeRef) == AXValueGetTypeID()
        else {
            return nil
        }

        var range = CFRange(location: 0, length: 0)
        guard AXValueGetValue(rangeRef as! AXValue, .cfRange, &range) else {
            return nil
        }
        return range
    }

    private func axString(_ element: AXUIElement, attribute: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else {
            return nil
        }
        return ref as? String
    }

    // MARK: - Clipboard fallback

    private struct PasteTargetChanged: Error {}

    @MainActor private func originalContents(of pasteboard: NSPasteboard) -> PasteboardSnapshot {
        if let pendingPasteboardRestore, pendingPasteboardRestore.changeCount == pasteboard.changeCount {
            return pendingPasteboardRestore.snapshot
        }
        return PasteboardSnapshot(pasteboard)
    }

    @MainActor private func paste(_ text: String, into pid: pid_t, validating: () -> Bool = { true }) throws {
        let pasteboard = NSPasteboard.general
        let snapshot = originalContents(of: pasteboard)
        try Task.checkCancellation()
        guard isFrontmost(pid), !IsSecureEventInputEnabled() else { throw PasteTargetChanged() }

        // Avoid clearContents() — it races paste. Transient/concealed markers (nspasteboard.org)
        // keep dictated text out of clipboard-manager history.
        let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        pasteboard.declareTypes([.string, transient, concealed], owner: nil)
        guard pasteboard.setString(text, forType: .string) else {
            snapshot.restore(to: pasteboard)
            throw LocalFlowError.textInjectionFailed
        }
        pasteboard.setData(Data(), forType: transient)
        pasteboard.setData(Data(), forType: concealed)
        let ownChangeCount = pasteboard.changeCount

        do {
            guard validating(), canPaste(in: pid), pasteboard.changeCount == ownChangeCount
            else { throw PasteTargetChanged() }
            try postCommandV()
        } catch {
            if pasteboard.changeCount == ownChangeCount { snapshot.restore(to: pasteboard) }
            throw error
        }

        // Restore the full previous clipboard once paste has consumed ours, unless the
        // user or another app has written to the clipboard since.
        pendingPasteboardRestore = (snapshot, ownChangeCount)
        Task { @MainActor [self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard pendingPasteboardRestore?.changeCount == ownChangeCount else { return }
            pendingPasteboardRestore = nil
            if NSPasteboard.general.changeCount == ownChangeCount { snapshot.restore(to: NSPasteboard.general) }
        }
    }

    private func postCommandV() throws {
        // hidSystemState + annotated session tap: cghidEventTap is silently dropped
        // for synthetic events on newer macOS builds unless the app is specially entitled.
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw LocalFlowError.textInjectionFailed
        }
        source.localEventsSuppressionInterval = 0

        let keyCode = Self.commandKeyCode(for: "v", fallback: kVK_ANSI_V)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else {
            throw LocalFlowError.textInjectionFailed
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cgAnnotatedSessionEventTap)
        keyUp.post(tap: .cgAnnotatedSessionEventTap)
    }

    private func postCommandC() throws {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: Self.commandKeyCode(for: "c", fallback: kVK_ANSI_C), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: Self.commandKeyCode(for: "c", fallback: kVK_ANSI_C), keyDown: false)
        else { throw LocalFlowError.textInjectionFailed }
        source.localEventsSuppressionInterval = 0
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cgAnnotatedSessionEventTap)
        up.post(tap: .cgAnnotatedSessionEventTap)
    }

    private func postSelectAll() throws {
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw LocalFlowError.textInjectionFailed
        }
        source.localEventsSuppressionInterval = 0

        let keyCode = Self.commandKeyCode(for: "a", fallback: kVK_ANSI_A)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else {
            throw LocalFlowError.textInjectionFailed
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cgAnnotatedSessionEventTap)
        keyUp.post(tap: .cgAnnotatedSessionEventTap)
    }

    /// The key that types `character` with ⌘ held in the active layout, so ⌘V is still paste on
    /// Dvorak, Colemak, AZERTY, etc. "Dvorak – QWERTY ⌘" resolves to QWERTY positions because ⌘ is applied.
    public static func commandKeyCode(for character: Character, fallback: Int) -> CGKeyCode {
        // TIS input-source APIs must run on the main thread.
        let lookup = { () -> CGKeyCode? in
            guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
                  let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
            let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
            return data.withUnsafeBytes { bytes -> CGKeyCode? in
                guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
                for code in 0..<128 {
                    var deadKeys: UInt32 = 0
                    var length = 0
                    var chars = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown),
                                                UInt32((cmdKey >> 8) & 0xFF), UInt32(LMGetKbdType()),
                                                OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, 4, &length, &chars)
                    if status == noErr, length == 1,
                       String(utf16CodeUnits: chars, count: 1).lowercased() == String(character) {
                        return CGKeyCode(code)
                    }
                }
                return nil
            }
        }
        let found = Thread.isMainThread ? lookup() : DispatchQueue.main.sync(execute: lookup)
        return found ?? CGKeyCode(fallback)
    }
}

extension TextInjection: SelectedTextCapturing, SelectedTextReplacing {}
