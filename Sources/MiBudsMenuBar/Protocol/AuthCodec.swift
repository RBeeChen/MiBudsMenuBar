import Foundation

struct AuthFrame: Equatable {
    let isRequest: Bool
    let opcode: UInt8
    let sequence: UInt8
    let data: Data
    let status: UInt8
}

enum AuthCodec {
    static func decodeAuth(_ packet: RcspPacket) throws -> AuthFrame? {
        guard packet.opcode == 0x50 || packet.opcode == 0x51 else { return nil }
        guard RcspCodec.isSupportedTarget(flags: packet.flags) else { return nil }
        let isRequest = packet.isCommand
        let minLen = isRequest ? 1 : 2
        guard packet.payload.count >= minLen else {
            throw AuthError.message("驗證封包長度過短")
        }
        let bytes = Array(packet.payload)
        let status: UInt8 = isRequest ? 0 : bytes[0]
        let sequence: UInt8 = isRequest ? bytes[0] : bytes[1]
        let body = Data(bytes.dropFirst(minLen))
        return AuthFrame(isRequest: isRequest, opcode: packet.opcode, sequence: sequence, data: body, status: status)
    }

    static func encodeAuth(
        opcode: UInt8,
        sequence: UInt8,
        data: Data,
        isRequest: Bool = true,
        status: UInt8 = 0
    ) -> Data {
        precondition(opcode == 0x50 || opcode == 0x51)
        // Role 4 is this application's targetApp, including replies to peer requests.
        let flags: UInt8 = isRequest ? 0xC4 : 0x04
        var body = Data()
        if isRequest {
            body.append(sequence)
        } else {
            body.append(status)
            body.append(sequence)
        }
        body.append(data)

        let len = UInt16(body.count)
        var frame = Data([0xFE, 0xDC, 0xBA, flags, opcode, UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF)])
        frame.append(body)
        frame.append(0xEF)
        return frame
    }
}
