import Carbon.HIToolbox
import Foundation
import VoiceHatchCore

@MainActor
final class HotKey {
    private var handler: EventHandlerRef?
    private var reference: EventHotKeyRef?
    private var identifier: UInt32 = 0
    private var current: Shortcut?
    var onPress: (() -> Void)?

    init() throws {
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let result = GetEventParameter(event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr else { return result }
            guard id.signature == 0x56484348 else { return OSStatus(eventNotHandledErr) }
            let instance = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
            let value = id.id
            Task { @MainActor in
                guard value == instance.identifier else { return }
                instance.onPress?()
            }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { throw ConfigurationError("Could not install keyboard shortcut handler (\(status))") }
    }

    func register(_ shortcut: Shortcut) throws {
        if shortcut == current { return }
        let next = identifier &+ 1
        let signature: OSType = 0x56484348 // VHCH
        var newReference: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers,
                                        EventHotKeyID(signature: signature, id: next),
                                        GetApplicationEventTarget(), 0, &newReference)
        guard status == noErr, let newReference else {
            throw ConfigurationError("Shortcut \(shortcut.display) could not be registered (\(status))")
        }
        if let reference { UnregisterEventHotKey(reference) }
        reference = newReference
        identifier = next
        current = shortcut
    }

    deinit {
        if let reference { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
    }
}
