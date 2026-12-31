import AppKit
import Carbon

@MainActor
final class Shortcut {
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let trigger: () -> Void
    private static let codes: [Int] = [
        kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F,
        kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L,
        kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R,
        kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X,
        kVK_ANSI_Y, kVK_ANSI_Z,
    ]

    init(trigger: @escaping () -> Void) {
        self.trigger = trigger
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                var id = EventHotKeyID()
                guard let event, let context,
                    GetEventParameter(
                        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                        nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                    id.signature == 0x5355_5949 && id.id == 1
                else { return OSStatus(eventNotHandledErr) }
                let owner = Unmanaged<Shortcut>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { owner.trigger() }
                return noErr
            }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func set(_ letter: String) -> Bool {
        if let key {
            UnregisterEventHotKey(key)
            self.key = nil
        }
        guard let ascii = letter.utf8.first, (65...90).contains(ascii), handler != nil else { return false }
        let id = EventHotKeyID(signature: 0x5355_5949, id: 1)
        let code = UInt32(Self.codes[Int(ascii) - 65])
        return RegisterEventHotKey(code, UInt32(optionKey | shiftKey), id, GetApplicationEventTarget(), 0, &key)
            == noErr
    }

    deinit {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
    }
}
