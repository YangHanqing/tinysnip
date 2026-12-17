import AppKit
import Carbon.HIToolbox
import Observation

/// The global screenshot shortcut through Carbon's RegisterEventHotKey: needs no permission and the
/// key press is not passed on to the frontmost app.
@MainActor
@Observable
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    typealias Registration = (Shortcut, UInt32) -> (() -> Void)?
    typealias RetryAction = @MainActor @Sendable () -> Void
    typealias RetryScheduler = (@escaping RetryAction) -> (() -> Void)

    /// The saved shortcut the system refused (another app holds it).
    private(set) var conflict: Shortcut?
    @ObservationIgnored var action: (() -> Void)?

    private struct Installed {
        var shortcut: Shortcut
        let eventID: UInt32
        let unregister: () -> Void
    }

    @ObservationIgnored private let registrar: Registration?
    @ObservationIgnored private let scheduleRetry: RetryScheduler?
    @ObservationIgnored private var installed: Installed?
    @ObservationIgnored private var handlerRef: EventHandlerRef?
    @ObservationIgnored private var stopRetry: (() -> Void)?
    @ObservationIgnored private var retryGeneration: UInt64 = 0
    @ObservationIgnored private var nextEventID: UInt32 = 0

    init(registrar: Registration? = nil, scheduleRetry: RetryScheduler? = nil) {
        self.registrar = registrar
        self.scheduleRetry = scheduleRetry
    }

    /// Attempt a change without sacrificing a working binding or its retry on failure.
    @discardableResult
    func register(_ shortcut: Shortcut) -> Bool {
        if let current = installed,
           current.shortcut.keyCode == shortcut.keyCode,
           current.shortcut.modifiers == shortcut.modifiers {
            // A keyboard layout change may change just the display label.
            installed?.shortcut = shortcut
            cancelRetry()
            return true
        }

        nextEventID &+= 1
        let eventID = nextEventID
        let release: (() -> Void)?
        if let registrar {
            release = registrar(shortcut, eventID)
        } else {
            release = registerWithCarbon(shortcut, eventID: eventID)
        }
        guard let release else { return false }

        // Different event IDs let Carbon reserve the replacement before relinquishing
        // the old key. Failed attempts leave existing registrations and retries intact.
        let previous = installed
        installed = Installed(shortcut: shortcut, eventID: eventID, unregister: release)
        cancelRetry()
        previous?.unregister()
        return true
    }

    /// Used for the saved preference at startup and when leaving shortcut recording.
    @discardableResult
    func registerKeepingRetry(_ shortcut: Shortcut) -> Bool {
        if register(shortcut) { return true }

        cancelRetry()
        conflict = shortcut
        let generation = retryGeneration
        let tick: RetryAction = { [weak self] in
            guard let self, self.retryGeneration == generation,
                  self.conflict == shortcut else { return }
            _ = self.register(shortcut)
        }
        if let scheduleRetry {
            stopRetry = scheduleRetry(tick)
        } else {
            let timer = Timer(timeInterval: 5, repeats: true) { _ in
                MainActor.assumeIsolated { tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            stopRetry = { timer.invalidate() }
        }
        return false
    }

    /// While recording a new shortcut nothing is registered and nothing is retried.
    func pause() {
        cancelRetry()
        let previous = installed
        installed = nil
        previous?.unregister()
    }

    func receiveHotKey(eventID: UInt32) {
        // A pressed event can already be queued when a binding is replaced.
        guard installed?.eventID == eventID else { return }
        action?()
    }

    private func cancelRetry() {
        retryGeneration &+= 1
        stopRetry?()
        stopRetry = nil
        conflict = nil
    }

    private func registerWithCarbon(_ shortcut: Shortcut, eventID: UInt32) -> (() -> Void)? {
        guard installHandler() else { return nil }
        let id = EventHotKeyID(signature: OSType(0x5453_4E50), id: eventID) // 'TSNP'
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return nil }
        return { _ = UnregisterEventHotKey(ref) }
    }

    private func installHandler() -> Bool {
        if handlerRef != nil { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &id
            )
            guard status == noErr, id.signature == OSType(0x5453_4E50) else { return OSStatus(eventNotHandledErr) }
            let eventID = id.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated { HotKeyCenter.shared.receiveHotKey(eventID: eventID) }
            }
            return noErr
        }, 1, &spec, nil, &handlerRef)
        return status == noErr
    }
}

enum KeyNames {
    private static let special: [Int: String] = [
        kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: "Space", kVK_Delete: "⌫", kVK_Escape: "⎋",
        kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18",
        kVK_F19: "F19", kVK_F20: "F20",
    ]

    static func isFunctionKey(_ keyCode: UInt16) -> Bool {
        (special[Int(keyCode)] ?? "").hasPrefix("F")
    }

    /// The key's label in the current keyboard layout, without modifiers (so ⇧2 shows "2", not "@").
    static func label(for keyCode: UInt16) -> String {
        if let name = special[Int(keyCode)] { return name }
        guard let layout = currentLayout() else { return "?" }
        return translate(keyCode, modifiers: 0, in: layout)?.uppercased() ?? "?"
    }

    private static func currentLayout() -> Data? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        return Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
    }

    private static func translate(_ keyCode: UInt16, modifiers: UInt32, in layoutData: Data) -> String? {
        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = layoutData.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), (modifiers >> 8) & 0xFF, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: length)
    }

    /// ⌘ plus one of these is an editing or window command every app relies on.
    static func isReservedByEveryApp(keyCode: UInt16, modifiers: UInt32) -> Bool {
        guard modifiers == UInt32(cmdKey) else { return false }
        let reserved: Set<Int> = [kVK_ANSI_A, kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_Z, kVK_ANSI_Q,
                                  kVK_ANSI_W, kVK_ANSI_S, kVK_ANSI_H, kVK_ANSI_M, kVK_Tab, kVK_Space]
        return reserved.contains(Int(keyCode))
    }

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        return m
    }
}
