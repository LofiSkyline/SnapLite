import Carbon
import Combine
import Foundation

@MainActor
protocol HotKeyRegistering {
    func register(_ shortcut: HotKeyShortcut, shared: Bool) throws -> UInt32
    func unregister(_ id: UInt32)
}

enum HotKeyRegistrationError: LocalizedError {
    case occupied(HotKeyShortcut)
    case failed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .occupied(let shortcut): "无法独占 \(shortcut.label)，已有其他注册。"
        case .failed(let status): "系统无法注册快捷键（错误码 \(status)）。"
        }
    }
}

private let hotKeySignature: OSType = 0x534C_4954 // 'SLIT'

private let carbonHotKeyCallback: EventHandlerUPP = { _, event, _ in
    guard let event else { return OSStatus(eventNotHandledErr) }
    var key = EventHotKeyID()
    let status = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
        nil, MemoryLayout<EventHotKeyID>.size, nil, &key
    )
    guard status == noErr, key.signature == hotKeySignature else { return OSStatus(eventNotHandledErr) }
    let id = key.id
    Task { @MainActor in HotKeyManager.shared.dispatch(id) }
    return noErr
}

@MainActor
private final class CarbonHotKeyRegistrar: HotKeyRegistering {
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var nextID: UInt32 = 0
    private var handler: EventHandlerRef?

    func register(_ shortcut: HotKeyShortcut, shared: Bool) throws -> UInt32 {
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), carbonHotKeyCallback, 1, &type, nil, &handler)
            guard status == noErr else { throw HotKeyRegistrationError.failed(status) }
        }
        nextID &+= 1
        let key = EventHotKeyID(signature: hotKeySignature, id: nextID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.keyCode, shortcut.modifiers, key, GetApplicationEventTarget(),
            shared ? 0 : OptionBits(kEventHotKeyExclusive), &ref
        )
        guard status == noErr, let ref else {
            removeHandlerIfUnused()
            if status == eventHotKeyExistsErr { throw HotKeyRegistrationError.occupied(shortcut) }
            throw HotKeyRegistrationError.failed(status)
        }
        refs[nextID] = ref
        return nextID
    }

    func unregister(_ id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        removeHandlerIfUnused()
    }

    private func removeHandlerIfUnused() {
        if refs.isEmpty, let handler {
            RemoveEventHandler(handler)
            self.handler = nil
        }
    }
}

private struct ShortcutError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
final class HotKeyManager: ObservableObject {
    static let shared = HotKeyManager(defaults: .standard, registrar: CarbonHotKeyRegistrar())

    private struct Binding: Codable {
        let actionID: UInt32
        let shortcut: HotKeyShortcut? // nil is an explicit opt-out
        let shared: Bool? // absent in preferences saved before shared verification
    }

    private static let preferenceKey = "SnapLite.globalShortcuts.v1"
    private static var original: [GlobalHotKeyAction: HotKeyShortcut] {
        Dictionary(uniqueKeysWithValues: GlobalHotKeyAction.allCases.map { ($0, $0.defaultShortcut) })
    }

    @Published private(set) var shortcuts: [GlobalHotKeyAction: HotKeyShortcut]
    @Published private(set) var unavailable = Set<GlobalHotKeyAction>()
    @Published private(set) var sharedActions = Set<GlobalHotKeyAction>()
    private let defaults: UserDefaults
    private let registrar: any HotKeyRegistering
    private var active: [HotKeyShortcut: UInt32] = [:]
    private var handler: (@MainActor (GlobalHotKeyAction) -> Void)?
    private var trial: (id: UInt32, shortcut: HotKeyShortcut, verified: () -> Void)?

    // Carbon intercepts registered combinations before a local key-down monitor sees them.
    var recordingHandler: ((HotKeyShortcut) -> Void)?

    init(defaults: UserDefaults, registrar: any HotKeyRegistering) {
        self.defaults = defaults
        self.registrar = registrar
        var configured = Self.original
        var shared = Set<GlobalHotKeyAction>()
        if let data = defaults.data(forKey: Self.preferenceKey),
           let saved = try? JSONDecoder().decode([Binding].self, from: data) {
            // Do not claim an existing custom combination when adding a new action.
            if !saved.contains(where: { $0.actionID == GlobalHotKeyAction.fullScreen.rawValue }),
               saved.contains(where: { $0.shortcut == GlobalHotKeyAction.fullScreen.defaultShortcut }) {
                configured[.fullScreen] = nil
            }
            for binding in saved {
                guard let action = GlobalHotKeyAction(rawValue: binding.actionID),
                      binding.shortcut?.validationError == nil else { continue }
                configured[action] = binding.shortcut
                if binding.shared == true, binding.shortcut != nil { shared.insert(action) }
            }
        }
        let valid = Set(configured.values).count == configured.count
        shortcuts = valid ? configured : Self.original
        sharedActions = valid ? shared : []
    }

