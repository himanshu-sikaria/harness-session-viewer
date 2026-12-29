import Carbon
import Foundation

/// A shortcut that works in any app. A registered one needs no permission, unlike watching the keyboard.
@MainActor final class HotKey {
    enum Name: UInt32 {
        case hideAll = 1, jump
        fileprivate var letter: Int { self == .hideAll ? kVK_ANSI_L : kVK_ANSI_J }
    }
    private static let signature = OSType(0x4C45_4E44)   // "LEND"
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let name: Name
    private let onPress: () -> Void
    /// False when another app already has the shortcut.
    private(set) var works = false

    /// Control-Option and the name's letter.
    init(_ name: Name, onPress: @escaping () -> Void) {
        self.name = name
        self.onPress = onPress
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return noErr }
            let me = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
            var pressed = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            // Every shortcut's handler hears about every press.
            guard me.answers(pressed) else { return OSStatus(eventNotHandledErr) }
            DispatchQueue.main.async { me.onPress() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        let id = EventHotKeyID(signature: Self.signature, id: name.rawValue)
        works = RegisterEventHotKey(UInt32(name.letter), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &key) == noErr
    }

    nonisolated private func answers(_ pressed: EventHotKeyID) -> Bool { pressed.signature == OSType(0x4C45_4E44) && pressed.id == name.rawValue }
}
