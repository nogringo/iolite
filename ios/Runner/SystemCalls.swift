import AVFAudio
import CallKit
import Flutter
import IoliteShared
import PushKit
import Security
import UIKit
import WebRTC
import flutter_webrtc

/// The calls out of iolite, by CallKit: it rings for them, lets iolite have the
/// microphone, and shows them on the lock screen. The notification service
/// extension has iOS start iolite for a call that comes while it is closed.
///
/// The iOS side of lib/src/calls/system_calls.dart, all on the main thread.
final class SystemCalls: NSObject {
  static let shared = SystemCalls()

  private final class Call {
    let note: CallNote
    /// Whether CallKit rings for it, until the user answers.
    var isRinging: Bool
    /// Whether CallKit answered about it: it only ends a call it has.
    var isReported: Bool
    var ended: CXCallEndedReason?
    /// Whether the user makes it, as far as CallKit knows.
    let isOutgoing: Bool
    var name: String
    /// Whether the Dart side follows it.
    var isTaken = false
    /// Whether CallKit refused it, and iolite takes the sound by itself.
    var isAlone = false
    var isMuted = false
    var isOnSpeaker: Bool
    var isConnected = false
    var ringsBack = false

    init(_ note: CallNote, name: String, rings: Bool) {
      self.note = note
      self.name = name
      isRinging = rings
      isReported = !rings
      isOutgoing = !rings
      isOnSpeaker = note.isVideo
    }
  }

  private lazy var provider: CXProvider = {
    let configuration = CXProviderConfiguration()
    configuration.supportsVideo = true
    configuration.maximumCallGroups = 1
    configuration.maximumCallsPerCallGroup = 1
    configuration.supportedHandleTypes = [.generic]
    // iOS would keep who the user calls in its list, and send it to iCloud
    configuration.includesCallsInRecents = false
    configuration.iconTemplateImageData = UIImage(named: "CallIcon")?.pngData()
    let provider = CXProvider(configuration: configuration)
    provider.setDelegate(self, queue: nil)
    return provider
  }()
  private let controller = CXCallController()
  private var registry: PKPushRegistry?
  private var channel: FlutterMethodChannel?

  /// What the Dart side has to hear once it listens.
  private var untold: [() -> Void] = []
  private var isHeard = false

  /// Starts Flutter when iOS started the app without a screen.
  private var wakeFlutter: () -> Void = {}

  private var call: Call?
  /// The calls that ended: a push may still come for them.
  private var over: [UUID] = []

  /// The simulator hangs up at once: it has nothing to show a call with.
  #if targetEnvironment(simulator)
    private static let hasCallKit = false
  #else
    private static let hasCallKit = true
  #endif

  /// Whether iolite may use the microphone and the speaker.
  private var hasSound = false
  private var ringback: AVAudioPlayer?
  private var background = UIBackgroundTaskIdentifier.invalid

  /// How long the Dart side may take to follow a call that rings.
  private static let patience: TimeInterval = 25

