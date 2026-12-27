import Foundation
import Security

/// SAFER+ variant used by Xiaomi/Redmi Buds to authenticate the app (128-bit key, 8 rounds).
///
/// Ported from MiBudsClient's `infrastructure/bluetooth/auth/safer_plus.py`
/// (upstream: LeandroPG19/Buds, commit e7e25b084114932ca962a61b35a37e5237702154, GNU GPL v3;
/// protocol notes originally referencing Gadgetbridge AGPL-3.0 and XiaomayEarbudsWin MIT).
enum SaferPlus {
    static let blockSize = 16

    /// Bit i set -> byte i uses XOR (and the exp table); clear -> modular add (and the log table).
    private static let pattern: UInt16 = 0x9999

    /// Fixed 16-byte block the earbuds expect to see encrypted under their own challenge.
    static let sequence = Data([
        0x11, 0x22, 0x33, 0x33, 0x22, 0x11, 0x11, 0x22,
        0x33, 0x33, 0x22, 0x11, 0x11, 0x22, 0x33, 0x33
    ])

    private static let coefficients: [[UInt16]] = [
        [2, 1, 1, 1, 4, 2, 1, 1, 2, 2, 4, 2, 4, 4, 16, 8],
        [2, 1, 1, 1, 4, 2, 1, 1, 1, 1, 2, 1, 2, 2, 8, 4],
        [1, 1, 4, 2, 2, 2, 4, 2, 16, 8, 4, 4, 2, 1, 1, 1],
        [1, 1, 4, 2, 1, 1, 2, 1, 8, 4, 2, 2, 2, 1, 1, 1],
        [16, 8, 2, 2, 4, 2, 4, 4, 1, 1, 4, 2, 1, 1, 2, 1],
        [8, 4, 1, 1, 2, 1, 2, 2, 1, 1, 4, 2, 1, 1, 2, 1],
        [2, 2, 4, 2, 4, 4, 16, 8, 2, 1, 1, 1, 4, 2, 1, 1],
        [1, 1, 2, 1, 2, 2, 8, 4, 2, 1, 1, 1, 4, 2, 1, 1],
        [4, 2, 4, 4, 16, 8, 2, 2, 1, 1, 2, 1, 1, 1, 4, 2],
        [2, 1, 2, 2, 8, 4, 1, 1, 1, 1, 2, 1, 1, 1, 4, 2],
        [4, 4, 16, 8, 1, 1, 2, 1, 4, 2, 1, 1, 4, 2, 2, 2],
        [2, 2, 8, 4, 1, 1, 2, 1, 4, 2, 1, 1, 2, 1, 1, 1],
        [1, 1, 2, 1, 1, 1, 4, 2, 4, 4, 16, 8, 2, 2, 4, 2],
        [1, 1, 2, 1, 1, 1, 4, 2, 2, 2, 8, 4, 1, 1, 2, 1],
        [4, 2, 1, 1, 2, 1, 1, 1, 4, 2, 2, 2, 16, 8, 4, 4],
        [4, 2, 1, 1, 2, 1, 1, 1, 2, 1, 1, 1, 8, 4, 2, 2]
    ]

    private static func modPow(_ base: Int, _ exp: Int, _ mod: Int) -> Int {
        var result = 1
        var b = base % mod
        var e = exp
        while e > 0 {
            if e & 1 == 1 {
                result = (result * b) % mod
            }
            b = (b * b) % mod
            e >>= 1
        }
        return result
    }

    private static let expTable: [UInt8] = (0..<256).map { i in
        i == 128 ? 0 : UInt8(modPow(45, i, 257) % 256)
    }

    private static let logTable: [UInt8] = {
        var table = [UInt8](repeating: 0, count: 256)
        table[0] = 128
        for i in 1..<256 {
            let value = modPow(45, i, 257)
            if value != 256 {
                table[value] = UInt8(i % 256)
            }
        }
        return table
    }()

    private static let biasTable: [[UInt8]] = (0..<blockSize).map { i in
        (0..<blockSize).map { j in
            let inner = modPow(45, 17 * (i + 2) + (j + 1), 257)
            return UInt8(modPow(45, inner, 257) % 256)
        }
    }

    @inline(__always)
    private static func xorBit(_ i: Int) -> Bool {
        (pattern & (1 << i)) != 0
    }

    @inline(__always)
    private static func rotateLeft3(_ value: UInt8) -> UInt8 {
        (value << 3) | (value >> 5)
    }

    @inline(__always)
    private static func combine(_ value: UInt8, _ other: UInt8, _ i: Int) -> UInt8 {
        xorBit(i) ? (value ^ other) : (value &+ other)
    }

    private static func keySchedule(_ key: [UInt8]) -> [[UInt8]] {
        var first = key
        first[15] ^= 6

        var register = first + [0]
        for byte in first {
            register[16] ^= byte
        }

        var keys: [[UInt8]] = [first]
        keys.reserveCapacity(17)
        for keyIndex in 1...16 {
            register = register.map(rotateLeft3)
            var subkey = [UInt8](repeating: 0, count: blockSize)
            for i in 0..<blockSize {
                subkey[i] = register[(keyIndex + i) % 17] &+ biasTable[keyIndex - 1][i]
            }
            keys.append(subkey)
        }
        return keys
    }

    /// Encrypt one 16-byte block with a 16-byte key.
    static func encrypt(plaintext: Data, key: Data) throws -> Data {
        guard plaintext.count == blockSize, key.count == blockSize else {
            throw AuthError.message("SAFER+ works on 16-byte blocks and 16-byte keys")
        }
        let plainBytes = Array(plaintext)
        let keys = keySchedule(Array(key))
        var block = plainBytes

        for roundIndex in 0..<8 {
            if roundIndex == 2 {
                for i in 0..<blockSize {
                    block[i] = combine(block[i], plainBytes[i], i)
                }
            }

            let evenKey = keys[2 * roundIndex]
            let oddKey = keys[2 * roundIndex + 1]
            for i in 0..<blockSize {
                block[i] = combine(block[i], evenKey[i], i)
                let idx = Int(block[i])
                block[i] = xorBit(i) ? expTable[idx] : logTable[idx]
                block[i] = xorBit(i) ? (oddKey[i] &+ block[i]) : (oddKey[i] ^ block[i])
            }

            var nextBlock = [UInt8](repeating: 0, count: blockSize)
            for i in 0..<blockSize {
                var sum: UInt16 = 0
                let row = coefficients[i]
                for j in 0..<blockSize {
                    sum &+= row[j] &* UInt16(block[j])
                }
                nextBlock[i] = UInt8(sum & 0xFF)
            }
            block = nextBlock
        }

        let finalKey = keys[16]
        for i in 0..<blockSize {
            block[i] = xorBit(i) ? (finalKey[i] ^ block[i]) : (finalKey[i] &+ block[i])
        }
        return Data(block)
    }

    /// Answer to a 16-byte challenge sent by the earbuds.
    static func challengeResponse(for challenge: Data) throws -> Data {
        try encrypt(plaintext: sequence, key: challenge)
    }

    /// Cryptographically secure random bytes.
    static func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed: \(status)")
        return Data(bytes)
    }

    /// Constant-time comparison for auth answers.
    static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(lhs, rhs) {
            diff |= a ^ b
        }
        return diff == 0
    }
}
