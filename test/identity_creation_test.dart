import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/file_servers.dart';
import 'package:iolite/src/config.dart';
import 'package:iolite/src/identity_creation.dart';

void main() {
  final own = RelayUrl.parse('wss://own.example.com');
  final inbox = RelayUrl.parse('wss://inbox.example.com');
  final indexer = RelayUrl.parse('wss://indexer.example.com');

  test('a new identity says where it writes and where it receives', () async {
    final signer = const Bip340SignerFactory().createWithNewKeyPair();
    final [relayList, dmRelays, blossomServers] = await newIdentityLists(
      signer: signer,
      relays: [own],
      messageRelays: [inbox, own],
      blossomServers: ['https://one.example.com', 'https://two.example.com'],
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

    expect(blossomServers.event.kind, 10063);
    expect(blossomServersOf(blossomServers.event), [
      'https://one.example.com',
      'https://two.example.com',
    ]);
    expect(blossomServers.relays, [own, indexer]);

    for (final (:event, relays: _) in [relayList, dmRelays, blossomServers]) {
      expect(event.pubkey, signer.publicKey);
      expect(await Bip340EventVerifier().verify(event), isTrue);
    }
  });

  test('a new identity receives files where it is told to', () async {
    final signer = const Bip340SignerFactory().createWithNewKeyPair();
    final lists = await newIdentityLists(
      signer: signer,
      relays: [own],
      messageRelays: [inbox],
      blossomServers: defaultBlossomServers,
      indexers: [indexer],
    );
    expect(lists, hasLength(3), reason: 'no inbox server, no list');

    final [_, _, _, inboxServers] = await newIdentityLists(
      signer: signer,
      relays: [own],
      messageRelays: [inbox],
      blossomServers: defaultBlossomServers,
      inboxServers: ['https://files.example.com'],
      indexers: [indexer],
    );
    expect(inboxServers.event.kind, kInboxServersKind);
    expect(inboxServers.event.tags, [
      ['server', 'https://files.example.com'],
    ]);
    expect(inboxServers.relays, [own, indexer]);
  });

  test('the scheduler of a server is read from the nprofile it logs', () {
    const pubkey =
        '25c75b8453b318c591ac8a09455fcdf96d9582d1636e4c0df87c5d43963f26d4';
    final nprofile = Nprofile(
      pubkey: pubkey,
      relays: ['wss://files.example.com/scheduler'],
    ).encode();
    expect(schedulerIn(nprofile), (
      pubkey: pubkey,
      relay: RelayUrl.parse('wss://files.example.com/scheduler'),
    ));
    expect(schedulerIn(Npub(pubkey).encode()), isNull);
    expect(schedulerIn(''), isNull);
  });

  test('all that iolite proposes of a server is on the same one', () {
    expect(
      {
        for (final address in [
          ioliteRelay,
          defaultInboxServer,
          pushServer,
          proposedScheduler.relay,
        ])
          Uri.parse(address).host,
      },
      {'inbox.iolite.uid.ovh'},
    );
  });

  test('the relay of iolite alone gets both the messages and the data by '
      'default', () {
    expect(
      {
        ...fallbackRelays,
        ...defaultMessageRelays,
      }.intersection({...recommendedDataRelays, ...otherDataRelays}),
      {ioliteRelay},
    );
  });
}
