import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/services.dart';
import 'package:path/path.dart' as p;

import 'local_only.dart';

void main() {
  late Directory directory;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = LocalOnly();
    FlutterSecureStorage.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('iolite_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => directory.path,
        );
  });

  tearDown(() => directory.delete(recursive: true));

  Future<List<String>> traces(Services services, String pubkey) async => [
    for (final entry in directory.listSync())
      if (p.basename(entry.path).contains(pubkey)) entry.path,
    for (final MapEntry(:key, :value)
        in (await services.secureStorage.readAll()).entries)
      if (key.contains(pubkey) || value.contains(pubkey)) key,
    for (final queued in await services.queue.listAll())
      if (queued.account == pubkey) queued.id,
  ];

  test('an erased account leaves no trace, and the one kept opens', () async {
    final services = await Services.create();
    final kept = const Bip340SignerFactory().createWithNewKeyPair();
    await services.login(kept);
    await services.createIdentity();
    final erased = services.session.value!.pubkey;
    await services.session.value!.chat!.send({erased}, 'a note');
    expect(await traces(services, erased), hasLength(greaterThan(3)));

    await services.eraseAccount();
    expect(await traces(services, erased), isEmpty);
    expect(services.identities, [kept.publicKey]);
    expect(services.session.value!.pubkey, kept.publicKey);
    expect(await traces(services, kept.publicKey), isNotEmpty);

    await services.eraseAccount();
    expect(services.session.value, isNull);
    expect(await traces(services, kept.publicKey), isEmpty);
    await services.queue.dispose();
    await services.relayManager.dispose();
  });
}
