import Carbon
import Foundation

enum OrbitHotKey: UInt32, CaseIterable {
    case toggleStage = 1      // ⌥⌘O
    case toggleZen = 2        // ⌥⌘Z
    case focusLeft = 3        // ⌃⌥←
    case focusRight = 4       // ⌃⌥→
    case focusTop = 5         // ⌃⌥↑
    case focusBottom = 6      // ⌃⌥↓

    var keyCode: UInt32 {
        switch self {
        case .toggleStage: return UInt32(kVK_ANSI_O)
        case .toggleZen: return UInt32(kVK_ANSI_Z)
        case .focusLeft: return UInt32(kVK_LeftArrow)
        case .focusRight: return UInt32(kVK_RightArrow)
        case .focusTop: return UInt32(kVK_UpArrow)
        case .focusBottom: return UInt32(kVK_DownArrow)
        }
    }

    var modifiers: UInt32 {
        switch self {
        case .toggleStage, .toggleZen:
            return UInt32(optionKey | cmdKey)
        case .focusLeft, .focusRight, .focusTop, .focusBottom:
            return UInt32(controlKey | optionKey)
        }
    }
}

final class GlobalHotKeyManager {
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var eventHandlerRef: EventHandlerRef?
    private var onTrigger: ((OrbitHotKey) -> Void)?

    func registerAll(onTrigger: @escaping (OrbitHotKey) -> Void) {
        unregisterAll()
        self.onTrigger = onTrigger

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let handler: EventHandlerUPP = { _, event, userData in
            guard let userData, let event else { return noErr }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr, let key = OrbitHotKey(rawValue: hotKeyID.id) else {
                return noErr
            }
            let manager = Unmanaged<GlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async {
                manager.onTrigger?(key)
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            handler,
            1,
            &eventType,
            selfPtr,
            &eventHandlerRef
        )

        for hotKey in OrbitHotKey.allCases {
            let hkID = EventHotKeyID(signature: OSType(0x4F524254), id: hotKey.rawValue)
            var ref: EventHotKeyRef?
            let err = RegisterEventHotKey(
                hotKey.keyCode,
                hotKey.modifiers,
                hkID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if err == noErr, let ref {
                hotKeyRefs.append(ref)
            }
        }
    }

    func unregisterAll() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    deinit {
        unregisterAll()
    }
}
