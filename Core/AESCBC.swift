import Foundation

/// 纯 Swift 的 AES-128-CBC + PKCS7 实现。
///
/// 之所以不用 CommonCrypto / CryptoKit：这两者只在 Apple 平台可用，
/// 而本工程的协议层需要在 Linux 上跑回归（沙箱里用 swiftc 直接验证）。
/// S 盒与逆 S 盒按 GF(2^8) 求逆 + 仿射变换现算，避免手抄 256 字节表出错。
public enum AESCBC {

    // MARK: - GF(2^8)

    private static func gmul(_ a: UInt8, _ b: UInt8) -> UInt8 {
        var p: UInt8 = 0
        var x = a
        var y = b
        for _ in 0..<8 {
            if y & 1 != 0 { p ^= x }
            let hi = x & 0x80
            x = x &<< 1
            if hi != 0 { x ^= 0x1b }
            y >>= 1
        }
        return p
    }

    private static func ginv(_ a: UInt8) -> UInt8 {
        if a == 0 { return 0 }
        var result: UInt8 = 1
        var base = a
        var exp = 254
        while exp > 0 {
            if exp & 1 == 1 { result = gmul(result, base) }
            base = gmul(base, base)
            exp >>= 1
        }
        return result
    }

    private static func rotl8(_ v: UInt8, _ n: UInt8) -> UInt8 {
        (v << n) | (v >> (8 - n))
    }

    /// 现算的 S 盒 / 逆 S 盒。
    public static let sbox: [UInt8] = {
        (0..<256).map { i -> UInt8 in
            let b = ginv(UInt8(i))
            return b ^ rotl8(b, 1) ^ rotl8(b, 2) ^ rotl8(b, 3) ^ rotl8(b, 4) ^ 0x63
        }
    }()

    public static let invSbox: [UInt8] = {
        var t = [UInt8](repeating: 0, count: 256)
        for (i, s) in sbox.enumerated() { t[Int(s)] = UInt8(i) }
        return t
    }()

    // MARK: - 轮密钥

    private static func expandKey(_ key: [UInt8]) -> [[UInt8]] {
        precondition(key.count == 16, "只支持 AES-128")
        var w = [[UInt8]](repeating: [0, 0, 0, 0], count: 44)
        for i in 0..<4 { w[i] = Array(key[(4 * i)..<(4 * i + 4)]) }
        var rcon: UInt8 = 1
        for i in 4..<44 {
            var temp = w[i - 1]
            if i % 4 == 0 {
                temp = [temp[1], temp[2], temp[3], temp[0]]
                temp = temp.map { sbox[Int($0)] }
                temp[0] ^= rcon
                rcon = gmul(rcon, 2)
            }
            w[i] = (0..<4).map { w[i - 4][$0] ^ temp[$0] }
        }
        return stride(from: 0, to: 44, by: 4).map { Array(w[$0..<($0 + 4)]).flatMap { $0 } }
    }

    // MARK: - 单块

    /// 暴露轮密钥展开，供回归用例逐块比对 FIPS-197 向量。
    public static func debugRoundKeys(_ key: [UInt8]) -> [[UInt8]] {
        expandKey(key)
    }

    private static func addRoundKey(_ state: inout [UInt8], _ rk: [UInt8]) {
        for i in 0..<16 { state[i] ^= rk[i] }
    }

    private static func shiftRows(_ s: inout [UInt8]) {
        for r in 1..<4 {
            let row = (0..<4).map { s[4 * $0 + r] }
            for c in 0..<4 { s[4 * c + r] = row[(c + r) % 4] }
        }
    }

    private static func invShiftRows(_ s: inout [UInt8]) {
        for r in 1..<4 {
            let row = (0..<4).map { s[4 * $0 + r] }
            for c in 0..<4 { s[4 * c + r] = row[(c + 4 - r) % 4] }
        }
    }

    private static func mixColumns(_ s: inout [UInt8]) {
        for c in 0..<4 {
            let a = (0..<4).map { s[4 * c + $0] }
            s[4 * c + 0] = gmul(a[0], 2) ^ gmul(a[1], 3) ^ a[2] ^ a[3]
            s[4 * c + 1] = a[0] ^ gmul(a[1], 2) ^ gmul(a[2], 3) ^ a[3]
            s[4 * c + 2] = a[0] ^ a[1] ^ gmul(a[2], 2) ^ gmul(a[3], 3)
            s[4 * c + 3] = gmul(a[0], 3) ^ a[1] ^ a[2] ^ gmul(a[3], 2)
        }
    }

