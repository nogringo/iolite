/// ChaCha20 of RFC 8439, without Poly1305: CryptoKit only has the two together.
enum ChaCha20 {
    /// Encrypts and decrypts alike. The counter starts at 0, as NIP-44 wants.
    static func xor(_ input: [UInt8], key: [UInt8], nonce: [UInt8]) -> [UInt8] {
        precondition(key.count == 32 && nonce.count == 12)
        var state: [UInt32] = [0x6170_7865, 0x3320_646e, 0x7962_2d32, 0x6b20_6574]
        state += words(key)
        state.append(0)
        state += words(nonce)

        var output = [UInt8]()
        output.reserveCapacity(input.count)
        var offset = 0
        while offset < input.count {
            let stream = block(state)
            for (index, byte) in input[offset..<min(offset + 64, input.count)].enumerated() {
                output.append(byte ^ stream[index])
            }
            offset += 64
            state[12] &+= 1
        }
        return output
    }

    private static func words(_ bytes: [UInt8]) -> [UInt32] {
        stride(from: 0, to: bytes.count, by: 4).map { at in
            UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
                | UInt32(bytes[at + 3]) << 24
        }
    }

    private static func block(_ input: [UInt32]) -> [UInt8] {
        var x = input
        func quarter(_ a: Int, _ b: Int, _ c: Int, _ d: Int) {
            x[a] &+= x[b]; x[d] ^= x[a]; x[d] = x[d] << 16 | x[d] >> 16
            x[c] &+= x[d]; x[b] ^= x[c]; x[b] = x[b] << 12 | x[b] >> 20
            x[a] &+= x[b]; x[d] ^= x[a]; x[d] = x[d] << 8 | x[d] >> 24
            x[c] &+= x[d]; x[b] ^= x[c]; x[b] = x[b] << 7 | x[b] >> 25
        }
        for _ in 0..<10 {
            quarter(0, 4, 8, 12); quarter(1, 5, 9, 13); quarter(2, 6, 10, 14); quarter(3, 7, 11, 15)
            quarter(0, 5, 10, 15); quarter(1, 6, 11, 12); quarter(2, 7, 8, 13); quarter(3, 4, 9, 14)
        }
        var bytes = [UInt8]()
        bytes.reserveCapacity(64)
        for (word, original) in zip(x, input) {
            let sum = word &+ original
            bytes += [UInt8(truncatingIfNeeded: sum), UInt8(truncatingIfNeeded: sum >> 8),
                      UInt8(truncatingIfNeeded: sum >> 16), UInt8(truncatingIfNeeded: sum >> 24)]
        }
        return bytes
    }
}
