import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/chat_store.dart';
import 'package:iolite/src/chat/data_state.dart';
import 'package:iolite/src/data_keys/data_deletions.dart';
import 'package:iolite/src/data_keys/data_events.dart';
import 'package:iolite/src/data_keys/data_outbox.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

const _name = 'iolite:draft:conversation';

/// Nothing goes out before the test asks for it.
const _never = Duration(days: 1);

/// Hands [relay] at once what it is given.
class _Queue implements PublishQueue {
  final MockRelay relay;

  _Queue(this.relay);

  @override
  Future<QueuedPublish> publish(
    Nip01Event event, {
    required UrlSet relaySet,
    String? account,
  }) async {
    relay.publish(event);
    return _Queued();
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Queued implements QueuedPublish {
  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The state of the user on one of their devices, which reads the relay when
/// the test says so.
class _Device {
  final MockRelay relay;
  final List<NostrSigner> dataKeys;
  final _store = SqliteLocalStore.inMemory();

  late final _outbox = DataOutbox(
    store: _store,
    queue: _Queue(relay),
    account: 'user',
    keys: () => {for (final key in dataKeys) key.publicKey},
    onChanged: () {},
    onTaken: () {},
  )..relays = [relay.url];

  late final deletions = DataDeletions(
    outbox: _outbox,
    queue: _Queue(relay),
    account: 'user',
    signerOf: _signerOf,
    wait: _never,
    isClosed: () => false,
  );

  late DataState state = _newState();

  /// How many events the data keys signed for the state.
  var signed = 0;

  _Device(this.relay, this.dataKeys);

  DataState _newState() => DataState(
    store: ChatStore(_store),
    outbox: _outbox,
    deletions: deletions,
    keys: () => dataKeys,
    publish: (event) async {
      signed++;
      relay.publish(event);
      await _outbox.keep(event);
    },
    wait: _never,
    onSet: (_) {},
    onReplaced: (_, _, _) {},
    isClosed: () => false,
  );

  NostrSigner _signerOf(String pubkey) =>
      dataKeys.singleWhere((key) => key.publicKey == pubkey);

  String? get content => state[_name]?.content;

  Future<void> restart() async {
    state.cancel();
    state = _newState();
    await state.open();
  }

  Future<Map<String, Object?>> open(Nip01Event event) async =>
      (await openData(_signerOf(event.pubkey), event))!;

  Future<void> receive(Nip01Event event) async {
    final data = await open(event);
    await state.merge(
      data['name'] as String,
      data['content'] as String,
      createdAt: event.createdAt,
      d: event.dTag!,
      dataPubkey: event.pubkey,
    );
  }

  Future<void> close() async {
    state.cancel();
    deletions.cancel();
    await _store.close();
  }
}

/// Leaves what follows the time to happen within one second.
Future<void> _earlyInASecond() async {
  final left = 1000 - DateTime.now().millisecond;
  if (left < 300) await Future<void>.delayed(Duration(milliseconds: left));
}

void main() {
  late MockRelay relay;
  late _Device phone, laptop;

  void useDevices({int dataKeys = 1}) {
    final keys = [
      for (var i = 0; i < dataKeys; i++)
        const Bip340SignerFactory().createWithNewKeyPair(),
    ];
    relay = MockRelay();
    phone = _Device(relay, keys);
    laptop = _Device(relay, keys);
  }

  tearDown(() async {
    await phone.close();
    await laptop.close();
  });

  List<Nip01Event> kept([NostrSigner? key]) => relay.matchingEvents(
    Filter(
      kinds: [kDataStateKind],
      authors: key == null ? null : [key.publicKey],
    ),
  );

  /// Both devices write what changed, then read what the relay has, until
  /// there is nothing left to say.
  Future<void> settle() async {
    for (var i = 0; i < 4; i++) {
      await phone.state.flush();
      await laptop.state.flush();
      for (final event in kept()) {
        await phone.receive(event);
        await laptop.receive(event);
      }
    }
    await phone.deletions.flush();
    await laptop.deletions.flush();
  }

  group('two devices that write one state in the same second keep the same '
      'content, as the relay does,', () {
    for (final isKnown in [false, true]) {
      for (final (onPhone, onLaptop) in [('a', 'b'), ('b', 'a')]) {
        for (final isSent in [false, true]) {
          test(
            '"$onPhone" ${isSent ? 'sent' : 'not sent yet'} when "$onLaptop" '
            'comes, at ${isKnown ? 'one address' : 'two addresses'}',
            () async {
              useDevices();
              if (isKnown) {
                phone.state.set(_name, 'before');
                await settle();
                expect(laptop.content, 'before');
              }
              await _earlyInASecond();
              phone.state.set(_name, onPhone);
              laptop.state.set(_name, onLaptop);
              expect(
                phone.state[_name]!.createdAt,
                laptop.state[_name]!.createdAt,
              );

              if (isSent) await phone.state.flush();
              final sent = kept();
              await laptop.state.flush();
              final fromLaptop = kept().where((event) => !sent.contains(event));
              for (final event in fromLaptop.toList()) {
                await phone.receive(event);
              }
              await settle();

              expect(phone.content, 'b');
              expect(laptop.content, 'b');
              final left = await phone.open(kept().single);
              expect(left['content'], 'b');
            },
          );
        }
      }
    }
  });

  for (final (isLater, isRestarted) in [
    (false, false),
    (false, true),
    (true, false),
    (true, true),
  ]) {
    test(
      'two devices that write one state before they see each other leave it '
      'under each of their data keys'
      '${isLater ? ', one later than the other' : ''}'
      '${isRestarted ? ', the second key read after a restart' : ''}',
      () async {
        useDevices(dataKeys: 2);
        // the `d` tags are random: enough states for each order of them
        final names = {for (var i = 0; i < 16; i++) 'state $i'};
        for (final name in names) {
          phone.state.set(name, 'a');
          if (isLater) laptop.state.set(name, 'before');
          laptop.state.set(name, 'b');
        }
        await phone.state.flush();
        await laptop.state.flush();
        if (isRestarted) {
          for (final device in [phone, laptop]) {
            for (final event in kept(device.dataKeys.first)) {
              await device.receive(event);
            }
            await device.restart();
          }
        }
        await settle();

        for (final key in phone.dataKeys) {
          final left = [for (final event in kept(key)) await phone.open(event)];
          expect(left.map((data) => data['name']), unorderedEquals(names));
          expect(left.map((data) => data['content']).toSet(), {'b'});
        }
      },
    );
  }

  test('a change that goes out while a key gets the whole state is signed '
      'once', () async {
    useDevices();
    final [key] = phone.dataKeys;
    phone.state.set(_name, 'a');
    await phone.state.copyTo(key);
    expect(phone.signed, 0);

    await Future.wait([phone.state.flush(), phone.state.copyTo(key)]);
    expect(phone.signed, 1);
    expect((await phone.open(kept().single))['content'], 'a');

    // a key that joins has the rest
    final next = const Bip340SignerFactory().createWithNewKeyPair();
    phone.state.set(_name, 'b');
    await phone.state.copyTo(next);
    expect(phone.signed, 2);
    expect(kept(next), hasLength(1));
  });

  test('a read marker that covers more and was written before is written again '
      'later than the one it replaces', () async {
    useDevices();
    const marker = 'iolite:read:conversation';
    laptop.state.set(marker, '1700000009000');
    // each change is dated a second later than the one before
    for (var i = 1; i < 9; i++) {
      phone.state.set(marker, '170000000${i}000');
    }
    final replaced = phone.state[marker]!.createdAt;
    expect(laptop.state[marker]!.createdAt, lessThan(replaced));

    await laptop.state.flush();
    await phone.receive(kept().single);
    expect(phone.state[marker]!.content, '1700000009000');
    expect(phone.state[marker]!.createdAt, greaterThan(replaced));
  });
}
