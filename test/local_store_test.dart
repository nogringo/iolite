import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/storage/local_decryption_cache.dart';
import 'package:iolite/src/storage/local_publish_queue_store.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

void main() {
  late LocalStore store;

  setUp(() => store = SqliteLocalStore.inMemory());
  tearDown(() => store.close());

  test('a record is read back from its table only', () async {
    await store.write(Tables.state, {'a': '1', 'b': '2'});
    await store.write(Tables.wraps, {'a': 'other'});

    expect(await store.read(Tables.state, 'a'), '1');
    expect(await store.read(Tables.state, 'missing'), isNull);
    expect(await store.readAll(Tables.state), {'a': '1', 'b': '2'});

    await store.write(Tables.state, {'a': 'replaced'});
    await store.delete(Tables.state, ['b']);
    expect(await store.readAll(Tables.state), {'a': 'replaced'});
    expect(await store.read(Tables.wraps, 'a'), 'other');
  });

  test('clearing the decryptions of an account leaves the others', () async {
    final cache = LocalDecryptionCache(store);
    await cache.save(accountPubkey: 'aa', key: 'k1', plaintext: 'one');
    await cache.save(accountPubkey: 'aa', key: 'k2', plaintext: 'two');
    await cache.save(accountPubkey: 'ab', key: 'k1', plaintext: 'three');

    await cache.clear(accountPubkey: 'aa');

    expect(await cache.load(accountPubkey: 'aa', key: 'k1'), isNull);
    expect(await cache.load(accountPubkey: 'aa', key: 'k2'), isNull);
    expect(await cache.load(accountPubkey: 'ab', key: 'k1'), 'three');
  });

  test('the publish queue reads back the records it wrote', () async {
    final queue = LocalPublishQueueStore(store);
    await queue.put({
      'one': {
        'attempts': 2,
        'relays': ['wss://a'],
        'event': {'kind': 1059},
      },
      'two': {'attempts': 0},
    });

    expect(await queue.read('one'), {
      'attempts': 2,
      'relays': ['wss://a'],
      'event': {'kind': 1059},
    });
    expect(await queue.read('missing'), isNull);

    await queue.delete(['one']);
    final left = await queue.readAll().toList();
    expect(left.single.key, 'two');
    expect(left.single.value, {'attempts': 0});
  });
}
