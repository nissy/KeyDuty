import Foundation
import IOKit.hid
import IOKit.hidsystem

@MainActor
final class CapsLockRemapper {
    nonisolated static let keyCode: UInt16 = 57
    typealias Mapping = [String: NSNumber]

    struct Service {
        let id: UInt64
        let deviceID: UInt64
        let readMappings: () -> [Mapping]?
        let writeMappings: ([Mapping]) -> Bool
        var hasSystemCapsLockMapping: () -> Bool = { false }
    }

    static let disabledMapping: Mapping = [
        kIOHIDKeyboardModifierMappingSrcKey: NSNumber(value: UInt64(kHIDPage_KeyboardOrKeypad) << 32 |
                                                      UInt64(kHIDUsage_KeyboardCapsLock)),
        kIOHIDKeyboardModifierMappingDstKey: 0,
        "com.nissy.KeyDuty.CapsLockRemap": 1
    ]

    private let services: (Set<UInt64>) -> [Service]?
    private static let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
    private var installed: Set<UInt64> = []
    private var lastConnected: Set<UInt64> = []
    private(set) var activeDevices: Set<UInt64> = []

    init(services: ((Set<UInt64>) -> [Service]?)? = nil) {
        self.services = services ?? Self.keyboardServices
    }

    func update(connected: Set<UInt64>, enabled: Set<UInt64>) -> Bool {
        guard !enabled.isEmpty || !installed.isEmpty || connected != lastConnected else { return true }
        guard let connectedServices = services(connected) else { return false }
        installed.formIntersection(connectedServices.map(\.id))
        activeDevices = []
        var succeeded = true

        for service in connectedServices where !enabled.contains(service.deviceID) {
            if !restore(service) { succeeded = false }
        }
        for (deviceID, deviceServices) in Dictionary(grouping: connectedServices, by: \.deviceID)
        where enabled.contains(deviceID) {
            if deviceServices.allSatisfy(install) {
                activeDevices.insert(deviceID)
            } else {
                for service in deviceServices { _ = restore(service) }
                succeeded = false
            }
        }

        if succeeded { lastConnected = connected }
        return succeeded && activeDevices == enabled
    }

    private func install(_ service: Service) -> Bool {
        guard !service.hasSystemCapsLockMapping(), let mappings = service.readMappings() else { return false }
        if mappings.contains(Self.disabledMapping) {
            installed.insert(service.id)
            return true
        }
        guard !mappings.contains(where: Self.mapsCapsLock) else { return false }

        // Quartz receives Caps Lock after the HID keyboard filter has already toggled it.
        // Drop the HID event there and use the physical device's input value to run the action.
        guard service.writeMappings(mappings + [Self.disabledMapping]) else { return false }
        installed.insert(service.id)
        return service.readMappings()?.contains(Self.disabledMapping) == true
    }

    private func restore(_ service: Service) -> Bool {
        guard let mappings = service.readMappings() else { return false }
        if mappings.contains(Self.disabledMapping) {
            // Recover our entry after an interrupted run without removing other Caps Lock mappings.
            installed.insert(service.id)
            guard service.writeMappings(mappings.filter { $0 != Self.disabledMapping }),
                  let updated = service.readMappings(), !updated.contains(Self.disabledMapping) else { return false }
        }
        installed.remove(service.id)
        return true
    }

    private static func mapsCapsLock(_ mapping: Mapping) -> Bool {
        let source = kIOHIDKeyboardModifierMappingSrcKey
        return mapping[source] == disabledMapping[source]
    }

    private static func keyboardServices(devices: Set<UInt64>) -> [Service]? {
        guard let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else { return nil }
        let key = kIOHIDUserKeyUsageMapKey as CFString
        return services.compactMap { service in
            guard IOHIDServiceClientConformsTo(service, UInt32(kHIDPage_GenericDesktop),
                                              UInt32(kHIDUsage_GD_Keyboard)) != 0,
                  let id = (IOHIDServiceClientGetRegistryID(service) as? NSNumber)?.uint64Value,
                  let deviceID = parentDevice(of: id, in: devices) else { return nil }
            return Service(id: id, deviceID: deviceID, readMappings: {
                guard let property = IOHIDServiceClientCopyProperty(service, key) else { return [] }
                return property as? [Mapping]
            }, writeMappings: { mappings in
                IOHIDServiceClientSetProperty(service, key, mappings as CFArray)
            }, hasSystemCapsLockMapping: {
                let key = kIOHIDKeyboardModifierMappingPairsKey as CFString
                let mappings = IOHIDServiceClientCopyProperty(service, key) as? [Mapping] ?? []
                return mappings.contains(where: mapsCapsLock)
            })
        }
    }

    private static func parentDevice(of serviceID: UInt64, in devices: Set<UInt64>) -> UInt64? {
        var entry = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(serviceID))
        while entry != IO_OBJECT_NULL {
            var id: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS, devices.contains(id) {
                IOObjectRelease(entry)
                return id
            }
            var parent: io_registry_entry_t = IO_OBJECT_NULL
            let result = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent)
            IOObjectRelease(entry)
            guard result == KERN_SUCCESS else { return nil }
            entry = parent
        }
        return nil
    }
}
