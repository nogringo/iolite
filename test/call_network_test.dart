import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/calls/call_network.dart';

/// An offer of WebRTC on a phone, with a VPN on (10.111.0.2) and mobile data
/// (2001:db8::7).
const _offer = [
  'v=0',
  'o=- 1 2 IN IP4 127.0.0.1',
  's=-',
  'm=audio 60181 UDP/TLS/RTP/SAVPF 111',
  'c=IN IP4 203.0.113.7',
  'a=rtcp:60182 IN IP4 203.0.113.7',
  'a=candidate:1 1 udp 2122260223 10.111.0.2 52628 typ host generation 0 network-id 7',
  'a=candidate:2 1 udp 2122187263 fd00:111::2 57790 typ host generation 0 network-id 8',
  'a=candidate:3 1 udp 2122194687 127.0.0.1 53618 typ host generation 0 network-id 1',
  'a=candidate:4 1 tcp 1518280447 2001:db8::7 9 typ host tcptype active generation 0 network-id 3',
  'a=candidate:5 1 udp 1685921535 203.0.113.7 60181 typ srflx raddr 192.0.2.16 rport 33077 generation 0',
  'a=candidate:6 1 udp 1685921535 198.51.100.4 60181 typ srflx raddr 10.111.0.2 rport 52628 generation 0',
  'a=candidate:7 1 udp 41885439 198.51.100.9 50000 typ relay raddr 203.0.113.7 rport 60181 generation 0',
  'a=ice-ufrag:abcd',
  '',
];

void main() {
  final vpn = VpnAddresses(['10.111.0.2', 'fd00:111:0:0:0:0:0:2%tun0']);

  test('an offer only holds the addresses of the VPN', () {
    expect(vpn.clean(_offer.join('\r\n')).split('\r\n'), [
      ..._offer.sublist(0, 4),
      'c=IN IP4 0.0.0.0',
      'a=rtcp:9 IN IP4 0.0.0.0',
      _offer[6],
      _offer[7],
      _offer[11],
      _offer[12].replaceFirst('raddr 203.0.113.7', 'raddr 0.0.0.0'),
      'a=ice-ufrag:abcd',
      '',
    ]);
  });

  test('so do the candidates told later', () {
    String late(int line) => _offer[line].substring('a='.length);
    expect(vpn.withoutOthers(late(6)), late(6));
    expect(vpn.withoutOthers(late(9)), isNull);
    expect(vpn.withoutOthers(late(10)), isNull);
    expect(vpn.withoutOthers('candidate:nothing known'), isNull);
  });

  test('a hidden address leaves only that of the server', () {
    final hidden = VpnAddresses(const []);
    final offer = hidden.clean(_offer.join('\r\n'));
    expect(offer.split('\r\n').where((line) => line.contains('candidate')), [
      _offer[12].replaceFirst('raddr 203.0.113.7', 'raddr 0.0.0.0'),
    ]);
    for (final address in ['203.0.113.7', '192.0.2.16', '10.111.0.2', '2001']) {
      expect(offer, isNot(contains(address)));
    }
  });

  testWidgets('asks the platform, where it can tell', (tester) async {
    List<String>? answer;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('iolite/network'),
      (call) async => answer,
    );
    expect(await findVpn(), isNull);
    answer = ['10.111.0.2'];
    expect(await findVpn(), isNotNull);
  });
}
