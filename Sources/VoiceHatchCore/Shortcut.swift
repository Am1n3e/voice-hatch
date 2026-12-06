import Foundation
import Carbon.HIToolbox

public struct Shortcut: Equatable {
    public let keyCode: UInt32
    public let modifiers: UInt32
    public let display: String

    public static func parse(_ value: String) throws -> Shortcut {
        let parts = value.lowercased().split(separator: "+", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2, let key = parts.last else { throw ConfigurationError("shortcut: expected modifiers+key, e.g. ctrl+alt+space") }
        var flags: UInt32 = 0
        for modifier in parts.dropLast() {
            let flag: UInt32
            switch modifier {
            case "ctrl", "control": flag = UInt32(controlKey)
            case "alt", "option": flag = UInt32(optionKey)
            case "shift": flag = UInt32(shiftKey)
            case "cmd", "command": flag = UInt32(cmdKey)
            default: throw ConfigurationError("shortcut: unsupported modifier \(modifier)")
            }
            guard flags & flag == 0 else { throw ConfigurationError("shortcut: duplicate modifier") }
            flags |= flag
        }
        let keys: [String: Int] = ["space": kVK_Space, "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y, "z": kVK_ANSI_Z]
        guard let code = keys[key] else { throw ConfigurationError("shortcut: use space or a letter") }
        let labels: [(UInt32, String)] = [(UInt32(controlKey), "⌃"), (UInt32(optionKey), "⌥"), (UInt32(shiftKey), "⇧"), (UInt32(cmdKey), "⌘")]
        let display = labels.filter { flags & $0.0 != 0 }.map(\.1).joined() + (key == "space" ? "Space" : key.uppercased())
        return Shortcut(keyCode: UInt32(code), modifiers: flags, display: display)
    }
}