    private static func invMixColumns(_ s: inout [UInt8]) {
        for c in 0..<4 {
            let a = (0..<4).map { s[4 * c + $0] }
            s[4 * c + 0] = gmul(a[0], 14) ^ gmul(a[1], 11) ^ gmul(a[2], 13) ^ gmul(a[3], 9)
            s[4 * c + 1] = gmul(a[0], 9) ^ gmul(a[1], 14) ^ gmul(a[2], 11) ^ gmul(a[3], 13)
            s[4 * c + 2] = gmul(a[0], 13) ^ gmul(a[1], 9) ^ gmul(a[2], 14) ^ gmul(a[3], 11)
            s[4 * c + 3] = gmul(a[0], 11) ^ gmul(a[1], 13) ^ gmul(a[2], 9) ^ gmul(a[3], 14)
        }
    }

    public static func encryptBlock(_ input: [UInt8], roundKeys: [[UInt8]]) -> [UInt8] {
        var s = input
        addRoundKey(&s, roundKeys[0])
        for round in 1..<10 {
            s = s.map { sbox[Int($0)] }
            shiftRows(&s)
            mixColumns(&s)
            addRoundKey(&s, roundKeys[round])
        }
        s = s.map { sbox[Int($0)] }
        shiftRows(&s)
        addRoundKey(&s, roundKeys[10])
        return s
    }

    public static func decryptBlock(_ input: [UInt8], roundKeys: [[UInt8]]) -> [UInt8] {
        var s = input
        addRoundKey(&s, roundKeys[10])
        for round in stride(from: 9, through: 1, by: -1) {
            invShiftRows(&s)
            s = s.map { invSbox[Int($0)] }
            addRoundKey(&s, roundKeys[round])
            invMixColumns(&s)
        }
        invShiftRows(&s)
        s = s.map { invSbox[Int($0)] }
        addRoundKey(&s, roundKeys[0])
        return s
    }

    // MARK: - CBC + PKCS7

    public static func encrypt(_ plaintext: [UInt8], key: [UInt8], iv: [UInt8]) -> [UInt8] {
        let roundKeys = expandKey(key)
        var padded = plaintext
        let padLen = 16 - (plaintext.count % 16)
        padded.append(contentsOf: [UInt8](repeating: UInt8(padLen), count: padLen))
        var prev = iv
        var out: [UInt8] = []
        out.reserveCapacity(padded.count)
        for offset in stride(from: 0, to: padded.count, by: 16) {
            var block = Array(padded[offset..<(offset + 16)])
            for i in 0..<16 { block[i] ^= prev[i] }
            let cipher = encryptBlock(block, roundKeys: roundKeys)
            out.append(contentsOf: cipher)
            prev = cipher
        }
        return out
    }

    public static func decrypt(_ ciphertext: [UInt8], key: [UInt8], iv: [UInt8]) -> [UInt8]? {
        guard !ciphertext.isEmpty, ciphertext.count % 16 == 0 else { return nil }
        let roundKeys = expandKey(key)
        var prev = iv
        var out: [UInt8] = []
        out.reserveCapacity(ciphertext.count)
        for offset in stride(from: 0, to: ciphertext.count, by: 16) {
            let cipher = Array(ciphertext[offset..<(offset + 16)])
            var block = decryptBlock(cipher, roundKeys: roundKeys)
            for i in 0..<16 { block[i] ^= prev[i] }
            out.append(contentsOf: block)
            prev = cipher
        }
        guard let padLen = out.last, padLen >= 1, padLen <= 16, out.count >= Int(padLen) else { return nil }
        out.removeLast(Int(padLen))
        return out
    }

    // MARK: - 便利入口（协议层用的形态）

    public static func encryptBase64(_ text: String, key: String, iv: String) -> String {
        let data = encrypt(Array(text.utf8), key: Array(key.utf8), iv: Array(iv.utf8))
        return Data(data).base64EncodedString()
    }

    public static func decryptBase64ToString(_ base64: String, key: String, iv: String) -> String? {
        guard let data = Data(base64Encoded: base64) else { return nil }
        guard let plain = decrypt(Array(data), key: Array(key.utf8), iv: Array(iv.utf8)) else { return nil }
        return String(decoding: plain, as: UTF8.self)
    }
}