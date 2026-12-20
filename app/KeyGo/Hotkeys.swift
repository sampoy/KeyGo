import AppKit
import Carbon

final class HotkeyManager {
    private var handler: EventHandlerRef?
    private var registrations: [EventHotKeyRef] = []
    private var actions: [UInt32: () -> Void] = [:]
    private var shortcuts: Set<Shortcut> = []
    private var nextID: UInt32 = 0
    private static let signature: OSType = 0x4B657947

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &identifier)
            guard status == noErr else { return status }
            let signature = identifier.signature
            let id = identifier.id
            return MainActor.assumeIsolated {
                let manager = Unmanaged<HotkeyManager>.fromOpaque(context).takeUnretainedValue()
                guard signature == HotkeyManager.signature, let action = manager.actions[id] else {
                    return OSStatus(eventNotHandledErr)
                }
                action()
                return noErr
            }
        }, 1, &spec, context, &handler)
    }

    func clear() {
        for registration in registrations { UnregisterEventHotKey(registration) }
        registrations.removeAll()
        actions.removeAll()
        shortcuts.removeAll()
    }

    func shutdown() {
        clear()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    func register(_ shortcut: Shortcut, action: @escaping () -> Void) -> String? {
        guard handler != nil else { return "无法安装系统快捷键处理器。" }
        guard !shortcuts.contains(shortcut) else { return "与 KeyGo 中的另一个快捷键重复。" }
        guard !shortcut.isReserved else { return "这个组合键由 macOS 保留，请选择其他组合键。" }
        nextID &+= 1
        let id = nextID
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers,
                                         EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, let reference else {
            return "无法注册 \(shortcut.label)，可能已被 Spotlight、系统或其他应用占用（\(status)）。"
        }
        registrations.append(reference)
        shortcuts.insert(shortcut)
        actions[id] = action
        return nil
    }
}

extension Shortcut {
    var isReserved: Bool {
        let command = UInt32(cmdKey)
        let option = UInt32(optionKey)
        let control = UInt32(controlKey)
        let shift = UInt32(shiftKey)
        let validMask = command | option | control | shift
        guard modifiers & ~validMask == 0, modifiers & (command | option | control) != 0,
              keyCode <= 127, !keyLabel.isEmpty else { return true }
        return (keyCode == 48 && [command, command | shift].contains(modifiers)) ||
            (keyCode == 53 && modifiers == command | option) ||
            (keyCode == 12 && [command | control, command | option | shift].contains(modifiers)) ||
            (keyCode == 4 && [command, command | option].contains(modifiers))
    }

    init(event: NSEvent) {
        var mask: UInt32 = 0
        if event.modifierFlags.contains(.command) { mask |= UInt32(cmdKey) }
        if event.modifierFlags.contains(.option) { mask |= UInt32(optionKey) }
        if event.modifierFlags.contains(.control) { mask |= UInt32(controlKey) }
        if event.modifierFlags.contains(.shift) { mask |= UInt32(shiftKey) }
        let names: [UInt16: String] = [36: "↩", 48: "⇥", 49: "空格", 51: "⌫", 53: "Esc",
                                      123: "←", 124: "→", 125: "↓", 126: "↑", 117: "⌦"]
        let functionKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,
                                      105, 107, 113, 106, 64, 79, 80, 90]
        keyCode = UInt32(event.keyCode)
        modifiers = mask
        if let name = names[event.keyCode] {
            keyLabel = name
        } else if let index = functionKeys.firstIndex(of: event.keyCode) {
            keyLabel = "F\(index + 1)"
        } else {
            let characters = event.characters(byApplyingModifiers: []) ?? ""
            keyLabel = characters.trimmed.isEmpty ? "键 \(event.keyCode)" : characters.uppercased()
        }
    }
}
