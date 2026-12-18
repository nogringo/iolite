import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/file_cipher.dart';
import 'package:iolite/src/chat/models.dart';

void main() {
  test('AES-GCM matches a known vector, its tag at the end', () async {
    final encrypted = await aesGcm(
      encrypt: true,
      data: Uint8List(16),
      key: Uint8List(32),
      nonce: Uint8List(12),
    );
    expect(
      hexOf(encrypted),
      'cea7403d4d606b6e074ec5d3baf39d18'
      'd0d1c8a799996bf0265b98b5d48ab919',
    );
  });

  test('what was encrypted decrypts, with a nonce of 12 or 16 bytes', () async {
    final data = Uint8List.fromList(List.generate(70000, (i) => i % 251));
    final key = Uint8List.fromList(List.generate(32, (i) => i));
    for (final length in [12, 16]) {
      final nonce = Uint8List.fromList(List.generate(length, (i) => 255 - i));
      final encrypted = await aesGcm(
        encrypt: true,
        data: data,
        key: key,
        nonce: nonce,
      );
      expect(encrypted.length, data.length + 16);
      expect(
        await aesGcm(encrypt: false, data: encrypted, key: key, nonce: nonce),
        data,
      );
    }
  });

  test('a byte that changed does not decrypt', () async {
    final key = Uint8List(32);
    final nonce = Uint8List(12);
    final encrypted = await aesGcm(
      encrypt: true,
      data: Uint8List(64),
      key: key,
      nonce: nonce,
    );
    encrypted[10] ^= 1;
    await expectLater(
      aesGcm(encrypt: false, data: encrypted, key: key, nonce: nonce),
      throwsA(anything),
    );
  });
}
