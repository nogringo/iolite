import IoliteShared
import UIKit
import UniformTypeIdentifiers

/// Leaves what the user shares where iolite takes it, then opens iolite, which
/// asks which conversation it is for.
final class ShareViewController: UIViewController {
  private var sharing: Task<Void, Never>?

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    let spinner = UIActivityIndicatorView(style: .large)
    spinner.startAnimating()
    spinner.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(spinner)
    NSLayoutConstraint.activate([
      spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
    ])
  }

  // iolite is opened through the window, which the view has from here on
  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if sharing == nil { sharing = Task { await share() } }
  }

  /// The user may close the sheet while a film comes from iCloud.
  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    sharing?.cancel()
  }

  private func share() async {
    do {
      var share = try Share()
      do {
        for item in extensionContext?.inputItems as? [NSExtensionItem] ?? [] {
          for provider in item.attachments ?? [] {
            await add(provider, to: &share)
            try Task.checkCancellation()
          }
        }
        try share.leave()
      } catch {
        share.discard()
        throw error
      }
      await openIolite()
      extensionContext?.completeRequest(returningItems: nil)
    } catch {
      extensionContext?.cancelRequest(withError: error)
    }
  }

  private func add(_ provider: NSItemProvider, to share: inout Share) async {
    // a file of the Files app may also be a text, and has an address
    if !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
      if let link = try? await provider.load(URL.self) { return share.add(text: link.absoluteString) }
      if let text = try? await provider.load(String.self) { return share.add(text: text) }
    }
    let name = try? await provider.copyFile(to: share.nextPlace)
    share.add(fileNamed: name ?? provider.suggestedName ?? "")
  }

  /// An extension has no other way to open its app. Where it does not work,
  /// iolite takes the share the next time it is in front.
  private func openIolite() async {
    guard let url = URL(string: "com.nogringo.iolite:share") else { return }
    var responder: UIResponder? = self
    while let current = responder {
      if let application = current as? UIApplication {
        await application.open(url)
        return
      }
      responder = current.next
    }
  }
}

extension NSItemProvider {
  fileprivate func load<Value: _ObjectiveCBridgeable>(_ type: Value.Type) async throws -> Value?
  where Value._ObjectiveCType: NSItemProviderReading {
    guard canLoadObject(ofClass: type) else { return nil }
    return try await withCheckedThrowingContinuation { continuation in
      _ = loadObject(ofClass: type) { value, error in
        if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: value) }
      }
    }
  }

  /// Copies the file it gives to `place`, and gives its name.
  fileprivate func copyFile(to place: URL) async throws -> String {
    // a live photo is also a folder, and a file its address
    let type = registeredTypeIdentifiers.first {
      guard let type = UTType($0) else { return false }
      return type.conforms(to: .data) && !type.conforms(to: .url)
    }
    guard let type = type ?? registeredTypeIdentifiers.first else { throw CocoaError(.fileNoSuchFile) }
    let name = try await withCheckedThrowingContinuation { continuation in
      _ = loadFileRepresentation(forTypeIdentifier: type) { file, error in
        // the file is gone once this returns
        continuation.resume(
          with: Result {
            guard let file else { throw error ?? CocoaError(.fileNoSuchFile) }
            try FileManager.default.copyItem(at: file, to: place)
            return file.lastPathComponent
          })
      }
    }
    try Self.unarchiveImage(at: place)
    return name
  }

  /// An app that shares an image it holds in memory gives an archive of the
  /// object, whatever the type says.
  private static func unarchiveImage(at place: URL) throws {
    let content = try Data(contentsOf: place, options: .alwaysMapped)
    guard content.starts(with: Data("bplist".utf8)),
      let image = try? NSKeyedUnarchiver.unarchivedObject(ofClass: UIImage.self, from: content),
      let png = image.pngData()
    else { return }
    try png.write(to: place)
  }
}
