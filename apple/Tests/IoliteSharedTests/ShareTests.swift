import Foundation
import Testing

@testable import IoliteShared

struct ShareTests {
    private let place = FileManager.default.temporaryDirectory
        .appendingPathComponent("share-\(UUID().uuidString)")

    @Test func theAppTakesOnceWhatTheExtensionLeft() throws {
        var share = try Share()
        share.add(text: "Look")
        share.add(text: "https://example.com/")
        try Data("one".utf8).write(to: share.nextPlace)
        share.add(fileNamed: "../photo.jpg")
        share.add(fileNamed: "not given.pdf")
        try Data("three".utf8).write(to: share.nextPlace)
        share.add(fileNamed: "photo.jpg")
        try share.leave(at: place)
        #expect(!FileManager.default.fileExists(atPath: share.folder.path))

        let taken = try #require(Share.take(from: place))
        #expect(taken.text == "Look\nhttps://example.com/")
        #expect(taken.files.map(\.name) == ["../photo.jpg", "not given.pdf", "photo.jpg"])
        #expect(
            try taken.files.map { try $0.place.map { try String(contentsOf: $0, encoding: .utf8) } }
                == ["one", nil, "three"])
        #expect(taken.files[0].place?.deletingLastPathComponent().path == taken.folder.path)
        #expect(Share.take(from: place) == nil)

        taken.discard()
        #expect(!FileManager.default.fileExists(atPath: taken.folder.path))
    }

    @Test func theLastShareTakesThePlaceOfTheOneBefore() throws {
        for text in ["one", "two"] {
            var share = try Share()
            share.add(text: text)
            try share.leave(at: place)
        }
        let taken = try #require(Share.take(from: place))
        defer { taken.discard() }
        #expect(taken.text == "two")
    }
}
