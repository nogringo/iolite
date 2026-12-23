import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _channel = MethodChannel('iolite/network');

/// The addresses this device has in its VPN, null when iolite goes through
/// none, or cannot tell (CallNetworks.kt, CallNetworks.swift). The next
/// connection of WebRTC then keeps to the VPN, but for [goesAroundVpn].
Future<VpnAddresses?> findVpn() async {
  final isSupported =
      !kIsWeb &&
      switch (defaultTargetPlatform) {
        TargetPlatform.android ||
        TargetPlatform.iOS ||
        TargetPlatform.macOS => true,
        _ => false,
      };
  if (!isSupported) return null;
  final addresses = await _channel.invokeListMethod<String>('vpnAddresses');
  return addresses == null ? null : VpnAddresses(addresses);
}

/// WebRTC on macOS sends from every network, whatever iolite asks of it.
bool get goesAroundVpn => defaultTargetPlatform == TargetPlatform.macOS;

/// Keeps out of a call the addresses that the VPN of the user hides. With none,
/// the other only learns that of a server which carries the call.
class VpnAddresses {
  final Set<String> _addresses;

  VpnAddresses(Iterable<String> addresses)
    : _addresses = {for (final address in addresses) _normal(address)};

  /// An IPv6 address has several spellings.
  static String _normal(String address) {
    if (!address.contains(':')) return address;
    try {
      return Uri.parseIPv6Address(address.split('%').first).join('.');
    } on FormatException {
      return address;
    }
  }

  /// What of [candidate] the other may know, null for nothing.
  String? withoutOthers(String candidate) {
    // foundation, component, transport, priority, address, port, "typ", type
    final words = candidate.split(' ');
    if (words.length < 8) return null;
    final related = words.indexOf('raddr') + 1;
    switch (words[7]) {
      case 'host':
        return _addresses.contains(_normal(words[4])) ? candidate : null;
      case 'relay':
        // its related address is how the relay sees this device
        if (related > 0) words[related] = '0.0.0.0';
        return words.join(' ');
      default:
        // seen by a server, from the address it is related to
        return related > 0 && _addresses.contains(_normal(words[related]))
            ? candidate
            : null;
    }
  }

  /// The session [description] without what [withoutOthers] keeps out.
  String clean(String description) {
    const prefix = 'a=candidate:';
    return [
      for (final line in description.split('\r\n'))
        if (line.startsWith('c='))
          // the candidates say where to reach this device
          'c=IN IP4 0.0.0.0'
        else if (line.startsWith('a=rtcp:'))
          'a=rtcp:9 IN IP4 0.0.0.0'
        else if (!line.startsWith(prefix))
          line
        else if (withoutOthers(line.substring(prefix.length)) case final kept?)
          '$prefix$kept',
    ].join('\r\n');
  }
}
