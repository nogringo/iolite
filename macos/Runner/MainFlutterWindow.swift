import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var originWhenPressed: NSPoint?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    ApplePush.shared.attach(to: flutterViewController.engine.binaryMessenger)
    CallNetworks.attach(to: flutterViewController.engine.binaryMessenger)
    replaceTitleBar(messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }

  /// The headers of iolite take its place (lib/src/ui/window_header.dart).
  private func replaceTitleBar(messenger: FlutterBinaryMessenger) {
    styleMask.insert(.fullSizeContentView)
    titlebarAppearsTransparent = true
    titleVisibility = .hidden
    titlebarSeparatorStyle = .none
    toolbarStyle = .unified
    addToolbar()

    let channel = FlutterMethodChannel(name: "iolite/window", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "doubleClick" else { return result(FlutterMethodNotImplemented) }
      self?.titleBarDoubleClicked()
      result(nil)
    }
    let center = NotificationCenter.default
    center.addObserver(
      forName: NSWindow.willEnterFullScreenNotification, object: self, queue: .main
    ) { [weak self] _ in
      // it would stay over the header
      self?.toolbar = nil
      channel.invokeMethod("fullScreen", arguments: true)
    }
    center.addObserver(
      forName: NSWindow.willExitFullScreenNotification, object: self, queue: .main
    ) { _ in
      channel.invokeMethod("fullScreen", arguments: false)
    }
    center.addObserver(
      forName: NSWindow.didExitFullScreenNotification, object: self, queue: .main
    ) { [weak self] _ in
      // any sooner, it leaves the buttons where they are
      self?.addToolbar()
    }
  }

  /// Empty: it lowers the buttons of the window to the middle of the headers.
  private func addToolbar() {
    toolbar = NSToolbar(identifier: "header")
  }

  private func titleBarDoubleClicked() {
    guard !styleMask.contains(.fullScreen) else { return }
    switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
    case "None": break
    case "Minimize": performMiniaturize(nil)
    default: performZoom(nil)
    }
  }

  /// The system moves the window by its headers, buttons included, and Flutter
  /// would take the end of that for a click. A resize from the left or the bottom
  /// moves the origin too, but needs its real release: it follows the pointer.
  override func sendEvent(_ event: NSEvent) {
    if event.type == .leftMouseDown {
      originWhenPressed = frame.origin
    } else if event.type == .leftMouseUp, let origin = originWhenPressed {
      originWhenPressed = nil
      if origin != frame.origin, !inLiveResize,
        let drag = event.away(as: .leftMouseDragged),
        let release = event.away(as: .leftMouseUp)
      {
        super.sendEvent(drag)
        return super.sendEvent(release)
      }
    }
    super.sendEvent(event)
  }
}

extension NSEvent {
  /// The same event, far from anything in the window.
  fileprivate func away(as type: NSEvent.EventType) -> NSEvent? {
    .mouseEvent(
      with: type, location: NSPoint(x: -1000, y: -1000), modifierFlags: modifierFlags,
      timestamp: timestamp, windowNumber: windowNumber, context: nil, eventNumber: eventNumber,
      clickCount: clickCount, pressure: 0)
  }
}
