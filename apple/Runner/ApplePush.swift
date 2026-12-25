#if os(iOS)
  import Flutter
  import UIKit
#else
  import Cocoa
  import FlutterMacOS
#endif
import IoliteShared
import UserNotifications

/// Notifications through Apple, for lib/src/push/apple_push.dart. The
/// notification service extension shows what the pushes bring: this side gets
/// the device token, the callback of the push server, and the taps.
final class ApplePush: NSObject, UNUserNotificationCenterDelegate {
  static let shared = ApplePush()

  private var channel: FlutterMethodChannel?
  private var token: String?
  private var launchPayload: String?

  /// The identity whose messages the user has before their eyes.
  private var shownIdentity: String?

  /// The identities that want pushes share the one token of the app. The last
  /// one to leave keeps it: Apple would give another one, and keep taking
  /// pushes for this one.
  private static let instancesKey = "iolite.push.instances"
  private var instances: [String] {
    get { UserDefaults.standard.stringArray(forKey: Self.instancesKey) ?? [] }
    set { UserDefaults.standard.set(newValue, forKey: Self.instancesKey) }
  }

  /// After the plugins: one of them would otherwise take the taps.
  func attach(to messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "iolite/apple_push", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
    UNUserNotificationCenter.current().delegate = self
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any] ?? [:]
    let reply: (Any?) -> Void = { value in DispatchQueue.main.async { result(value) } }
    switch call.method {
    case "mayNotify":
      mayNotify(asks: arguments["asks"] as? Bool ?? false, reply: reply)
    case "register":
      guard let instance = arguments["instance"] as? String else { return result(nil) }
      if !instances.contains(instance) { instances.append(instance) }
      registerForRemoteNotifications()
      if token != nil { sendEndpoint() }
      result(nil)
    case "unregister":
      let instance = arguments["instance"] as? String
      instances.removeAll { $0 == instance }
      result(nil)
    case "openSettings":
      openSettings()
      result(nil)
    case "saveKey":
      guard let pubkey = arguments["pubkey"] as? String,
        let secret = (arguments["secret"] as? FlutterStandardTypedData)?.data
      else { return result(false) }
      result(IdentityKeys.save(secret, for: pubkey) == errSecSuccess)
    case "keepKeys":
      IdentityKeys.keepOnly(Set(arguments["pubkeys"] as? [String] ?? []))
      result(nil)
    case "readBook":
      result(SharedPlaces.bookURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) })
    case "writeBook":
      guard let url = SharedPlaces.bookURL, let book = arguments["book"] as? String else {
        return result(nil)
      }
      do {
        try Data(book.utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        result(nil)
      } catch {
        result(FlutterError(code: "unwritten", message: "\(error)", details: nil))
      }
    case "show":
      shownIdentity = arguments["pubkey"] as? String
      result(nil)
    case "post":
      post(arguments, reply: reply)
    case "cancel":
      guard let tag = arguments["tag"] as? String else { return result(nil) }
      cancel(tag, reply: reply)
    case "shown":
      UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
        reply(Array(Set(delivered.map { $0.request.content.threadIdentifier })))
      }
    case "launchPayload":
      result(launchPayload)
      launchPayload = nil
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func mayNotify(asks: Bool, reply: @escaping (Any?) -> Void) {
    let center = UNUserNotificationCenter.current()
    center.getNotificationSettings { settings in
      switch settings.authorizationStatus {
      case .notDetermined where asks:
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in reply(granted) }
      case .notDetermined, .denied:
        reply(false)
      default:
        reply(true)
      }
    }
  }

  private func registerForRemoteNotifications() {
    DispatchQueue.main.async {
      #if os(iOS)
        UIApplication.shared.registerForRemoteNotifications()
      #else
        NSApplication.shared.registerForRemoteNotifications()
      #endif
    }
  }

  private func openSettings() {
    #if os(iOS)
      let address: String
      if #available(iOS 16.0, *) {
        address = UIApplication.openNotificationSettingsURLString
      } else {
        address = UIApplication.openSettingsURLString
      }
      if let url = URL(string: address) { UIApplication.shared.open(url) }
    #else
      let address = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
      if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    #endif
  }

  // MARK: What the app delegate passes on

  func didRegister(deviceToken: Data) {
    token = deviceToken.map { String(format: "%02x", $0) }.joined()
    sendEndpoint()
  }

  func didFailToRegister(error: Error) {
    refuseEndpoint(error)
  }

  private func refuseEndpoint(_ error: Error) {
    channel?.invokeMethod(
      "endpointRefused", arguments: ["instances": instances, "reason": error.localizedDescription])
  }

  /// Only the callback of the push server comes to the app: the extension
  /// shows the rest.
  func didReceiveRemoteNotification(_ userInfo: [AnyHashable: Any]) {
    guard let callback = userInfo["callback"] as? String,
      let content = try? JSONSerialization.data(withJSONObject: ["callback": callback])
    else { return }
    channel?.invokeMethod(
      "push",
      arguments: ["instances": instances, "content": FlutterStandardTypedData(bytes: content)])
  }

  private func sendEndpoint() {
    guard let token else { return }
    let keys: PushKeys
    do {
      keys = try PushKeys.ofThisDevice()
    } catch {
      // never without: Apple would read the pushes
      return refuseEndpoint(error)
    }
    channel?.invokeMethod(
      "endpoint",
      arguments: [
        "instances": instances,
        "token": token,
        "topic": Bundle.main.bundleIdentifier ?? "",
        "sandbox": PushEnvironment.isSandbox,
        "p256dh": keys.publicKey.base64URLEncodedString(),
        "auth": keys.auth.base64URLEncodedString(),
      ])
  }

  // MARK: Notifications of the app itself, for lib/src/push/notification_shelf.dart

  private func post(_ arguments: [String: Any], reply: @escaping (Any?) -> Void) {
    guard let tag = arguments["tag"] as? String else { return reply(nil) }
    let content = UNMutableNotificationContent()
    content.title = arguments["title"] as? String ?? ""
    content.subtitle = arguments["subtitle"] as? String ?? ""
    content.body = arguments["body"] as? String ?? ""
    content.threadIdentifier = tag
    content.userInfo = ["payload": arguments["payload"] as? String ?? ""]
    if arguments["alerts"] as? Bool ?? false { content.sound = .default }
    let request = UNNotificationRequest(identifier: tag, content: content, trigger: nil)
    UNUserNotificationCenter.current().add(request) { _ in reply(nil) }
  }

  /// Those of [tag], whether iolite or the extension showed them.
  private func cancel(_ tag: String, reply: @escaping (Any?) -> Void) {
    let center = UNUserNotificationCenter.current()
    center.getDeliveredNotifications { delivered in
      let ids = delivered.filter { $0.request.content.threadIdentifier == tag }
        .map { $0.request.identifier }
      center.removeDeliveredNotifications(withIdentifiers: ids + [tag])
      reply(nil)
    }
  }

  // MARK: UNUserNotificationCenterDelegate

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let content = notification.request.content
    let isEmpty = content.title.isEmpty && content.subtitle.isEmpty && content.body.isEmpty
    let isInFront = content.userInfo["pubkey"] as? String == shownIdentity && shownIdentity != nil
    // iolite asks for its own only when the user does not see the messages
    let isOwn = content.userInfo["payload"] != nil
    completionHandler(isEmpty || isInFront && !isOwn ? [] : [.banner, .list, .sound])
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    defer { completionHandler() }
    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
    let userInfo = response.notification.request.content.userInfo
    var payload = userInfo["payload"] as? String
    if payload == nil, let pubkey = userInfo["pubkey"] as? String {
      let target: [String: Any] = [
        "pubkey": pubkey,
        "conversation": userInfo["conversation"] as? String ?? NSNull(),
        // tells a tap from the one before
        "at": Int(Date().timeIntervalSince1970 * 1_000_000),
      ]
      payload = (try? JSONSerialization.data(withJSONObject: target)).map {
        String(decoding: $0, as: UTF8.self)
      }
    }
    guard let payload else { return }
    // the app may not listen yet when the tap started it
    launchPayload = payload
    channel?.invokeMethod("tap", arguments: payload)
  }
}
