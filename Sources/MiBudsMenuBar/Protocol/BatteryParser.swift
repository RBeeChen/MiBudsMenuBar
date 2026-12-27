import Foundation

enum BatteryConstants {
    static let unknown: UInt8 = 0xFF
    static let chargingOffset: UInt8 = 128
}

struct ComponentBattery: Equatable {
    let percent: Int
    let isCharging: Bool
}

struct BatteryStatus: Equatable {
    let rawLeft: UInt8
    let rawRight: UInt8
    let rawCase: UInt8

    var left: ComponentBattery? { BatteryParser.batteryState(raw: rawLeft) }
    var right: ComponentBattery? { BatteryParser.batteryState(raw: rawRight) }
    var chargingCase: ComponentBattery? { BatteryParser.batteryState(raw: rawCase) }

    var hasAnyReading: Bool {
        left != nil || right != nil || chargingCase != nil
    }
}

enum BatteryParser {
    /// Returns (percent, charging) only for a valid byte with a 0–100 level.
    /// `0xFF` means unknown. Valid raw values >= 128 indicate charging (subtract 128).
    static func batteryState(raw: UInt8) -> ComponentBattery? {
        guard raw != BatteryConstants.unknown else { return nil }
        let charging = raw >= BatteryConstants.chargingOffset
        let percent = Int(charging ? raw - BatteryConstants.chargingOffset : raw)
        guard percent <= 100 else { return nil }
        return ComponentBattery(percent: percent, isCharging: charging)
    }
}

final class BatteryStreamParser {
    private let lock = NSLock()
    private var values: [UInt8] = [BatteryConstants.unknown, BatteryConstants.unknown, BatteryConstants.unknown]

    func reset() {
        lock.lock()
        values = [BatteryConstants.unknown, BatteryConstants.unknown, BatteryConstants.unknown]
        lock.unlock()
    }

    func feedPackets(_ packets: [RcspPacket]) -> [BatteryStatus] {
        var statuses: [BatteryStatus] = []
        lock.lock()
        defer { lock.unlock() }

        for packet in packets {
            guard RcspCodec.isSupportedTarget(flags: packet.flags) else { continue }
            let bytes = Array(packet.payload)
            let data: Data
            let kind: UInt8

            if packet.opcode == 0x02 && !packet.isCommand {
                guard bytes.count >= 2, bytes[0] == 0 else { continue }
                data = Data(bytes.dropFirst(2))
                kind = 7
            } else if packet.opcode == 0x0E && packet.isCommand {
                guard !bytes.isEmpty else { continue }
                data = Data(bytes.dropFirst(1))
                kind = 0
            } else {
                continue
            }

            guard let fields = try? RcspCodec.parseInfoFields(data),
                  let batteryData = fields[kind],
                  batteryData.count >= 1 && batteryData.count <= 3
            else { continue }

            let rawList = Array(batteryData)
            let valid = rawList.allSatisfy { v in
                v == BatteryConstants.unknown || BatteryParser.batteryState(raw: v) != nil
            }
            guard valid else { continue }

            // Omitted components retain their last value; FF explicitly means unknown.
            for (idx, v) in rawList.enumerated() {
                values[idx] = v
            }
            statuses.append(BatteryStatus(rawLeft: values[0], rawRight: values[1], rawCase: values[2]))
        }
        return statuses
    }
}
