import Carbon.HIToolbox

/// Register only the chosen chord with the system. No keyboard monitor or
/// Accessibility permission is needed.
@MainActor public final class GlobalShortcut {
    public nonisolated static let defaultCode = UInt32(kVK_ANSI_E)
    public nonisolated static let defaultModifiers = UInt32(cmdKey | optionKey)
    private var registration: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void
    private let signature = EventHotKeyID(signature: 0x45787072, id: 1)

    public init?(code: UInt32 = GlobalShortcut.defaultCode, modifiers: UInt32 = GlobalShortcut.defaultModifiers,
                 action: @escaping () -> Void) {
        self.action = action
        let target = GetApplicationEventTarget()
        guard RegisterEventHotKey(code, modifiers, signature, target, 0, &registration) == noErr else { return nil }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(target, { _, event, raw in
            guard let raw, let event else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier) == noErr else { return OSStatus(eventNotHandledErr) }
            return MainActor.assumeIsolated {
                let key = Unmanaged<GlobalShortcut>.fromOpaque(raw).takeUnretainedValue()
                guard identifier.signature == key.signature.signature, identifier.id == key.signature.id else {
                    return OSStatus(eventNotHandledErr)
                }
                key.action()
                return noErr
            }
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return nil }
    }
    deinit {
        if let handler { RemoveEventHandler(handler) }
        if let registration { UnregisterEventHotKey(registration) }
    }
}