  /// Before the app finished launching, or iOS would not give it the push it
  /// was started for.
  func start(wakeFlutter: @escaping () -> Void) {
    self.wakeFlutter = wakeFlutter
    // CallKit decides when the sound begins, and where it goes
    FlutterWebRTCPlugin.setAudioSessionManagementEnabled(false)
    let registry = PKPushRegistry(queue: .main)
    registry.delegate = self
    registry.desiredPushTypes = [.voIP]
    self.registry = registry
    NotificationCenter.default.addObserver(
      self, selector: #selector(onRouteChange), name: AVAudioSession.routeChangeNotification, object: nil)
  }

  func attach(to messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "iolite/calls", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
  }

  /// Flutter is gone with its screen.
  func detach() {
    channel = nil
    isHeard = false
    untold = []
    if let call { end(call, .failed) }
  }

  private func handle(_ method: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = method.arguments as? [String: Any] ?? [:]
    let note = (arguments["note"] as? String).flatMap(CallNote.init(json:))
    switch method.method {
    case "listen":
      isHeard = true
      let waiting = untold
      untold = []
      waiting.forEach { $0() }
    case "mayRing":
      return result(Self.openKeysWhileLocked())
    case "ringing":
      return result(call.flatMap { $0.isRinging ? $0.note.json : nil })
    case "unlock":
      return result(true)
    case "ring":
      if let note { ring(note, arguments) }
    case "hold":
      if let note { hold(note, arguments) }
    case "settle":
      if let call, call.note == note, call.isRinging { end(call, .remoteEnded) }
    case "clear":
      if let call, call.note == note { end(call, .remoteEnded) }
    default:
      return result(FlutterMethodNotImplemented)
    }
    result(nil)
  }

  private func tell(_ method: String, _ arguments: Any, then: ((Any?) -> Void)? = nil) {
    guard isHeard else {
      untold.append { [weak self] in self?.tell(method, arguments, then: then) }
      return
    }
    channel?.invokeMethod(method, arguments: arguments) { then?($0) }
  }

  // MARK: What iolite asks

  /// A call iolite heard of by itself.
  private func ring(_ note: CallNote, _ arguments: [String: Any]) {
    guard Self.hasCallKit, call == nil, !over.contains(note.uuid) else { return }
    let name = arguments["name"] as? String ?? ""
    let call = Call(note, name: name, rings: true)
    call.isTaken = true
    self.call = call
    RungCalls.add(note.id)
    report(call, Self.update(note, name: name, identity: arguments["identity"] as? String))
  }

  private func report(_ call: Call, _ update: CXCallUpdate, _ completion: @escaping () -> Void = {}) {
    provider.reportNewIncomingCall(with: call.note.uuid, update: update) { [weak self] error in
      DispatchQueue.main.async {
        call.isReported = true
        if let error {
          // a focus of the user keeps the call silent: it still rings in
          // iolite, for who looks at it
          NSLog("CallKit does not ring: \(error)")
          if self?.call === call, call.isRinging { self?.call = nil }
        } else if let reason = call.ended {
          self?.provider.reportCall(with: call.note.uuid, endedAt: nil, reason: reason)
        }
        completion()
      }
    }
  }

  /// The state of the call that the user made or answered.
  private func hold(_ note: CallNote, _ arguments: [String: Any]) {
    if let call, call.note != note { end(call, .remoteEnded) }
    guard !over.contains(note.uuid) else { return }
    let name = arguments["name"] as? String ?? ""
    let call = self.call ?? begin(note, name: name)
    call.isTaken = true
    if call.isRinging {
      // in iolite, not where CallKit rings
      call.isRinging = false
      request(CXAnswerCallAction(call: note.uuid), of: call)
    }
    if let isOn = arguments["microphoneOn"] as? Bool, isOn == call.isMuted {
      call.isMuted = !isOn
      mute(call)
    }
    if let isOn = arguments["speakerOn"] as? Bool, isOn != call.isOnSpeaker {
      call.isOnSpeaker = isOn
      if hasSound { route(toSpeaker: isOn) }
    }
    if arguments["connectedAt"] is Int, !call.isConnected {
      call.isConnected = true
      if call.isOutgoing { provider.reportOutgoingCall(with: note.uuid, connectedAt: nil) }
    }
    if call.isOutgoing, call.name != name {
      // it was an npub until its profile came
      call.name = name
      provider.reportCall(with: note.uuid, updated: Self.update(note, name: name, identity: nil))
    }
    call.ringsBack = arguments["ringsBack"] as? Bool ?? false
    ringBack()
    UIDevice.current.isProximityMonitoringEnabled = arguments["atEar"] as? Bool ?? false
  }

  /// Tells CallKit of a call it did not ring for: the user makes it, or
  /// answered in iolite one that is silent.
  private func begin(_ note: CallNote, name: String) -> Call {
    let call = Call(note, name: name, rings: false)
    self.call = call
    guard Self.hasCallKit else {
      goAlone(call)
      return call
    }
    let action = CXStartCallAction(call: note.uuid, handle: CXHandle(type: .generic, value: name))
    action.isVideo = note.isVideo
    request(action, of: call)
    return call
  }

  private func request(_ action: CXCallAction, of call: Call) {
    controller.request(CXTransaction(action: action)) { [weak self] error in
      guard let error else { return }
      NSLog("CallKit did not take the call: \(error)")
      DispatchQueue.main.async { self?.goAlone(call) }
    }
  }

  private func goAlone(_ call: Call) {
    guard self.call === call, !hasSound else { return }
    call.isAlone = true
    configureSound(for: call)
    try? AVAudioSession.sharedInstance().setActive(true)
    takeSound()
  }

  private func mute(_ call: Call) {
    if call.isAlone { return }
    let action = CXSetMutedCallAction(call: call.note.uuid, muted: call.isMuted)
    controller.request(CXTransaction(action: action)) { _ in }
  }

  private func end(_ call: Call, _ reason: CXCallEndedReason) {
    if call.isReported {
      provider.reportCall(with: call.note.uuid, endedAt: nil, reason: reason)
    } else {
      call.ended = reason
    }
    forget(call)
  }

  private func forget(_ call: Call) {
    guard self.call === call else { return }
    self.call = nil
    over = over.suffix(20) + [call.note.uuid]
    ringBack()
    UIDevice.current.isProximityMonitoringEnabled = false
    if call.isAlone {
      dropSound()
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    // the other may still have to hear of it, or the user that they missed it
    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
      if self?.call == nil { self?.letSleep() }
    }
  }

  private static func update(_ note: CallNote, name: String, identity: String?) -> CXCallUpdate {
    let update = CXCallUpdate()
    update.remoteHandle = CXHandle(type: .generic, value: name)
    update.localizedCallerName = identity.map { "\(name) (\($0))" } ?? name
    update.hasVideo = note.isVideo
    update.supportsHolding = false
    update.supportsGrouping = false
    update.supportsUngrouping = false
    update.supportsDTMF = false
    return update
  }

  // MARK: The time to answer

  /// A call that rings does not keep iOS from suspending the app.
  private func stayAwake() {
    guard background == .invalid else { return }
    background = UIApplication.shared.beginBackgroundTask(withName: "call") { [weak self] in
      self?.letSleep()
    }
  }

  private func letSleep() {
    guard background != .invalid else { return }
    UIApplication.shared.endBackgroundTask(background)
    background = .invalid
  }

  /// The keys of flutter_secure_storage, where iolite left them before it could
  /// ring: only an unlocked phone could read them. An update in place never
  /// leaves the user without their keys. True when a locked phone reads them.
  private static func openKeysWhileLocked() -> Bool {
    let kept: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "flutter_secure_storage_service",
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked,
    ]
    let wanted = [kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
    let status = SecItemUpdate(kept as CFDictionary, wanted as CFDictionary)
    if status != errSecSuccess, status != errSecItemNotFound {
      NSLog("The keys stay out of reach of a locked phone: \(status)")
    }
    return status == errSecSuccess || status == errSecItemNotFound
  }

  // MARK: Sound

  private func configureSound(for call: Call) {
    do {
      try AVAudioSession.sharedInstance().setCategory(
        .playAndRecord, mode: .voiceChat,
        // which leaves a headset alone
        options: call.isOnSpeaker ? [.allowBluetoothHFP, .defaultToSpeaker] : [.allowBluetoothHFP])
    } catch {
      NSLog("The sound of a call was not set up: \(error)")
    }
  }

  private func takeSound() {
    hasSound = true
    applySound()
    ringBack()
    noteRoute()
  }

  private func dropSound() {
    hasSound = false
    applySound()
    ringBack()
  }

  /// WebRTC takes the microphone only once CallKit gave it. Again for each call:
  /// the module does not exist before the first one.
  func applySound() {
    #if targetEnvironment(simulator)
      // which has the older module of WebRTC
      let session = RTCAudioSession.sharedInstance()
      session.useManualAudio = true
      if hasSound != session.isAudioEnabled {
        hasSound
          ? session.audioSessionDidActivate(session.session) : session.audioSessionDidDeactivate(session.session)
        session.isAudioEnabled = hasSound
      }
    #else
      let sound = ObjCBool(hasSound)
      let status = FlutterWebRTCPlugin.sharedSingleton()?.peerConnectionFactory?.audioDeviceModule
        .setEngineAvailability(
          RTCAudioEngineAvailability(isInputAvailable: sound, isOutputAvailable: sound))
      if let status, status != 0 { NSLog("WebRTC did not follow the sound: \(status)") }
    #endif
  }

  private func route(toSpeaker isOn: Bool) {
    guard let call else { return }
    let session = AVAudioSession.sharedInstance()
    if !isOn, session.categoryOptions.contains(.defaultToSpeaker) { configureSound(for: call) }
    do {
      try session.overrideOutputAudioPort(isOn ? .speaker : .none)
    } catch {
      NSLog("The sound of a call stays where it is: \(error)")
    }
  }

  @objc private func onRouteChange() {
    DispatchQueue.main.async { self.noteRoute() }
  }

  /// The user may choose where the sound goes in CallKit, or put a headset on.
  private func noteRoute() {
    guard let call, hasSound else { return }
    let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
    let isOnSpeaker = outputs.contains { $0.portType == .builtInSpeaker }
    guard !outputs.isEmpty, isOnSpeaker != call.isOnSpeaker else { return }
    call.isOnSpeaker = isOnSpeaker
    tell("speaker", ["note": call.note.json, "isOn": isOnSpeaker])
  }

  /// What the user hears until the other answers.
  private func ringBack() {
    guard let call, call.ringsBack, hasSound else {
      ringback?.stop()
      ringback = nil
      return
    }
    guard ringback == nil,
      let path = Bundle.main.path(
        forResource: FlutterDartProject.lookupKey(forAsset: "assets/sounds/ringback.wav"), ofType: nil)
    else { return }
    ringback = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
    ringback?.numberOfLoops = -1
    ringback?.play()
  }
}

// MARK: - The calls the notification service extension found

extension SystemCalls: PKPushRegistryDelegate {
  /// The pushes go to the extension, by the token of the notifications.
  func pushRegistry(
    _ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType
  ) {}

