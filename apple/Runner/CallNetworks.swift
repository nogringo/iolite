import Darwin
#if os(iOS)
  import Flutter
#else
  import FlutterMacOS
#endif
#if os(iOS)
  import WebRTC
  import flutter_webrtc
#endif

/// Under a VPN, WebRTC only gets to use the VPN on iOS. It would otherwise use
/// the other networks too, and tell their addresses. On macOS it does not know
/// one kind of network from another, and so cannot leave any out.
///
/// The Apple side of lib/src/calls/call_network.dart.
enum CallNetworks {
  static func attach(to messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "iolite/network", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "vpnAddresses" else { return result(FlutterMethodNotImplemented) }
        let addresses = vpnAddresses()
        #if os(iOS)
          let options = RTCPeerConnectionFactoryOptions()
          // these replace the options of webrtc_link.dart
          options.ignoreLoopbackNetworkAdapter = true
          options.ignoreWiFiNetworkAdapter = addresses != nil
          options.ignoreCellularNetworkAdapter = addresses != nil
          options.ignoreEthernetNetworkAdapter = addresses != nil
          FlutterWebRTCPlugin.sharedSingleton()?.peerConnectionFactory?.setOptions(options)
          SystemCalls.shared.applySound()
        #endif
        result(addresses)
      }
  }

  /// Nil when what goes to the internet does not go through a VPN. The system
  /// has tunnels of its own, so one that is only there says nothing.
  private static func vpnAddresses() -> [String]? {
    // addresses for documentation: nobody has them, and nothing is sent
    let used = ["192.0.2.1", "2001:db8::1"].compactMap(source(towards:))
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return nil }
    defer { freeifaddrs(list) }
    let addresses = sequence(first: list, next: { $0?.pointee.ifa_next })
      .compactMap { $0?.pointee }
      .filter { interface in
        let name = String(cString: interface.ifa_name)
        return ["utun", "ipsec", "ppp", "tun", "tap"].contains { name.hasPrefix($0) }
      }
      .compactMap { $0.ifa_addr.flatMap(text(of:)) }
      .filter(used.contains)
    return addresses.isEmpty ? nil : addresses
  }

  /// The address this device has for `host`.
  private static func source(towards host: String) -> String? {
    var hints = addrinfo()
    hints.ai_flags = AI_NUMERICHOST
    hints.ai_socktype = SOCK_DGRAM
    var found: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, "9", &hints, &found) == 0, let target = found?.pointee else { return nil }
    defer { freeaddrinfo(found) }
    let handle = socket(target.ai_family, target.ai_socktype, 0)
    guard handle >= 0 else { return nil }
    defer { close(handle) }
    guard connect(handle, target.ai_addr, target.ai_addrlen) == 0 else { return nil }
    var own = sockaddr_storage()
    var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
    return withUnsafeMutablePointer(to: &own) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        getsockname(handle, $0, &length) == 0 ? text(of: $0) : nil
      }
    }
  }

  private static func text(of address: UnsafeMutablePointer<sockaddr>) -> String? {
    var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    let length = socklen_t(address.pointee.sa_len)
    guard
      getnameinfo(address, length, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0
    else { return nil }
    return String(cString: text)
  }
}