    func registerAll(handler: @escaping @MainActor (GlobalHotKeyAction) -> Void) {
        unregisterAll()
        self.handler = handler
        for (action, shortcut) in shortcuts {
            do {
                active[shortcut] = try registrar.register(shortcut, shared: false)
                sharedActions.remove(action)
            } catch HotKeyRegistrationError.occupied where sharedActions.contains(action) {
                if let token = try? registrar.register(shortcut, shared: true) {
                    active[shortcut] = token
                } else {
                    unavailable.insert(action)
                }
            } catch {
                unavailable.insert(action)
            }
        }
    }

    func unregisterAll() {
        cancelTrial()
        active.values.forEach { registrar.unregister($0) }
        active.removeAll()
        unavailable.removeAll()
        recordingHandler = nil
        handler = nil
    }

    func dispatch(_ id: UInt32) {
        if let trial, id == trial.id {
            trial.verified()
            return
        }
        guard let (action, shortcut) = shortcuts.first(where: { active[$0.value] == id }) else { return }
        if let recordingHandler {
            recordingHandler(shortcut)
        } else {
            handler?(action)
        }
    }

    // A nonexclusive Carbon registration may succeed without delivering events.
    // Do not replace the working binding until its candidate actually fires.
    func trySharing(_ shortcut: HotKeyShortcut, verified: @escaping () -> Void) throws {
        cancelTrial()
        let id = try registrar.register(shortcut, shared: true)
        trial = (id, shortcut, verified)
    }

    func cancelTrial() {
        if let trial { registrar.unregister(trial.id) }
        trial = nil
    }

    func setShortcut(_ shortcut: HotKeyShortcut?, for action: GlobalHotKeyAction, verified: Bool = false) throws {
        if let shortcut {
            if let message = shortcut.validationError { throw ShortcutError(message: message) }
            if let owner = shortcuts.first(where: { $0.key != action && $0.value == shortcut })?.key {
                throw ShortcutError(message: "该快捷键已用于「\(owner.title)」，请换一个组合。")
            }
        }
        var updated = shortcuts
        updated[action] = shortcut
        var shared = sharedActions
        if verified {
            guard let trial, shortcut == trial.shortcut else { throw ShortcutError(message: "验证已过期，请重新录入。") }
            shared.insert(action)
        } else if shortcut != shortcuts[action] || unavailable.contains(action) {
            shared.remove(action)
        }
        try apply(updated, changing: [action], shared: shared)
    }

    func restoreDefaults() throws {
        try apply(Self.original, changing: Set(GlobalHotKeyAction.allCases), shared: [])
    }

    private func apply(_ updated: [GlobalHotKeyAction: HotKeyShortcut], changing actions: Set<GlobalHotKeyAction>,
                       shared: Set<GlobalHotKeyAction>) throws {
        let bindings = GlobalHotKeyAction.allCases.map {
            Binding(actionID: $0.rawValue, shortcut: updated[$0], shared: shared.contains($0) ? true : nil)
        }
        let encoded = try JSONEncoder().encode(bindings)

        // Acquire every new key before releasing any old one. A failed change
        // (including restoring a swapped pair) must leave the old setup intact.
        var additions: [HotKeyShortcut: UInt32] = [:]
        if handler != nil {
            for action in GlobalHotKeyAction.allCases where actions.contains(action) {
                guard let key = updated[action], active[key] == nil else { continue }
                do {
                    if let trial, trial.shortcut == key, shared.contains(action) {
                        additions[key] = trial.id
                    } else {
                        additions[key] = try registrar.register(key, shared: false)
                    }
                } catch {
                    additions.values.forEach { registrar.unregister($0) }
                    throw error
                }
            }
        }
        let keep = Set(updated.values)
        for (key, id) in active where !keep.contains(key) {
            registrar.unregister(id)
            active[key] = nil
        }
        active.merge(additions) { current, _ in current }
        if let trial, active[trial.shortcut] == trial.id { self.trial = nil }
        unavailable.subtract(actions)
        sharedActions = shared
        shortcuts = updated
        defaults.set(encoded, forKey: Self.preferenceKey)
    }
}
