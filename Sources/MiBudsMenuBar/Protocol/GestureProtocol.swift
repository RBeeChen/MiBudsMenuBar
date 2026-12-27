import Foundation

enum GestureSide: String {
    case left
    case right
    case common
}

struct GestureAssignment: Equatable {
    var left: Int
    var right: Int
}

enum GestureProtocol {
    static let gestureLabels: [Int: String] = [
        4: "按一下",
        1: "按兩下",
        2: "輕點三下",
        3: "長按",
        5: "滑動",
        4004: "捏按 ×2",
        4005: "捏按 ×3",
        4012: "按鈕 ×2",
        4013: "按鈕 ×3",
        4014: "長按按鈕",
        4018: "按鈕 ×1"
    ]

    static let actionLabels: [Int: String] = [
        0: "喚醒語音助手",
        1: "播放/暫停",
        2: "上一首",
        3: "下一首",
        4: "音量+",
        5: "音量-",
        6: "噪音控制",
        7: "遊戲模式",
        8: "無",
        9: "快速拍照",
        10: "錄音",
        11: "音量+ / 音量-",
        12: "語音翻譯",
        13: "上下一首"
    ]

    static let mfbActionLabels: [Int: String] = [
        0: "無",
        1: "播放/暫停",
        2: "音量+",
        3: "音量-",
        4: "上一首",
        5: "下一首",
        13: "喚醒語音助手",
        15: "噪音控制"
    ]

    static let gestureFunctionTypes: [Int: Int] = [
        4006: 4, 4001: 1, 4002: 2, 4003: 3, 4011: 5,
        4004: 4004, 4005: 4005, 4012: 4012, 4013: 4013, 4014: 4014, 4018: 4018
    ]

    static let mfbOperations: [Int: UInt8] = [
        4012: 2, 4013: 3, 4014: 4, 4018: 1
    ]

    static func isMfb(_ gesture: Int) -> Bool {
        mfbOperations[gesture] != nil
    }

    static func configID(for gesture: Int) -> UInt16 {
        isMfb(gesture) ? 80 : 2
    }

    static func actions(for gesture: Int) -> [Int: String] {
        isMfb(gesture) ? mfbActionLabels : actionLabels
    }

    static func gestureName(_ gesture: Int) -> String {
        gestureLabels[gesture] ?? "手勢 \(gesture)"
    }

    static func actionName(gesture: Int, action: Int) -> String {
        actions(for: gesture)[action] ?? String(format: "未知 (0x%02X)", action)
    }

    static func buildRead(counter: UInt8, configID: UInt16 = 2) -> Data {
        Data([0xFE, 0xDC, 0xBA, 0xC4, 0xF3, 0x00, 0x03, counter, 0x00, UInt8(configID & 0xFF), 0xEF])
    }

    static func buildAssignment(counter: UInt8, gesture: Int, side: GestureSide, action: Int) throws -> Data {
        guard gestureLabels[gesture] != nil, actions(for: gesture)[action] != nil else {
            throw ConfigTransportError.invalidData("不支援此手勢或動作")
        }
        if let mfbOp = mfbOperations[gesture] {
            guard side == .common else {
                throw ConfigTransportError.invalidData("多功能按鈕為共用設定")
            }
            return Data([0xFE, 0xDC, 0xBA, 0xC4, 0xF2, 0x00, 0x09, counter, 0x07, 0x00, 0x50, 0x00, 0x01, mfbOp, 0x00, UInt8(action), 0xEF])
        }
        guard side != .common else {
            throw ConfigTransportError.invalidData("耳機手勢需指定左耳或右耳")
        }
        let wireGesture: UInt8 = UInt8(gesture == 4004 ? 1 : (gesture == 4005 ? 2 : gesture))
        let left: UInt8 = side == .left ? UInt8(action) : 0xFF
        let right: UInt8 = side == .right ? UInt8(action) : 0xFF
        return Data([0xFE, 0xDC, 0xBA, 0xC4, 0xF2, 0x00, 0x07, counter, 0x05, 0x00, 0x02, wireGesture, left, right, 0xEF])
    }

    static func parseRecordMap(_ records: [UInt16: Data], physical: Bool = false) throws -> [Int: GestureAssignment] {
        var result: [Int: GestureAssignment] = [:]
        var found = false

        for (configID, value) in records {
            let bytes = Array(value)
            if configID == 2 {
                found = true
                guard bytes.count % 3 == 0 else {
                    throw ConfigTransportError.invalidData("手勢指派群組不完整")
                }
                for idx in stride(from: 0, to: bytes.count, by: 3) {
                    let g = Int(bytes[idx])
                    let pair = GestureAssignment(left: Int(bytes[idx + 1]), right: Int(bytes[idx + 2]))
                    result[g] = pair
                    if physical && g == 1 { result[4004] = pair }
                    if physical && g == 2 { result[4005] = pair }
                }
            } else if configID == 80 {
                found = true
                guard bytes.count % 5 == 0 else {
                    throw ConfigTransportError.invalidData("多功能按鈕指派群組不完整")
                }
                for idx in stride(from: 0, to: bytes.count, by: 5) {
                    let scene = bytes[idx]
                    let key = bytes[idx + 1]
                    let op = bytes[idx + 2]
                    let duration = bytes[idx + 3]
                    let action = Int(bytes[idx + 4])
                    guard scene == 0 && key == 1 && duration == 0 else { continue }
                    if let gesture = mfbOperations.first(where: { $0.value == op })?.key {
                        result[gesture] = GestureAssignment(left: action, right: action)
                    }
                }
            }
        }
        guard found else {
            throw ConfigTransportError.invalidData("裝置回應中沒有手勢設定")
        }
        return result
    }

    static func parseRecords(_ data: Data, physical: Bool = false) throws -> [Int: GestureAssignment] {
        try parseRecordMap(try parseConfigRecords(data), physical: physical)
    }
}