  func pushRegistry(
    _ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload,
    for type: PKPushType, completion: @escaping () -> Void
  ) {
    take(payload.dictionaryPayload, completion)
  }

  /// iOS stops an app that reports no call here, whatever the reason.
  func take(_ payload: [AnyHashable: Any], _ completion: @escaping () -> Void) {
    guard let ringing = RingingCall(payload: payload) else {
      return reportNothing(CXCallUpdate(), completion)
    }
    let note = ringing.note
    let update = Self.update(note, name: ringing.name, identity: ringing.identity)
    if call?.note == note {
      // iolite heard of it first: CallKit says that it has it
      return provider.reportNewIncomingCall(with: note.uuid, update: update) { _ in completion() }
    }
    guard call == nil, !over.contains(note.uuid) else { return reportNothing(update, completion) }

    let call = Call(note, name: ringing.name, rings: true)
    self.call = call
    stayAwake()
    report(call, update, completion)
    var arguments = ["note": note.json]
    arguments["wrap"] = ringing.wrap
    tell("ring", arguments) { [weak self] taken in
      call.isTaken = taken as? Bool ?? false
      if !call.isTaken, self?.call === call { self?.end(call, .remoteEnded) }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience) { [weak self] in
      if !call.isTaken, self?.call === call { self?.end(call, .failed) }
    }
    wakeFlutter()
  }

