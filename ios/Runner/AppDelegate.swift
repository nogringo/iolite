import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var isFlutterUp = false

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    keepDataOutOfBackups()
    SystemCalls.shared.start { [weak self] in self?.wakeFlutter() }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    // the screen takes the engine that a call started
    if isFlutterUp { return }
    attach(
      to: engineBridge.pluginRegistry, messenger: engineBridge.applicationRegistrar.messenger())
  }

  /// Starts Flutter without a screen, for a call that came while iolite was
  /// closed. FlutterAppDelegate makes the engine when it is first asked for a
  /// plugin, and has none to give once a screen took it.
  private func wakeFlutter() {
    guard !isFlutterUp, let registrar = registrar(forPlugin: "iolite") else { return }
    attach(to: self, messenger: registrar.messenger())
  }

  private func attach(to registry: FlutterPluginRegistry, messenger: FlutterBinaryMessenger) {
    isFlutterUp = true
    GeneratedPluginRegistrant.register(with: registry)
    ApplePush.shared.attach(to: messenger)
    CallNetworks.attach(to: messenger)
    Shares.attach(to: messenger)
    SystemCalls.shared.attach(to: messenger)
  }

  /// Flutter stops its engine with its screen.
  func flutterStopped() {
    isFlutterUp = false
    SystemCalls.shared.detach()
  }

  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    ApplePush.shared.didRegister(deviceToken: deviceToken)
  }

  override func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    ApplePush.shared.didFailToRegister(error: error)
  }

  override func application(
    _ application: UIApplication,
    didReceiveRemoteNotification userInfo: [AnyHashable: Any],
    fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
  ) {
    ApplePush.shared.didReceiveRemoteNotification(userInfo)
    completionHandler(.noData)
  }

  /// The messages are in clear in the databases of this folder. Excluding the
  /// folder covers all that is in it, the journals of SQLite too.
  private func keepDataOutOfBackups() {
    do {
      var folder = try FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try folder.setResourceValues(values)
    } catch {
      NSLog("The data of the app could not be kept out of the backups: \(error)")
    }
  }
}
