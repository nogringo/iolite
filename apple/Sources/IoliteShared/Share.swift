import Foundation

/// What another app shares with iolite, in a folder of its own. The share
/// extension fills it and leaves it in the App Group, where the app takes it.
public struct Share {
    private struct Content: Codable {
        var text = ""
        var names: [String] = []
    }

    public let folder: URL
    private var content = Content()

    public var text: String { content.text }

    /// The files, in order. One that the other app could not give has no place.
    public var files: [(name: String, place: URL?)] {
        content.names.enumerated().map { at, name in
            let place = place(at)
            return (name, FileManager.default.fileExists(atPath: place.path) ? place : nil)
        }
    }

    /// An empty one, in the temporary folder.
    public init() throws {
        folder = Self.newFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private init(in folder: URL) throws {
        self.folder = folder
        content = try JSONDecoder().decode(
            Content.self, from: Data(contentsOf: folder.appendingPathComponent(Self.contentName)))
    }

    private static let contentName = "share.json"

    /// The app deletes what starts so at its next launch, if nothing did before:
    /// see lib/src/storage/local_file_io.dart.
    private static func newFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("iolite_media_\(UUID().uuidString)")
    }

    /// Where the file at [at] is. The other app picks its name, so it is not
    /// part of the path.
    private func place(_ at: Int) -> URL { folder.appendingPathComponent("\(at)") }

    /// Where the next file goes, before `add(fileNamed:)`.
    public var nextPlace: URL { place(content.names.count) }

    public mutating func add(fileNamed name: String) { content.names.append(name) }

    public mutating func add(text: String) {
        content.text += content.text.isEmpty ? text : "\n" + text
    }

    /// Leaves it for the app, in place of one it did not take.
    public func leave(at place: URL? = SharedPlaces.shareURL) throws {
        guard let place else { throw CocoaError(.fileNoSuchFile) }
        try JSONEncoder().encode(content).write(to: folder.appendingPathComponent(Self.contentName))
        try? FileManager.default.removeItem(at: place)
        try FileManager.default.moveItem(at: folder, to: place)
    }

    /// The one left for the app, once.
    public static func take(from place: URL? = SharedPlaces.shareURL) -> Share? {
        guard let place, FileManager.default.fileExists(atPath: place.path) else { return nil }
        let folder = newFolder()
        do {
            try FileManager.default.moveItem(at: place, to: folder)
            return try Share(in: folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
    }

    public func discard() { try? FileManager.default.removeItem(at: folder) }
}
