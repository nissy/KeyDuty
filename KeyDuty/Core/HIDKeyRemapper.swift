import Foundation
import IOKit.hid
import IOKit.hidsystem

@MainActor
final class HIDKeyRemapper {
    typealias Mapping = [String: NSNumber]
    typealias Rules = [UInt64: UInt64]

    struct Service {
        let deviceID: UInt64
        let readMappings: () -> [Mapping]?
        let writeMappings: ([Mapping]) -> Bool
        var systemMappedSources: () -> Set<UInt64> = { [] }
    }

    // 旧バージョンが書いた Caps Lock の設定も回収できるよう、識別子を引き継ぐ。
    private static let ownerTag = "com.nissy.KeyDuty.CapsLockRemap"

    private let services: (Set<UInt64>) -> [Service]?
    private static let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
    private var needsCleanup = false
    private var lastConnected: Set<UInt64>?
    private(set) var activeRules: [UInt64: Rules] = [:]

    init(services: ((Set<UInt64>) -> [Service]?)? = nil) {
        self.services = services ?? Self.keyboardServices
    }

    func update(connected: Set<UInt64>, rules: [UInt64: Rules]) -> Bool {
        guard !rules.isEmpty || needsCleanup || connected != lastConnected else { return true }
        activeRules = [:]
        guard let connectedServices = services(connected) else { return false }
        var succeeded = true
        for (deviceID, deviceServices) in Dictionary(grouping: connectedServices, by: \.deviceID) {
            let requested = rules[deviceID] ?? [:]
            if let applied = apply(requested, to: deviceServices) {
                if !applied.isEmpty { activeRules[deviceID] = applied }
            } else {
                succeeded = false
            }
        }
        needsCleanup = !succeeded || !activeRules.isEmpty
        lastConnected = connected
        return succeeded && activeRules == rules
    }

    private func apply(_ requested: Rules, to services: [Service]) -> Rules? {
        let snapshots = services.compactMap { service in
            service.readMappings().map { (service, $0) }
        }
        var claimed: Set<UInt64> = []
        if !requested.isEmpty {
            for (service, mappings) in snapshots {
                claimed.formUnion(service.systemMappedSources())
                claimed.formUnion(mappings.filter { !Self.owns($0) }.compactMap(Self.source))
            }
        }
        let available = requested.filter { !claimed.contains($0.key) }
        let entries = available.sorted { $0.key < $1.key }.map { Self.mapping(from: $0.key, to: $0.value) }
        if snapshots.count == services.count,
           snapshots.allSatisfy({ replaceOwned(entries, on: $0.0, current: $0.1) }) {
            return available
        }
        // 一つのキーボード内で、サービスの一部だけに設定が残らないようにする。
        for service in services {
            if let current = service.readMappings() { _ = replaceOwned([], on: service, current: current) }
        }
        return nil
    }

    private func replaceOwned(_ entries: [Mapping], on service: Service, current: [Mapping]) -> Bool {
        if current.filter(Self.owns) == entries { return true }
        let updated = current.filter { !Self.owns($0) } + entries
        guard service.writeMappings(updated) else { return false }
        return service.readMappings()?.filter(Self.owns) == entries
    }

    private nonisolated static func source(_ mapping: Mapping) -> UInt64? {
        mapping[kIOHIDKeyboardModifierMappingSrcKey]?.uint64Value
    }

    private static func owns(_ mapping: Mapping) -> Bool { mapping[ownerTag] == 1 }

    static func mapping(from source: UInt64, to destination: UInt64) -> Mapping {
        [
            kIOHIDKeyboardModifierMappingSrcKey: NSNumber(value: source),
            kIOHIDKeyboardModifierMappingDstKey: NSNumber(value: destination),
            ownerTag: 1
        ]
    }

    private static func keyboardServices(devices: Set<UInt64>) -> [Service]? {
        guard let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else { return nil }
        let key = kIOHIDUserKeyUsageMapKey as CFString
        return services.compactMap { service in
            guard IOHIDServiceClientConformsTo(service, UInt32(kHIDPage_GenericDesktop),
                                              UInt32(kHIDUsage_GD_Keyboard)) != 0,
                  let id = (IOHIDServiceClientGetRegistryID(service) as? NSNumber)?.uint64Value,
                  let deviceID = parentDevice(of: id, in: devices) else { return nil }
            return Service(deviceID: deviceID, readMappings: {
                guard let property = IOHIDServiceClientCopyProperty(service, key) else { return [] }
                return property as? [Mapping]
            }, writeMappings: { mappings in
                IOHIDServiceClientSetProperty(service, key, mappings as CFArray)
            }, systemMappedSources: {
                let key = kIOHIDKeyboardModifierMappingPairsKey as CFString
                let mappings = IOHIDServiceClientCopyProperty(service, key) as? [Mapping] ?? []
                return Set(mappings.compactMap(Self.source))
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
