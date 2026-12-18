import 'dart:convert';

import 'package:dostr_publish_queue/dostr_publish_queue.dart';

import 'local_store.dart';

/// Keeps the publish queue in a [LocalStore], so a wrap that was not sent yet
/// survives a restart.
class LocalPublishQueueStore implements PublishQueueStore {
  final LocalStore store;

  LocalPublishQueueStore(this.store);

  @override
  Stream<MapEntry<String, Map<String, Object?>>> readAll() async* {
    final records = await store.readAll(Tables.publishQueue);
    for (final MapEntry(:key, :value) in records.entries) {
      yield MapEntry(key, jsonDecode(value) as Map<String, Object?>);
    }
  }

  @override
  Future<Map<String, Object?>?> read(String key) async =>
      switch (await store.read(Tables.publishQueue, key)) {
        final String value => jsonDecode(value) as Map<String, Object?>,
        null => null,
      };

  @override
  Future<void> put(Map<String, Map<String, Object?>> records) =>
      store.write(Tables.publishQueue, {
        for (final MapEntry(:key, :value) in records.entries)
          key: jsonEncode(value),
      });

  @override
  Future<void> delete(List<String> keys) =>
      store.delete(Tables.publishQueue, keys);
}
