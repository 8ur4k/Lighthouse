import Carbon.HIToolbox
import Foundation

/// Keys go over the line by their place on the keyboard, in the numbers of Linux (evdev); the letters are made by the
/// keyboard layout of the computer that gets them.
enum Keys {
    private static let pairs: [(Int, Int)] = [
        (kVK_Escape, 1), (kVK_ANSI_1, 2), (kVK_ANSI_2, 3), (kVK_ANSI_3, 4), (kVK_ANSI_4, 5), (kVK_ANSI_5, 6), (kVK_ANSI_6, 7), (kVK_ANSI_7, 8),
        (kVK_ANSI_8, 9), (kVK_ANSI_9, 10), (kVK_ANSI_0, 11), (kVK_ANSI_Minus, 12), (kVK_ANSI_Equal, 13), (kVK_Delete, 14), (kVK_Tab, 15),
        (kVK_ANSI_Q, 16), (kVK_ANSI_W, 17), (kVK_ANSI_E, 18), (kVK_ANSI_R, 19), (kVK_ANSI_T, 20), (kVK_ANSI_Y, 21), (kVK_ANSI_U, 22), (kVK_ANSI_I, 23),
        (kVK_ANSI_O, 24), (kVK_ANSI_P, 25), (kVK_ANSI_LeftBracket, 26), (kVK_ANSI_RightBracket, 27), (kVK_Return, 28), (kVK_Control, 29),
        (kVK_ANSI_A, 30), (kVK_ANSI_S, 31), (kVK_ANSI_D, 32), (kVK_ANSI_F, 33), (kVK_ANSI_G, 34), (kVK_ANSI_H, 35), (kVK_ANSI_J, 36), (kVK_ANSI_K, 37),
        (kVK_ANSI_L, 38), (kVK_ANSI_Semicolon, 39), (kVK_ANSI_Quote, 40), (kVK_ANSI_Grave, 41), (kVK_Shift, 42), (kVK_ANSI_Backslash, 43),
        (kVK_ANSI_Z, 44), (kVK_ANSI_X, 45), (kVK_ANSI_C, 46), (kVK_ANSI_V, 47), (kVK_ANSI_B, 48), (kVK_ANSI_N, 49), (kVK_ANSI_M, 50),
        (kVK_ANSI_Comma, 51), (kVK_ANSI_Period, 52), (kVK_ANSI_Slash, 53), (kVK_RightShift, 54), (kVK_ANSI_KeypadMultiply, 55), (kVK_Option, 56),
        (kVK_Space, 57), (kVK_CapsLock, 58), (kVK_F1, 59), (kVK_F2, 60), (kVK_F3, 61), (kVK_F4, 62), (kVK_F5, 63), (kVK_F6, 64), (kVK_F7, 65),
        (kVK_F8, 66), (kVK_F9, 67), (kVK_F10, 68), (kVK_ANSI_KeypadClear, 69), (kVK_ANSI_Keypad7, 71), (kVK_ANSI_Keypad8, 72), (kVK_ANSI_Keypad9, 73),
        (kVK_ANSI_KeypadMinus, 74), (kVK_ANSI_Keypad4, 75), (kVK_ANSI_Keypad5, 76), (kVK_ANSI_Keypad6, 77), (kVK_ANSI_KeypadPlus, 78),
        (kVK_ANSI_Keypad1, 79), (kVK_ANSI_Keypad2, 80), (kVK_ANSI_Keypad3, 81), (kVK_ANSI_Keypad0, 82), (kVK_ANSI_KeypadDecimal, 83),
        (kVK_ISO_Section, 86), (kVK_F11, 87), (kVK_F12, 88), (kVK_JIS_Underscore, 89), (kVK_JIS_Kana, 122), (kVK_JIS_Eisu, 123), (kVK_JIS_Yen, 124),
        (kVK_ANSI_KeypadEnter, 96), (kVK_RightControl, 97), (kVK_ANSI_KeypadDivide, 98), (kVK_RightOption, 100), (kVK_Home, 102), (kVK_UpArrow, 103),
        (kVK_PageUp, 104), (kVK_LeftArrow, 105), (kVK_RightArrow, 106), (kVK_End, 107), (kVK_DownArrow, 108), (kVK_PageDown, 109), (kVK_Help, 110),
        (kVK_ForwardDelete, 111), (kVK_ANSI_KeypadEquals, 117), (kVK_Command, 125), (kVK_RightCommand, 126), (kVK_ContextualMenu, 127),
        (kVK_F13, 183), (kVK_F14, 184), (kVK_F15, 185), (kVK_F16, 186), (kVK_F17, 187), (kVK_F18, 188), (kVK_F19, 189), (kVK_F20, 190),
    ]
    private static let toWire = Dictionary(uniqueKeysWithValues: pairs)
    private static let fromWire = Dictionary(uniqueKeysWithValues: pairs.map { ($1, $0) })

    /// European Mac keyboards tell the key left of "1" and the one left of "Z" the other way round.
    private static func turned(_ key: Int) -> Int {
        guard key == kVK_ANSI_Grave || key == kVK_ISO_Section, KBGetLayoutType(Int16(LMGetKbdType())) == PhysicalKeyboardLayoutType(kKeyboardISO) else { return key }
        return key == kVK_ANSI_Grave ? kVK_ISO_Section : kVK_ANSI_Grave
    }
    static func wire(_ key: Int) -> Int? { toWire[turned(key)] }
    static func mac(_ code: Int) -> Int? { fromWire[code].map(turned) }

    /// The keys with a picture on them (NX_KEYTYPE_… ↔ KEY_…).
    private static let media: [(Int, Int)] = [(0, 115), (1, 114), (7, 113), (16, 164), (17, 163), (18, 165), (2, 225), (3, 224)]
    static func wire(media key: Int) -> Int? { media.first { $0.0 == key }?.1 }
    static func media(_ code: Int) -> Int? { media.first { $0.1 == code }?.0 }

    /// The two bits a modifier has in the flags of an event: what it means, and which of the two keys it is.
    static func flags(_ key: Int) -> UInt64? {
        switch key {
        case kVK_Control: return CGEventFlags.maskControl.rawValue | 0x1
        case kVK_Shift: return CGEventFlags.maskShift.rawValue | 0x2
        case kVK_RightShift: return CGEventFlags.maskShift.rawValue | 0x4
        case kVK_Command: return CGEventFlags.maskCommand.rawValue | 0x8
        case kVK_RightCommand: return CGEventFlags.maskCommand.rawValue | 0x10
        case kVK_Option: return CGEventFlags.maskAlternate.rawValue | 0x20
        case kVK_RightOption: return CGEventFlags.maskAlternate.rawValue | 0x40
        case kVK_RightControl: return CGEventFlags.maskControl.rawValue | 0x2000
        default: return nil
        }
    }
}
