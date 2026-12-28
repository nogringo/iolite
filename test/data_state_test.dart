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
  final NostrSigner key;
  final _store = SqliteLocalStore.inMemory();

  late final _outbox = DataOutbox(
    store: _store,
    queue: _Queue(relay),
    account: 'user',
    keys: () => {key.publicKey},
    onChanged: () {},
    onTaken: () {},
  )..relays = [relay.url];

  late final deletions = DataDeletions(
    outbox: _outbox,
    queue: _Queue(relay),
    account: 'user',
    signerOf: (_) => key,
    wait: _never,
    isClosed: () => false,
  );

  late final state = DataState(
    store: ChatStore(_store),
    outbox: _outbox,
    deletions: deletions,
    keys: () => [key],
    publish: (event) async => relay.publish(event),
    wait: _never,
    onSet: (_) {},
    onReplaced: (_, _, _) {},
    isClosed: () => false,
  );

  _Device(this.relay, this.key);

  String? get content => state[_name]?.content;

  Future<void> receive(Nip01Event event) async {
    final data = (await openData(key, event))!;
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

  setUp(() {
    final key = const Bip340SignerFactory().createWithNewKeyPair();
    relay = MockRelay();
    phone = _Device(relay, key);
    laptop = _Device(relay, key);
  });

  tearDown(() async {
    await phone.close();
    await laptop.close();
  });

  List<Nip01Event> kept() => relay.matchingEvents(
    Filter(kinds: [kDataStateKind], authors: [phone.key.publicKey]),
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
              final left = await openData(phone.key, kept().single);
              expect(left!['content'], 'b');
            },
          );
        }
      }
    }
  });
}
