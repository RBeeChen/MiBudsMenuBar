import Foundation
import IOBluetooth

struct ResolvedRFCOMMService: Equatable {
    let uuidString: String
    let channelID: BluetoothRFCOMMChannelID
    let authPolicy: AuthPolicy
}

/// Resolves RFCOMM channels strictly by exact 128-bit SDP service UUID (no channel scanning).
/// Order matches MiBudsClient / Xiaomi Earbuds APK:
///   1. MIUI FD2D (`0000fd2d-0000-1000-8000-00805f9b34fb`) -> `command_auth`
///   2. XiaoAI (`00001101-0000-1000-8000-008584d01810`) -> `raw_auth`
///   3. Standard SPP (`00001101-0000-1000-8000-00805f9b34fb`) -> `raw_auth`
enum BluetoothSDPResolver {
    static let miuiFD2DUUID = "0000fd2d-0000-1000-8000-00805f9b34fb"
    static let xiaoAIUUID = "00001101-0000-1000-8000-008584d01810"
    static let standardSPPUUID = "00001101-0000-1000-8000-00805f9b34fb"

    static let bluetoothBaseSuffix: [UInt8] = [
        0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0x80, 0x5F, 0x9B, 0x34, 0xFB
    ]

    static let orderedServices: [(uuid: String, policy: AuthPolicy)] = [
        (miuiFD2DUUID, .commandAuth),
        (xiaoAIUUID, .rawAuth),
        (standardSPPUUID, .rawAuth)
    ]

    static func uuidData(from string: String) -> Data? {
        guard let uuid = UUID(uuidString: string) else { return nil }
        let u = uuid.uuid
        return Data([
            u.0, u.1, u.2, u.3, u.4, u.5, u.6, u.7,
            u.8, u.9, u.10, u.11, u.12, u.13, u.14, u.15
        ])
    }

    static func canonical128BitUUID(from sdpUUID: IOBluetoothSDPUUID) -> String? {
        let len = sdpUUID.length
        let raw = Data(bytes: sdpUUID.bytes, count: len)
        let bytes: [UInt8]
        switch len {
        case 2:
            bytes = [0x00, 0x00, raw[0], raw[1]] + bluetoothBaseSuffix
        case 4:
            bytes = [raw[0], raw[1], raw[2], raw[3]] + bluetoothBaseSuffix
        case 16:
            bytes = Array(raw)
        default:
            return nil
        }
        return String(
            format: "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5],
            bytes[6], bytes[7],
            bytes[8], bytes[9],
            bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        )
    }

    private static func collectUUIDs(from element: IOBluetoothSDPDataElement, into out: inout [String]) {
        if let uuid = element.getUUIDValue(), let str = canonical128BitUUID(from: uuid) {
            out.append(str)
            return
        }
        if let array = element.getArrayValue() {
            for item in array {
                if let child = item as? IOBluetoothSDPDataElement {
                    collectUUIDs(from: child, into: &out)
                }
            }
        }
    }

    /// Inspects the device's SDP records and returns the first exact UUID match in APK priority order.
    /// Does NOT scan channels or confuse XiaoAI's vendor UUID with standard SPP.
    static func resolve(from device: IOBluetoothDevice) -> ResolvedRFCOMMService? {
        guard let services = device.services as? [IOBluetoothSDPServiceRecord] else {
            return nil
        }

        // Collect all (exact UUID set, RFCOMM channel) pairs from each record.
        var recordEntries: [(uuids: Set<String>, channel: BluetoothRFCOMMChannelID)] = []
        for record in services {
            var uuids: [String] = []
            for attrID: BluetoothSDPServiceAttributeID in [0x0001, 0x0003] {
                if let attr = record.getAttributeDataElement(attrID) {
                    collectUUIDs(from: attr, into: &uuids)
                }
            }
            guard !uuids.isEmpty else { continue }

            var channel: BluetoothRFCOMMChannelID = 0
            let status = record.getRFCOMMChannelID(&channel)
            guard status == kIOReturnSuccess, (1...30).contains(Int(channel)) else {
                continue
            }
            recordEntries.append((Set(uuids), channel))
        }

        for candidate in orderedServices {
            let matchingChannels = recordEntries
                .filter { $0.uuids.contains(candidate.uuid) }
                .map(\.channel)
            let uniqueChannels = Array(NSOrderedSet(array: matchingChannels.map { NSNumber(value: $0) }))
                .compactMap { ($0 as? NSNumber)?.uint8Value }
            if let ch = uniqueChannels.first {
                return ResolvedRFCOMMService(
                    uuidString: candidate.uuid,
                    channelID: ch,
                    authPolicy: candidate.policy
                )
            }
        }
        return nil
    }
}
