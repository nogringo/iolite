import Foundation

/// BIP-173, for the npub of someone without a name.
enum Bech32 {
    private static let charset = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l")

    static func encode(hrp: String, _ data: [UInt8]) -> String? {
        guard let words = convert(data) else { return nil }
        let checksum = self.checksum(hrp: hrp, words)
        return hrp + "1" + String((words + checksum).map { charset[Int($0)] })
    }

    private static func convert(_ data: [UInt8]) -> [UInt8]? {
        var accumulator = 0
        var bits = 0
        var words = [UInt8]()
        for byte in data {
            accumulator = accumulator << 8 | Int(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                words.append(UInt8(accumulator >> bits & 31))
            }
        }
        if bits > 0 { words.append(UInt8(accumulator << (5 - bits) & 31)) }
        return words
    }

    private static func polymod(_ values: [UInt8]) -> UInt32 {
        let generator: [UInt32] = [0x3b6a_57b2, 0x2650_8e6d, 0x1ea1_19fa, 0x3d42_33dd, 0x2a14_62b3]
        var check: UInt32 = 1
        for value in values {
            let top = check >> 25
            check = (check & 0x1ff_ffff) << 5 ^ UInt32(value)
            for (index, word) in generator.enumerated() where top >> index & 1 == 1 {
                check ^= word
            }
        }
        return check
    }

    private static func checksum(hrp: String, _ words: [UInt8]) -> [UInt8] {
        let expanded = hrp.utf8.map { $0 >> 5 } + [0] + hrp.utf8.map { $0 & 31 }
        let mod = polymod(expanded + words + [0, 0, 0, 0, 0, 0]) ^ 1
        return (0..<6).map { UInt8(mod >> (5 * (5 - $0)) & 31) }
    }
}

/// What a message shows once its Markdown is read, roughly as
/// `plainTextOf` in lib/src/ui/markdown.dart does it.
enum Markdown {
    private static let rules: [(NSRegularExpression, String)] = [
        (#"^ {0,3}`{3,}.*$\n?"#, ""),
        (#"\[([^\[\]\n]+)\]\((https?://[^\s)]+)\)"#, "$1"),
        (#"^(\s*)[-*+](\s+)(?=\S)"#, "$1•$2"),
        (#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#, "$2"),
        (#"(?<![\w*])\*(?=\S)(.+?)(?<=\S)\*(?![\w*])"#, "$1"),
        (#"(?<![\w_])_(?=\S)(.+?)(?<=\S)_(?![\w_])"#, "$1"),
        (#"~~(?=\S)(.+?)(?<=\S)~~"#, "$1"),
        (#"`+"#, ""),
    ].map { (try! NSRegularExpression(pattern: $0.0, options: [.anchorsMatchLines]), $0.1) }

    static func plainText(_ text: String) -> String {
        var result = text
        for (rule, template) in rules {
            result = rule.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result), withTemplate: template)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
