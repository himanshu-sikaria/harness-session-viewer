import Carbon
import Foundation

/// Control-Option-L from any app. A registered shortcut needs no permission, unlike watching the keyboard.
@MainActor final class HotKey {
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    fileprivate let onPress: () -> Void
    /// False when another app already has the shortcut.
    private(set) var works = false

    init(onPress: @escaping () -> Void) {
        self.onPress = onPress
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return noErr }
            let me = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { me.onPress() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        let id = EventHotKeyID(signature: OSType(0x4C45_4E44), id: 1)   // "LEND"
        works = RegisterEventHotKey(UInt32(kVK_ANSI_L), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &key) == noErr
    }
}
