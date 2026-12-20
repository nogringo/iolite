import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/config.dart';
import 'package:iolite/src/identity_creation.dart';

void main() {
  final own = RelayUrl.parse('wss://own.example.com');
  final inbox = RelayUrl.parse('wss://inbox.example.com');
  final indexer = RelayUrl.parse('wss://indexer.example.com');

  test('a new identity says where it writes and where it receives', () async {
    final signer = const Bip340SignerFactory().createWithNewKeyPair();
    final [relayList, dmRelays] = await newIdentityLists(
      signer: signer,
      relays: [own],
      messageRelays: [inbox, own],
      indexers: [indexer, own],
    );

    expect(relayList.event.kind, 10002);
    expect(writeRelaysOf(relayList.event), [own]);
    expect(relayList.relays, [own, indexer]);

    // where it receives messages is read from its write relays, not indexed,
    // and is known first where the messages go
    expect(dmRelays.event.kind, 10050);
    expect(dmRelaysOf(dmRelays.event), [inbox, own]);
    expect(dmRelays.relays, [inbox, own]);

    for (final (:event, relays: _) in [relayList, dmRelays]) {
      expect(event.pubkey, signer.publicKey);
      expect(await Bip340EventVerifier().verify(event), isTrue);
    }
  });

  test('no relay gets both the messages and the data by default', () {
    expect(
      {
        ...fallbackRelays,
        ...defaultMessageRelays,
      }.intersection(recommendedDataRelays.toSet()),
      isEmpty,
    );
  });
}
