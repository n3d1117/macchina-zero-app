import CryptoKit
import Foundation

public struct Challenge: Decodable, Sendable {
    public let ticket, seed: String
    public let bits, rounds: Int

    private enum CodingKeys: String, CodingKey {
        case ticket = "Ticket", seed = "Seed", bits = "Bits", rounds = "Rounds"
    }

    /// The site's generalized birthday puzzle: eight distinct leaves per round whose hashes cancel in pairs.
    @concurrent public func solve() async -> String? {
        guard (1...20).contains(bits), (1...384).contains(rounds), var seed = Self.bytes(seed), seed.count == 32 else { return nil }
        var proof: [UInt8] = []
        for _ in 0..<rounds {
            guard let block = Self.round(seed, bits: bits) else { return nil }
            proof += block
            seed = Array(SHA256.hash(data: seed + block))
        }
        return proof.map { String(format: "%02x", $0) }.joined()
    }

    private static func bytes(_ hex: String) -> [UInt8]? {
        let digits = hex.compactMap(\.hexDigitValue)
        guard digits.count == hex.count, digits.count % 2 == 0 else { return nil }
        return stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] << 4 | digits[$0 + 1]) }
    }

    private static func put(_ value: UInt32, _ out: inout [UInt8], at i: Int) {
        for k in 0..<4 { out[i + k] = UInt8(truncatingIfNeeded: value >> UInt32(24 - 8 * k)) }
    }

    private static func round(_ seed: [UInt8], bits: Int) -> [UInt8]? {
        let size = 1 << bits, mask = UInt64(size - 1), limit = 3 * size
        var leaf = seed + [UInt8](repeating: 0, count: 8)
        for nonce in UInt32.min...UInt32.max {
            if Task.isCancelled { return nil }
            put(nonce, &leaf, at: 32)
            var values: [UInt64] = [], ids = (0..<UInt32(2 * size)).map { $0 }
            values.reserveCapacity(2 * size)
            for i in ids {
                put(i, &leaf, at: 36)
                values.append(SHA256.hash(data: leaf).withUnsafeBytes { UInt64(bigEndian: $0.loadUnaligned(as: UInt64.self)) })
            }
            for width in [1, 2, 4] {
                var head = [Int](repeating: -1, count: size), next = [Int](repeating: -1, count: values.count)
                var sums: [UInt64] = [], trees: [UInt32] = []
                sums.reserveCapacity(limit)
                trees.reserveCapacity(limit * width * 2)
                for i in values.indices where sums.count < limit {
                    let bucket = Int(values[i] & mask)
                    next[i] = head[bucket]
                    head[bucket] = i
                    var j = next[i]
                    while j >= 0, sums.count < limit {
                        let sum = (values[i] ^ values[j]) >> UInt64(bits), a = ids[i * width..<(i + 1) * width], b = ids[j * width..<(j + 1) * width]
                        j = next[j]
                        if width == 4, sum & mask != 0 { continue }
                        if a.contains(where: b.contains) { continue }
                        let tree = a.first! < b.first! ? a + b : b + a
                        if width == 4 {
                            var block = [UInt8](repeating: 0, count: 36)
                            put(nonce, &block, at: 0)
                            for (k, id) in tree.enumerated() { put(id, &block, at: 4 + 4 * k) }
                            return block
                        }
                        sums.append(sum)
                        trees += tree
                    }
                }
                values = sums
                ids = trees
            }
        }
        return nil
    }
}
