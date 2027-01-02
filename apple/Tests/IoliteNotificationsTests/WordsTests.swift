import Foundation
import XCTest

@testable import IoliteNotifications

/// Addresses made by dostr, as iolite reads them.
final class WordsTests: XCTestCase {
    private let note = "note1424242424242424242424242424242424242424242424242424qv3q9y6"
    private let bob = "npub1hwamhwamhwamhwamhwamhwamhwamhwamhwamhwamhwamhwamhwasxw04hu"
    private let token =
        "cashuBo2FteBhodHRwczovL21pbnQuZXhhbXBsZS5jb21hdWNzYXRhdIGiYWlCAAFhcIGiYWEBYXNmc2VjcmV0"
    // an example of BOLT 11
    private let invoice =
        "lnbc2500u1pvjluezsp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygspp5qqqsyqcyq5rqwzqfqqqsyqcy"
        + "q5rqwzqfqqqsyqcyq5rqwzqfqypqdq5xysxxatsyp3k7enxv4jsxqzpu9qrsgquk0rl77nj30yxdy8j9vdx85fkpmdla2087n"
        + "e0xh8nhedh8w27kyke0lp53ut353s06fv3qfegext0eh0ymjpf39tuven09sam30g4vgpfna3rh"

    private func shown(_ text: String, bobIs name: String = "Bob") -> String {
        Words.of(text, Book.Strings()) {
            $0 == String(repeating: "b", count: 64) ? name : Notice.shortNpub($0)
        }
    }

    func testAPostIsNamedAfterWhatItsAddressSaysItIs() {
        XCTAssertEqual(shown("nostr:\(note)"), "Public note")
        XCTAssertEqual(
            shown(
                "nevent1qqs242424242424242424242424242424242424242424242424242spzamhxue69uhhyetvv9ujuetcv9k"
                    + "hqmr99e3k7mgpzdmhxue69uhkytn90psk6urvv5hxxmmdqgsthwamhwamhwamhwamhwamhwamhwamhwamhwamhwamh"
                    + "wamhwamhwcrqsqqqqqp4a8j86"), "Public note")
        XCTAssertEqual(
            shown(
                "naddr1qqpkwetdqythwumn8ghj7un9d3shjtn90psk6urvv5hxxmmdqyfhwumn8ghj7c3wv4uxzmtsd3jjucm0d5pz"
                    + "pwamhwamhwamhwamhwamhwamhwamhwamhwamhwamhwamhwamhwamqvzqqqr4gufw03vk"), "Article")
        XCTAssertEqual(
            shown("nevent1qqs242424242424242424242424242424242424242424242424242srqsqqqqq55t33h6"), "Post")
        XCTAssertEqual(shown("nevent1qqs242424242424242424242424242424242424242424242424242s7c3tw2"), "Post")
    }

    func testAPrivateMessageStaysAsItIs() {
        let address = "nostr:nevent1qqs242424242424242424242424242424242424242424242424242srqsqqqqqwvmux0e"
        XCTAssertEqual(shown(address), address)
    }

    func testPeopleGoByTheirName() {
        XCTAssertEqual(shown("ask nostr:\(bob), please"), "ask Bob, please")
        XCTAssertEqual(shown("\(bob)'s boat\n@\(bob)"), "Bob's boat\n@Bob")
        XCTAssertEqual(shown("**nostr:\(bob)** _\(bob)_"), "Bob Bob")
        XCTAssertEqual(shown("ask \(bob)", bobIs: "*Bob* `1`"), "ask *Bob* `1`")
        XCTAssertEqual(
            shown(
                "nprofile1qqsthwamhwamhwamhwamhwamhwamhwamhwamhwamhwamhwamhwamhwcpzamhxue69uhhyetvv9ujuetcv"
                    + "9khqmr99e3k7mgpzdmhxue69uhkytn90psk6urvv5hxxmmdewugkw"), "Bob")
        XCTAssertEqual(
            shown("npub1enxvenxvenxvenxvenxvenxvenxvenxvenxvenxvenxvenxvenxqn2pktz"), "npub1enxve...pktz")
    }

    func testTokensAndInvoicesGoWithoutTheirAmount() {
        XCTAssertEqual(shown("Here: \(token), enjoy"), "Here: Cashu token, enjoy")
        XCTAssertEqual(shown("cashu:\(token)\n`\(token)`"), "Cashu token\nCashu token")
        XCTAssertEqual(shown("Here: \(invoice), thanks"), "Here: Lightning invoice, thanks")
        XCTAssertEqual(shown("LIGHTNING:\(invoice.uppercased())"), "Lightning invoice")
        XCTAssertEqual(shown("```\n\(invoice)\n```"), "Lightning invoice")
    }

    func testTheAddressOfAnImageOrOfAVideoIsNamedAfterItsExtension() {
        let file = "https://blossom.example.com/" + String(repeating: "a", count: 64)
        XCTAssertEqual(shown("\(file).jpg"), "Image")
        XCTAssertEqual(shown("\(file).WEBP?w=400#top"), "Image")
        XCTAssertEqual(shown("\(file).mp4"), "Video")
        XCTAssertEqual(shown("my dog\n\(file).png\non the beach"), "my dog\nImage\non the beach")
        XCTAssertEqual(shown("see \(file).png, or \(file).mov."), "see Image, or Video.")
        XCTAssertEqual(shown("seen \(file).png? (\(file).png?w=4)"), "seen Image? (Image)")
        XCTAssertEqual(shown("**\(file).png**"), "Image")
        XCTAssertEqual(shown("[my film](\(file).mp4)"), "my film")
        XCTAssertEqual(shown("[\(file).mp4](\(file).mp4)"), "Video")
        XCTAssertEqual(shown("`\(file).png`"), "\(file).png")
        for text in [
            file, "\(file).pdf", "\(file).mp3", "\(file).png.zip", "https://example.com/dog.png/about",
            "https://example.com/?image=dog.png", "https://example.com/src/main.ts", "dog.png",
        ] {
            XCTAssertEqual(shown(text), text)
        }
    }

    func testAnAddressIsFoundWithoutASpaceBeforeIt() {
        XCTAssertEqual(shown("これ\(note)と\(bob)"), "これPublic noteとBob")
    }

    func testWhatOnlyLooksLikeOneStays() {
        for text in [
            "https://njump.me/\(note)", "https://example.com/?id=nostr:\(bob)", "web+nostr:\(note)",
            "https://wallet.example.com/?token=\(token)", "bitcoin:bc1qexample?lightning=\(invoice)",
            "\(bob)@npub.cash", "\(bob).nsite.lol", "\(note)qq", "\(bob)qq", "\(invoice)q",
            "cashuBuddies", "note1", "npub1", "lnbc",
        ] {
            XCTAssertEqual(shown(text), text)
        }
    }
}
