import Foundation

/// BLAKE2s (RFC 7693). CryptoKit does not provide it; the WireGuard handshake needs it.
enum Blake2s {
    private static let iv: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                                       0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
    private static let sigma: [[Int]] = [
        [0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15], [14,10,4,8,9,15,13,6,1,12,0,2,11,7,5,3],
        [11,8,12,0,5,2,15,13,10,14,3,6,7,1,9,4], [7,9,3,1,13,12,11,14,2,6,5,10,4,0,15,8],
        [9,0,5,7,2,4,10,15,14,1,11,12,6,8,3,13], [2,12,6,10,0,11,8,3,4,13,7,5,15,14,1,9],
        [12,5,1,15,14,13,4,10,0,7,6,3,9,2,8,11], [13,11,7,14,12,1,3,9,5,0,15,4,8,6,2,10],
        [6,15,14,9,11,3,0,8,12,2,13,7,1,4,10,5], [10,2,8,4,7,6,1,5,15,11,9,14,3,12,13,0]]

    static func hash(_ parts: [UInt8]..., key: [UInt8] = [], size: Int = 32) -> [UInt8] {
        precondition(key.count <= 32 && (1...32).contains(size))
        var input = key.isEmpty ? [] : key + [UInt8](repeating: 0, count: 64 - key.count)
        for part in parts { input += part }
        var h = iv
        h[0] ^= 0x01010000 ^ UInt32(key.count) << 8 ^ UInt32(size)
        let blocks = max(1, (input.count + 63) / 64)
        for index in 0..<blocks {
            let start = index * 64, end = min(start + 64, input.count)
            var block = Array(input[start..<end])
            block += [UInt8](repeating: 0, count: 64 - block.count)
            compress(&h, block, UInt64(end), last: index == blocks - 1)
        }
        return Array(h.flatMap { word in (0..<4).map { UInt8(truncatingIfNeeded: word >> (8 * $0)) } }.prefix(size))
    }

    static func hmac(_ key: [UInt8], _ data: [UInt8]) -> [UInt8] {
        let padded = key + [UInt8](repeating: 0, count: 64 - key.count) // Keys are 32 bytes here.
        return hash(padded.map { $0 ^ 0x5c }, hash(padded.map { $0 ^ 0x36 }, data))
    }

    /// WireGuard's KDF: HKDF over HMAC-BLAKE2s.
    static func kdf(_ key: [UInt8], _ input: [UInt8], count: Int) -> [[UInt8]] {
        let secret = hmac(key, input)
        var output: [[UInt8]] = []
        for index in 1...count { output.append(hmac(secret, (output.last ?? []) + [UInt8(index)])) }
        return output
    }

    private static func compress(_ h: inout [UInt32], _ block: [UInt8], _ count: UInt64, last: Bool) {
        let m = (0..<16).map { i in (0..<4).reduce(UInt32(0)) { $0 | UInt32(block[i * 4 + $1]) << (8 * UInt32($1)) } }
        var v = h + iv
        v[12] ^= UInt32(truncatingIfNeeded: count)
        v[13] ^= UInt32(truncatingIfNeeded: count >> 32)
        if last { v[14] = ~v[14] }
        func rotate(_ x: UInt32, _ n: UInt32) -> UInt32 { x >> n | x << (32 - n) }
        func mix(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ x: UInt32, _ y: UInt32) {
            v[a] = v[a] &+ v[b] &+ x; v[d] = rotate(v[d] ^ v[a], 16)
            v[c] = v[c] &+ v[d]; v[b] = rotate(v[b] ^ v[c], 12)
            v[a] = v[a] &+ v[b] &+ y; v[d] = rotate(v[d] ^ v[a], 8)
            v[c] = v[c] &+ v[d]; v[b] = rotate(v[b] ^ v[c], 7)
        }
        for s in sigma {
            mix(0, 4, 8, 12, m[s[0]], m[s[1]]); mix(1, 5, 9, 13, m[s[2]], m[s[3]])
            mix(2, 6, 10, 14, m[s[4]], m[s[5]]); mix(3, 7, 11, 15, m[s[6]], m[s[7]])
            mix(0, 5, 10, 15, m[s[8]], m[s[9]]); mix(1, 6, 11, 12, m[s[10]], m[s[11]])
            mix(2, 7, 8, 13, m[s[12]], m[s[13]]); mix(3, 4, 9, 14, m[s[14]], m[s[15]])
        }
        for i in 0..<8 { h[i] ^= v[i] ^ v[i + 8] }
    }
}
