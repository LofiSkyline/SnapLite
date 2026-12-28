import AppKit
import Carbon
import Foundation
import Testing
@testable import SnapLite

@MainActor
private final class TestHotKeyRegistrar: HotKeyRegistering {
    var blocked: Set<HotKeyShortcut> = []
    var blockedShared: Set<HotKeyShortcut> = []
    private(set) var sharedAttempts: [HotKeyShortcut] = []
    private(set) var active: [HotKeyShortcut: UInt32] = [:]
    private var nextID: UInt32 = 100

    func register(_ shortcut: HotKeyShortcut, shared: Bool) throws -> UInt32 {
        if shared { sharedAttempts.append(shortcut) }
        let denied = shared ? blockedShared : blocked
        guard !denied.contains(shortcut), active[shortcut] == nil else {
            throw HotKeyRegistrationError.occupied(shortcut)
        }
        nextID += 1
        active[shortcut] = nextID
        return nextID
    }

    func unregister(_ id: UInt32) {
        if let shortcut = active.first(where: { $0.value == id })?.key {
            active.removeValue(forKey: shortcut)
        }
    }
}

@Suite
@MainActor
struct HotKeyManagerTests {
    private let custom = HotKeyShortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(controlKey | optionKey))
    private let ctrl1 = HotKeyShortcut(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(controlKey))
    private let defaults = Dictionary(uniqueKeysWithValues: GlobalHotKeyAction.allCases.map { ($0, $0.defaultShortcut) })

    private func withManager(_ body: (HotKeyManager, TestHotKeyRegistrar, UserDefaults) throws -> Void) throws {
        let suite = "SnapLite.HotKeyTests.\(UUID().uuidString)"
        let preferences = try #require(UserDefaults(suiteName: suite))
        let registrar = TestHotKeyRegistrar()
        let manager = HotKeyManager(defaults: preferences, registrar: registrar)
        defer {
            manager.unregisterAll()
            preferences.removePersistentDomain(forName: suite)
        }
        try body(manager, registrar, preferences)
    }

    @Test func validDefaultsAndModifiers() {
        #expect(Set(defaults.values).count == GlobalHotKeyAction.allCases.count)
        for shortcut in defaults.values {
            #expect(shortcut.validationError == nil)
            #expect(!shortcut.label.isEmpty)
        }
        #expect(custom.label.contains("K"))
        #expect(custom.validationError == nil)
        #expect(HotKeyShortcut(keyCode: UInt32(kVK_F8), modifiers: 0).validationError == nil)
        #expect(HotKeyShortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: 0).validationError != nil)
        #expect(HotKeyShortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(shiftKey)).validationError != nil)
        #expect(HotKeyShortcut(keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(cmdKey)).validationError != nil)
    }

    @Test func newFullScreenActionDoesNotDiscardExistingAssignments() throws {
        try withManager { _, registrar, preferences in
            // A previous release with only five actions could already use ⇧⌘2.
            let oldSettings = """
            [{"actionID":1,"shortcut":{"keyCode":18,"modifiers":4096},"shared":true},
             {"actionID":2,"shortcut":{"keyCode":19,"modifiers":768}},
             {"actionID":3},{"actionID":4},{"actionID":5}]
            """
            preferences.set(Data(oldSettings.utf8), forKey: "SnapLite.globalShortcuts.v1")
            let updated = HotKeyManager(defaults: preferences, registrar: registrar)
            #expect(updated.shortcuts[.capture] == ctrl1)
            #expect(updated.sharedActions == [.capture])
            #expect(updated.shortcuts[.ocr] == GlobalHotKeyAction.fullScreen.defaultShortcut)
            #expect(updated.shortcuts[.fullScreen] == nil)
            #expect(updated.shortcuts[.scrollCapture] == nil)
        }
    }

    @Test func keyboardEventsUseThePhysicalKeyAndIgnoreCapsLock() throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.control, .option, .capsLock],
            timestamp: 0, windowNumber: 0, context: nil, characters: "˚", charactersIgnoringModifiers: "K",
            isARepeat: false, keyCode: UInt16(kVK_ANSI_K)
        ))
        #expect(HotKeyShortcut(event: event) == custom)
    }

    @Test func changesTakeEffectImmediatelyAndStaleEventsAreIgnored() throws {
        try withManager { manager, registrar, _ in
            var triggered: [GlobalHotKeyAction] = []
            manager.registerAll { triggered.append($0) }
            #expect(manager.shortcuts == defaults)
            let oldID = try #require(registrar.active[GlobalHotKeyAction.capture.defaultShortcut])
            try manager.setShortcut(custom, for: .capture)
            let newID = try #require(registrar.active[custom])
            manager.dispatch(oldID)
            manager.dispatch(newID)
            #expect(triggered == [.capture])

            try manager.setShortcut(nil, for: .capture)
            #expect(registrar.active[custom] == nil)
            manager.dispatch(newID)
            let otherID = try #require(registrar.active[GlobalHotKeyAction.ocr.defaultShortcut])
            manager.unregisterAll()
            manager.dispatch(otherID)
            #expect(registrar.active.isEmpty)
            #expect(triggered == [.capture])
        }
    }

    @Test func existingShortcutGoesToRecorderInsteadOfTriggeringCapture() throws {
        try withManager { manager, registrar, _ in
            var triggered: [GlobalHotKeyAction] = []
            var recorded: [HotKeyShortcut] = []
            manager.registerAll { triggered.append($0) }
            manager.recordingHandler = { recorded.append($0) }
            let shortcut = GlobalHotKeyAction.capture.defaultShortcut
            let id = try #require(registrar.active[shortcut])
            manager.dispatch(id)
            #expect(recorded == [shortcut])
            #expect(triggered.isEmpty)
            manager.recordingHandler = nil
            manager.dispatch(id)
            #expect(triggered == [.capture])
        }
    }

    @Test func editorCancelsAfterConflictWithoutChangingTheOriginal() throws {
        try withManager { manager, registrar, _ in
            var triggered: [GlobalHotKeyAction] = []
            manager.registerAll { triggered.append($0) }
            let editor = HotKeyEditor(manager: manager)
            let id = try #require(registrar.active[GlobalHotKeyAction.ocr.defaultShortcut])
            editor.toggle(.capture)
            manager.dispatch(id)
            #expect(editor.error != nil)
            #expect(editor.recording == .capture)
            #expect(triggered.isEmpty)
            editor.receive(HotKeyShortcut(keyCode: UInt32(kVK_Escape), modifiers: 0))
            #expect(editor.error == nil)
            #expect(editor.recording == nil)
            #expect(manager.shortcuts == defaults)
            manager.dispatch(id)
            #expect(triggered == [.ocr])
        }
    }

    @Test func editorCanSwitchRowsClearAndReset() throws {
        try withManager { manager, _, _ in
            manager.registerAll { _ in }
            let editor = HotKeyEditor(manager: manager)
            editor.toggle(.capture)
            editor.toggle(.scrollCapture)
            editor.receive(custom)
            #expect(manager.shortcuts[.capture] == defaults[.capture])
            #expect(manager.shortcuts[.scrollCapture] == custom)
            #expect(manager.recordingHandler == nil)
            editor.toggle(.scrollCapture)
            editor.receive(HotKeyShortcut(keyCode: UInt32(kVK_Delete), modifiers: 0))
            #expect(manager.shortcuts[.scrollCapture] == nil)
            #expect(editor.recording == nil)
            editor.reset()
            #expect(manager.shortcuts == defaults)
        }
    }

    @Test func sharedShortcutRequiresGlobalDeliveryAndSurvivesRelaunch() throws {
        try withManager { manager, registrar, preferences in
            registrar.blocked.insert(ctrl1)
            var triggered: [GlobalHotKeyAction] = []
            manager.registerAll { triggered.append($0) }
            let editor = HotKeyEditor(manager: manager)
            let original = GlobalHotKeyAction.capture.defaultShortcut
            let oldID = try #require(registrar.active[original])
            editor.toggle(.capture)
            editor.receive(ctrl1)
            let trial = try #require(registrar.active[ctrl1])
            #expect(editor.recording == .capture)
            #expect(registrar.active[original] == oldID)
            #expect(manager.sharedActions.isEmpty)

            // Seeing another local key-down doesn't prove that Carbon delivered the hotkey.
            editor.receive(ctrl1)
            #expect(manager.shortcuts == defaults)
            #expect(HotKeyManager(defaults: preferences, registrar: registrar).shortcuts == defaults)
            #expect(registrar.active[ctrl1] == trial)
            manager.dispatch(trial)
            #expect(editor.recording == nil)
            #expect(manager.shortcuts[.capture] == ctrl1)
            #expect(manager.sharedActions.contains(.capture))
            #expect(registrar.active[original] == nil)
            #expect(triggered.isEmpty)
            manager.dispatch(oldID)
            manager.dispatch(try #require(registrar.active[ctrl1]))
            #expect(triggered == [.capture])

            manager.unregisterAll()
            let next = HotKeyManager(defaults: preferences, registrar: registrar)
            next.registerAll { triggered.append($0) }
            defer { next.unregisterAll() }
            #expect(next.sharedActions.contains(.capture))
            #expect(next.shortcuts[.capture] == ctrl1)
            #expect(next.unavailable.isEmpty)
            next.dispatch(try #require(registrar.active[ctrl1]))
            #expect(triggered == [.capture, .capture])
            try next.restoreDefaults()
            #expect(next.sharedActions.isEmpty)
            #expect(next.shortcuts == defaults)
            #expect(registrar.active[ctrl1] == nil)
            #expect(HotKeyManager(defaults: preferences, registrar: registrar).sharedActions.isEmpty)
        }
    }

    @Test func cancellingAndChangingRowsReleaseUnverifiedShortcuts() throws {
        try withManager { manager, registrar, _ in
            registrar.blocked.insert(ctrl1)
            manager.registerAll { _ in Issue.record("Unexpected activation of unverified shortcut") }
            let editor = HotKeyEditor(manager: manager)
            editor.toggle(.capture)
            editor.receive(ctrl1)
            let first = try #require(registrar.active[ctrl1])
            editor.receive(HotKeyShortcut(keyCode: UInt32(kVK_Escape), modifiers: 0))
            #expect(editor.recording == nil)
            #expect(registrar.active[ctrl1] == nil)
            editor.toggle(.capture)
            editor.receive(ctrl1)
            let second = try #require(registrar.active[ctrl1])
            manager.dispatch(first)
            #expect(editor.recording == .capture)
            editor.toggle(.ocr)
            #expect(registrar.active[ctrl1] == nil)
            manager.dispatch(second)
            #expect(editor.recording == .ocr)
            #expect(manager.shortcuts == defaults)
            #expect(manager.sharedActions.isEmpty)
            #expect(Set(registrar.active.keys) == Set(defaults.values))
        }
    }

    @Test func sharedRegistrationNeverBypassesValidationAndMayBeUnavailable() throws {
        try withManager { manager, registrar, _ in
            manager.registerAll { _ in }
            let editor = HotKeyEditor(manager: manager)
            editor.toggle(.capture)
            editor.receive(GlobalHotKeyAction.ocr.defaultShortcut)
            editor.receive(HotKeyShortcut(keyCode: UInt32(kVK_ANSI_1), modifiers: 0))
            #expect(registrar.sharedAttempts.isEmpty)
            registrar.blocked.insert(ctrl1)
            registrar.blockedShared.insert(ctrl1)
            editor.receive(ctrl1)
            #expect(registrar.sharedAttempts == [ctrl1])
            #expect(editor.error != nil)
            #expect(manager.shortcuts == defaults)
            #expect(manager.sharedActions.isEmpty)
            #expect(Set(registrar.active.keys) == Set(defaults.values))
        }
    }

    @Test func customAndDisabledShortcutsSurviveRelaunch() throws {
        try withManager { manager, registrar, preferences in
            manager.registerAll { _ in }
            try manager.setShortcut(custom, for: .scrollCapture)
            try manager.setShortcut(nil, for: .pinClipboard)
            manager.unregisterAll()
            let next = HotKeyManager(defaults: preferences, registrar: registrar)
            next.registerAll { _ in }
            defer { next.unregisterAll() }
            #expect(next.shortcuts[.scrollCapture] == custom)
            #expect(next.shortcuts[.pinClipboard] == nil)
            #expect(Set(registrar.active.keys) == Set(next.shortcuts.values))
            #expect(next.unavailable.isEmpty)
        }
    }

    @Test func invalidDuplicateAndOccupiedBindingsLeaveCurrentShortcutIntact() throws {
        try withManager { manager, registrar, preferences in
            manager.registerAll { _ in }
            registrar.blocked.insert(custom)
            let invalid = HotKeyShortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: 0)
            for shortcut in [invalid, GlobalHotKeyAction.ocr.defaultShortcut, custom] {
                #expect(throws: (any Error).self) {
                    try manager.setShortcut(shortcut, for: .capture)
                }
                #expect(manager.shortcuts == defaults)
                #expect(manager.unavailable.isEmpty)
                #expect(Set(registrar.active.keys) == Set(defaults.values))
            }
            #expect(HotKeyManager(defaults: preferences, registrar: registrar).shortcuts == defaults)
        }
    }

    @Test func unavailableAtLaunchCanBeReassigned() throws {
        try withManager { manager, registrar, _ in
            registrar.blocked.insert(GlobalHotKeyAction.recordRegion.defaultShortcut)
            manager.registerAll { _ in }
            #expect(manager.unavailable == [.recordRegion])
            #expect(manager.shortcuts == defaults)
            #expect(registrar.active.count == defaults.count - 1)
            try manager.setShortcut(custom, for: .recordRegion)
            #expect(manager.unavailable.isEmpty)
            #expect(registrar.active[custom] != nil)
        }
    }

    @Test func restoringDefaultsIsAtomicAndPersists() throws {
        try withManager { manager, registrar, preferences in
            manager.registerAll { _ in }
            try manager.setShortcut(custom, for: .capture)
            // Reuse the freed combination for another action before resetting.
            try manager.setShortcut(GlobalHotKeyAction.capture.defaultShortcut, for: .ocr)
            try manager.setShortcut(nil, for: .scrollCapture)
            let previous = manager.shortcuts
            registrar.blocked.insert(GlobalHotKeyAction.scrollCapture.defaultShortcut)
            #expect(throws: (any Error).self) { try manager.restoreDefaults() }
            #expect(manager.shortcuts == previous)
            #expect(Set(registrar.active.keys) == Set(previous.values))
            #expect(HotKeyManager(defaults: preferences, registrar: registrar).shortcuts == previous)

            registrar.blocked.removeAll()
            try manager.restoreDefaults()
            #expect(manager.shortcuts == defaults)
            #expect(Set(registrar.active.keys) == Set(defaults.values))
            #expect(HotKeyManager(defaults: preferences, registrar: registrar).shortcuts == defaults)
        }
    }
}
