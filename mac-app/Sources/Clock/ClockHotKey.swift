import Foundation
import Carbon
import AppKit

/// Global keyboard shortcut to toggle the Clock panel, via Carbon
/// `RegisterEventHotKey` (no Accessibility/Input-Monitoring permission needed).
@MainActor
final class ClockHotKey {
    static let shared = ClockHotKey()

    /// Carbon hotkey ID for the clock toggle.
    private let hotKeyID = EventHotKeyID(signature: OSType("CLKH".fourCharCodeValue), id: 1)
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private var handlerInstalled = false

    /// Currently registered (keyCode, carbonModifiers). 0/0 = unset.
    private(set) var keyCode: UInt32 = 0
    private(set) var modifiers: UInt32 = 0

    var onToggle: (() -> Void)?

    private init() {
        installHandlerOnce()
        // Restore persisted hotkey.
        let kc = UInt32(UserDefaults.standard.integer(forKey: "clock.hotkey.code"))
        let mods = UInt32(UserDefaults.standard.integer(forKey: "clock.hotkey.mods"))
        if kc != 0 { register(keyCode: kc, modifiers: mods) }
    }

    /// Register (or re-register) the global hotkey. Pass 0/0 to clear.
    func register(keyCode: UInt32, modifiers: UInt32) {
        unregister()
        guard keyCode != 0 else {
            self.keyCode = 0; self.modifiers = 0
            UserDefaults.standard.set(0, forKey: "clock.hotkey.code")
            UserDefaults.standard.set(0, forKey: "clock.hotkey.mods")
            return
        }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID,
                                       GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref = ref else { return }
        hotKeyRef = ref
        self.keyCode = keyCode
        self.modifiers = modifiers
        UserDefaults.standard.set(Int(keyCode), forKey: "clock.hotkey.code")
        UserDefaults.standard.set(Int(modifiers), forKey: "clock.hotkey.mods")
    }

    func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }

    private func installHandlerOnce() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event = event, let userData = userData else { return noErr }
            var hotKeyID = EventHotKeyID()
            let err = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                        EventParamType(typeEventHotKeyID), nil,
                                        MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard err == noErr else { return noErr }
            if hotKeyID.signature == OSType("CLKH".fourCharCodeValue) {
                let hk = Unmanaged<ClockHotKey>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in hk.onToggle?() }
            }
            return noErr
        }, 1, &spec, selfPtr, &eventHandler)
    }
}

private extension String {
    var fourCharCodeValue: FourCharCode {
        var result: FourCharCode = 0
        for char in utf8 {
            result = (result << 8) + FourCharCode(char)
        }
        return result
    }
}