  private func reportNothing(_ update: CXCallUpdate, _ completion: @escaping () -> Void) {
    let id = UUID()
    provider.reportNewIncomingCall(with: id, update: update) { [weak self] _ in
      self?.provider.reportCall(with: id, endedAt: nil, reason: .remoteEnded)
      completion()
    }
  }
}

// MARK: - What the user does in CallKit

extension SystemCalls: CXProviderDelegate {
  func providerDidReset(_ provider: CXProvider) {
    guard let call else { return }
    forget(call)
    dropSound()
    tell("hangUp", ["note": call.note.json])
  }

  func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
    guard let call, call.note.uuid == action.callUUID else { return action.fail() }
    configureSound(for: call)
    action.fulfill()
    provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: nil)
    if call.isConnected { provider.reportOutgoingCall(with: action.callUUID, connectedAt: nil) }
    if call.isMuted { mute(call) }
    // what iolite does not support, which the action does not say
    let update = Self.update(call.note, name: call.name, identity: nil)
    provider.reportCall(with: action.callUUID, updated: update)
  }

  func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
    guard let call, call.note.uuid == action.callUUID else { return action.fail() }
    configureSound(for: call)
    if call.isRinging {
      call.isRinging = false
      tell("answer", ["note": call.note.json])
    }
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    action.fulfill()
    guard let call, call.note.uuid == action.callUUID else { return }
    stayAwake()
    forget(call)
    tell("hangUp", ["note": call.note.json])
  }

  func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
    guard let call, call.note.uuid == action.callUUID else { return action.fail() }
    if call.isMuted != action.isMuted {
      call.isMuted = action.isMuted
      tell("microphone", ["note": call.note.json, "isOn": !action.isMuted])
    }
    action.fulfill()
  }

  func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
    takeSound()
  }

  func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
    dropSound()
  }
}
