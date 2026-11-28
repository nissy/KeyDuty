import CoreGraphics

enum HIDKeyboardUsage {
    static let capsLockKeyCode: CGKeyCode = 57
    static let capsLock = keyboardPage | 0x39

    private static let keyboardPage: UInt64 = 0x7_0000_0000

    // USB Keyboard/Keypad usages mapped to macOS virtual key codes.
    // The Grave and ISO Section positions can swap by keyboard type, so neither is offered here.
    private static let virtualKeysByUsage: [UInt64: CGKeyCode] = {
        let ranges: [(UInt64, [CGKeyCode])] = [
            (0x04, [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6]),
            (0x1E, [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]), // 1–0
            (0x28, [36, 53, 51, 48, 49, 27, 24, 33, 30, 42, 42, 41, 39]), // Return through Quote
            (0x36, [43, 47, 44, capsLockKeyCode]), // Comma, Period, Slash, Caps Lock
            (0x3A, [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]), // F1–F12
            (0x46, [105, 107, 113, 114, 115, 116, 117, 119, 121, 124, 123, 125, 126]), // Print Screen through Up
            (0x53, [71, 75, 67, 78, 69, 76, 83, 84, 85, 86, 87, 88, 89, 91, 92, 82, 65]), // Keypad
            (0x65, [110]), // Contextual Menu
            (0x67, [81, 105, 107, 113, 106, 64, 79, 80, 90]), // Keypad Equal, F13–F20
            (0x75, [114]), // Help
            (0x85, [95]), // JIS Keypad Comma
            (0x87, [94]), // JIS Underscore
            (0x89, [93]), // JIS Yen
            (0x90, [104, 102]) // Kana, Eisu
        ]
        return Dictionary(uniqueKeysWithValues: ranges.flatMap { first, keys in
            keys.enumerated().map { (first + UInt64($0.offset), $0.element) }
        })
    }()

    private static let usagesByKey = Dictionary(grouping: virtualKeysByUsage, by: \.value)
        .mapValues { entries in entries.map(\.key).sorted().map { keyboardPage | $0 } }

    static func sources(for key: CGKeyCode) -> [UInt64] {
        if let modifier = ModifierKey.from(keyCode: Int64(key)), modifier != .function {
            return [modifier.hidUsage]
        }
        return usagesByKey[key] ?? []
    }
}
