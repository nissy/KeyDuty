import CoreGraphics
import IOKit.hidsystem

extension ModifierKey {
    var hidUsage: UInt64 {
        switch self {
        case .leftControl: 0x7_0000_00E0
        case .leftShift: 0x7_0000_00E1
        case .leftOption: 0x7_0000_00E2
        case .leftCommand: 0x7_0000_00E3
        case .rightControl: 0x7_0000_00E4
        case .rightShift: 0x7_0000_00E5
        case .rightOption: 0x7_0000_00E6
        case .rightCommand: 0x7_0000_00E7
        case .function: 0xFF_0000_0003
        }
    }

    fileprivate var sideFlag: CGEventFlags {
        let mask: Int32 = switch self {
        case .leftCommand: NX_DEVICELCMDKEYMASK
        case .rightCommand: NX_DEVICERCMDKEYMASK
        case .leftShift: NX_DEVICELSHIFTKEYMASK
        case .rightShift: NX_DEVICERSHIFTKEYMASK
        case .leftControl: NX_DEVICELCTLKEYMASK
        case .rightControl: NX_DEVICERCTLKEYMASK
        case .leftOption: NX_DEVICELALTKEYMASK
        case .rightOption: NX_DEVICERALTKEYMASK
        case .function: 0
        }
        return CGEventFlags(rawValue: UInt64(mask))
    }

    private static let sideFlags = Dictionary(
        grouping: allCases, by: { $0.flagMask.rawValue }
    ).mapValues { keys in keys.reduce(into: CGEventFlags()) { $0.formUnion($1.sideFlag) } }

    fileprivate var familySideFlags: CGEventFlags { Self.sideFlags[flagMask.rawValue] ?? [] }
    fileprivate var outputFlags: CGEventFlags { flagMask.union(sideFlag) }
}

struct ModifierKeyRemapper {
    enum PhysicalResult {
        case original
        case alreadyHeld
        case remapped(CGEvent?)
    }

    private struct Press: Hashable {
        let senderID: UInt64
        let keyCode: CGKeyCode
    }

    private var physical: [Press: ModifierKey] = [:]
    private var remapped: [Press: ModifierKey] = [:]

    func hasKnownPress(_ key: ModifierKey) -> Bool {
        physical.keys.contains { $0.senderID != 0 && $0.keyCode == key.keyCode }
    }

    mutating func handlePhysical(
        _ event: CGEvent, key: ModifierKey, senderID: UInt64, destination: ModifierKey?
    ) -> PhysicalResult {
        let press = Press(senderID: senderID, keyCode: key.keyCode)
        if physical.removeValue(forKey: press) != nil {
            if remapped[press] != nil {
                return .remapped(transition(event, press: press, destination: nil))
            }
        } else if isPressed(key, flags: event.flags) {
            physical[press] = key
            if let destination { return .remapped(transition(event, press: press, destination: destination)) }
        }
        return remapped.values.contains(key) ? .alreadyHeld : .original
    }

    mutating func handleKey(
        _ event: CGEvent, source: CGKeyCode, senderID: UInt64, destination: ModifierKey
    ) -> CGEvent? {
        let press = Press(senderID: senderID, keyCode: source)
        return transition(event, press: press, destination: event.type == .keyDown ? destination : nil)
    }

    func flags(for rawFlags: CGEventFlags) -> CGEventFlags {
        guard !remapped.isEmpty else { return rawFlags }
        var flags = physicalFlags(from: rawFlags)
        for key in remapped.values { flags.formUnion(key.outputFlags) }
        return flags
    }

    func applyingFlags(to event: CGEvent) -> CGEvent {
        let flags = flags(for: event.flags)
        if flags != event.flags { event.flags = flags }
        return event
    }

    mutating func reset(rawFlags: CGEventFlags, preservingOriginalKeys: Bool) -> [(ModifierKey, CGEventFlags)] {
        let held = Set(remapped.values)
        let releases = ModifierKey.allCases.filter {
            held.contains($0) && (!preservingOriginalKeys || !isPhysicallyHeld($0, flags: rawFlags))
        }
        var flags = physicalFlags(from: rawFlags)
        for key in releases { flags = removing(key, from: flags) }
        physical.removeAll()
        remapped.removeAll()
        return releases.map { ($0, flags) }
    }

    private mutating func transition(_ event: CGEvent, press: Press, destination: ModifierKey?) -> CGEvent? {
        guard let key = destination ?? remapped[press] else { return nil }
        let isAlreadyHeld = isPhysicallyHeld(key, flags: event.flags) ||
            remapped.contains { $0.key != press && $0.value == key }
        remapped[press] = destination
        guard !isAlreadyHeld else { return nil }
        event.type = .flagsChanged
        event.setIntegerValueField(.keyboardEventKeycode, value: Int64(key.keyCode))
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        event.flags = flags(for: event.flags)
        return event
    }

    private func physicalFlags(from rawFlags: CGEventFlags) -> CGEventFlags {
        var flags = rawFlags
        for (press, key) in physical where remapped[press] != nil {
            if physical.contains(where: { $0.value == key && remapped[$0.key] == nil }) { continue }
            flags = removing(key, from: flags)
        }
        return flags
    }

    private func removing(_ key: ModifierKey, from flags: CGEventFlags) -> CGEventFlags {
        var flags = flags.subtracting(key.sideFlag)
        if flags.isDisjoint(with: key.familySideFlags) &&
            !physical.contains(where: { $0.value.flagMask == key.flagMask && remapped[$0.key] == nil }) {
            flags.remove(key.flagMask)
        }
        return flags
    }

    private func isPhysicallyHeld(_ key: ModifierKey, flags: CGEventFlags) -> Bool {
        let presses = physical.filter { $0.value == key }
        if !presses.isEmpty { return presses.keys.contains { remapped[$0] == nil } }
        return !key.sideFlag.isEmpty && flags.contains(key.sideFlag)
    }

    private func isPressed(_ key: ModifierKey, flags: CGEventFlags) -> Bool {
        if flags.isDisjoint(with: key.familySideFlags) { return flags.contains(key.flagMask) }
        return flags.contains(key.sideFlag)
    }
}
