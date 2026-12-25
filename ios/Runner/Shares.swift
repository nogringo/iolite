import Flutter
import Foundation
import IoliteShared

/// What another app shares with iolite, which the share extension leaves in the
/// App Group.
///
/// The iOS side of lib/src/shares.dart.
enum Shares {
  /// Those taken and not discarded yet, by folder.
  private static var taken: [String: Share] = [:]

  static func attach(to messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "iolite/shares", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        switch call.method {
        case "take":
          result(take())
        case "discard":
          (call.arguments as? String).flatMap { taken.removeValue(forKey: $0) }?.discard()
          result(nil)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
  }

  private static func take() -> [String: Any]? {
    guard let share = Share.take() else { return nil }
    taken[share.folder.path] = share
    return [
      "text": share.text,
      "files": share.files.map { file in
        ["name": file.name].merging(file.place.map { ["path": $0.path] } ?? [:]) { $1 }
      },
      "folder": share.folder.path,
    ]
  }
}
