import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/storage/local_decryption_cache.dart';
import 'package:iolite/src/storage/local_file.dart';
import 'package:iolite/src/storage/local_publish_queue_store.dart';
import 'package:iolite/src/storage/local_store.dart';
import 'package:iolite/src/storage/open_local_store.dart';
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

  group('files', () {
    final key = 'ab' * 32;
    final bytes = Uint8List.fromList(List.generate(3000, (i) => i % 251));
    late Directory directory;
    late String path;
    late SqliteLocalStore kept;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('iolite');
      path = '${directory.path}/account.db';
      kept = SqliteLocalStore.open(path);
    });
    tearDown(() async {
      await kept.close();
      directory.deleteSync(recursive: true);
    });

    test('a temporary file moves beside the database', () async {
      final temporary = await LocalFile.of(bytes);
      final file = await kept.putFile(Tables.files, key, temporary);
      expect(file.isTemporary, isFalse);
      expect(file.length, bytes.length);
      expect(file.path, startsWith(SqliteLocalStore.folderOf(path).path));
      expect(File(temporary.path).parent.existsSync(), isFalse);
      expect(await (await kept.file(Tables.files, key))!.read(), bytes);

      // discarding it is for the temporary ones
      await file.discard();
      expect(await (await kept.file(Tables.files, key))!.read(), bytes);

      await kept.deleteFiles(Tables.files, [key]);
      expect(await kept.file(Tables.files, key), isNull);
    });

    test('a file that is kept is copied, not taken', () async {
      final other = 'cd' * 32;
      final first = await kept.putFile(
        Tables.files,
        key,
        await LocalFile.of(bytes),
      );
      await kept.putFile(Tables.files, other, first);
      await kept.deleteFiles(Tables.files, [key]);
      expect(await (await kept.file(Tables.files, other))!.read(), bytes);
    });

    test('a key that is no hex names no file', () async {
      final file = await LocalFile.of(bytes);
      for (final key in ['../../account.db', '', 'AB', 'a/b']) {
        await expectLater(
          kept.putFile(Tables.files, key, file),
          throwsArgumentError,
        );
      }
      await file.discard();
    });

    test('a file over a limit is refused as it comes, and leaves '
        'nothing', () async {
      Set<String> temporaries() => {
        for (final entry in Directory.systemTemp.listSync())
          if (entry.path.contains('iolite_media_')) entry.path,
      };
      final before = temporaries();
      final pieces = Stream.fromIterable([bytes, bytes]);
      await expectLater(
        LocalFile.write(pieces, maxBytes: 5999),
        throwsA(isA<FileOverLimitException>()),
      );
      expect(temporaries().difference(before), isEmpty);
    });

    test('the files leave with the store', () async {
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => directory.path,
          );
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final store = await openLocalStore('account');
      await store.putFile(Tables.files, key, await LocalFile.of(bytes));
      await store.close();
      Iterable<String> left() => [
        for (final entry in directory.listSync())
          if (entry.path.contains('/account_') ||
              entry.path.contains('/account.sqlite'))
            entry.path,
      ];
      expect(left(), isNotEmpty);
      await deleteLocalStore('account');
      expect(left(), isEmpty);
    });
  });
}
