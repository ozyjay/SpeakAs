import Carbon
import OSLog

struct ShortcutPress {
    private var isDown = false

    mutating func shouldToggle(kind: UInt32) -> Bool {
        switch kind {
        case UInt32(kEventHotKeyReleased):
            isDown = false
            return false
        case UInt32(kEventHotKeyPressed):
            guard !isDown else { return false }
            isDown = true
            return true
        default:
            return false
        }
    }
}

@MainActor
final class GlobalShortcut {
    static let label = "Control–Shift–Command–Space"
    private static let identifier = EventHotKeyID(signature: 0x53706B41, id: 1) // SpkA
    private var registration: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var press = ShortcutPress()
    private let onPress: () -> Void

    init(onPress: @escaping () -> Void) {
        self.onPress = onPress
    }

    func register() -> OSStatus {
        guard registration == nil else { return noErr }
        let target = GetApplicationEventTarget()
        let events = [
            EventTypeSpec(eventClass: UInt32(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: UInt32(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let result = InstallEventHandler(target, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            let shortcut = Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue()
            return MainActor.assumeIsolated { shortcut.handle(event) }
        }, events.count, events, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard result == noErr else { return result }

        let status = RegisterEventHotKey(
            UInt32(kVK_Space), UInt32(controlKey | shiftKey | cmdKey), Self.identifier,
            target, UInt32(kEventHotKeyExclusive), &registration
        )
        if status != noErr { unregister() }
        return status
    }

    func unregister() {
        if let registration { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
        registration = nil
        handler = nil
        press = ShortcutPress()
    }

    private func handle(_ event: EventRef) -> OSStatus {
        var id = EventHotKeyID()
        let status = GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
            nil, MemoryLayout<EventHotKeyID>.size, nil, &id
        )
        guard status == noErr, id.signature == Self.identifier.signature, id.id == Self.identifier.id else {
            return OSStatus(eventNotHandledErr)
        }
        if press.shouldToggle(kind: GetEventKind(event)) {
            Diagnostics.shortcut.notice("Hot key pressed")
            onPress()
        }
        return noErr
    }
}
