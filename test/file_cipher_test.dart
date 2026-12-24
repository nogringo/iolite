import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/aes_gcm.dart';
import 'package:iolite/src/chat/file_cipher.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/storage/local_file.dart';
import 'package:pointycastle/export.dart' show AESEngine, KeyParameter;

import 'local_files.dart';

const _megabyte = 1024 * 1024;

BigInt _numberOf(Uint8List block) => BigInt.parse(hexOf(block), radix: 16);

/// The product of two blocks as GCM has it.
BigInt _product(BigInt a, BigInt b) {
  var product = BigInt.zero;
  for (var i = 127; i >= 0; i--) {
    if ((a >> i).isOdd) product ^= b;
    b = b.isOdd ? (b >> 1) ^ (BigInt.from(0xE1) << 120) : b >> 1;
  }
  return product;
}

/// The nonce of 16 bytes that has [key] count from [first].
Uint8List _nonceFor(Uint8List first, Uint8List key) {
  final hashKey = Uint8List(16);
  (AESEngine()..init(true, KeyParameter(key))).processBlock(
    Uint8List(16),
    0,
    hashKey,
    0,
  );
  // to the power of 2^128 - 2, which is the inverse
  var inverse = BigInt.one << 127;
  var square = _numberOf(hashKey);
  for (var i = 1; i < 128; i++) {
    square = _product(square, square);
    inverse = _product(inverse, square);
  }
  final hashed = _product(_numberOf(first), inverse) ^ BigInt.from(16 * 8);
  final nonce = _product(hashed, inverse).toRadixString(16).padLeft(32, '0');
  return Uint8List.fromList([
    for (var i = 0; i < 32; i += 2)
      int.parse(nonce.substring(i, i + 2), radix: 16),
  ]);
}

void main() {
  final random = Random(7);
  Uint8List bytes(int length) =>
      Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));

  /// The temporary folders there are, to see what a failure leaves.
  Set<String> temporaries() => {
    for (final entry in Directory.systemTemp.listSync())
      if (entry.path.contains('iolite_media_')) entry.path,
  };

  test('AES-GCM matches a known vector, its tag at the end', () async {
    final encrypted = await encryptFile(
      await LocalFile.of(Uint8List(16)),
      key: Uint8List(32),
      nonce: Uint8List(12),
    );
    final content = await encrypted.file.read();
    expect(
      hexOf(content),
      'cea7403d4d606b6e074ec5d3baf39d18'
      'd0d1c8a799996bf0265b98b5d48ab919',
    );
    expect(encrypted.hash, '${sha256.convert(content)}');
  });

  test('a file is encrypted to the same bytes as before, and opens what was '
      'encrypted before', () async {
    for (final size in [
      0,
      1,
      15,
      16,
      17,
      4095,
      70000,
      _megabyte - 1,
      _megabyte,
      _megabyte + 1,
      2 * _megabyte + 5,
    ]) {
      final data = bytes(size);
      for (final nonceLength in [12, 16, if (size < 100) 7]) {
        final (key, nonce) = (bytes(32), bytes(nonceLength));
        final before = referenceAesGcm(
          encrypt: true,
          data: data,
          key: key,
          nonce: nonce,
        );
        final (:file, :hash) = await encryptFile(
          await LocalFile.of(data),
          key: key,
          nonce: nonce,
        );
        expect(file.length, size + 16);
        final content = await file.read();
        expect(
          listEquals(content, before),
          isTrue,
          reason: '$size bytes, nonce of $nonceLength',
        );
        expect(hash, '${sha256.convert(before)}');

        final opened = await decryptFile(
          await LocalFile.of(before),
          key: key,
          nonce: nonce,
          hash: hash,
        );
        expect(listEquals(await opened.read(), data), isTrue);
      }
    }
  });

  test('the counter starts again at zero after its 32 bits', () {
    final key = bytes(32);
    // the first counter is 20 blocks before the end of its 32 bits
    final first = bytes(16)..setAll(12, [0xFF, 0xFF, 0xFF, 0xEC]);
    final nonce = _nonceFor(first, key);
    final data = bytes(100 * 16 + 5);
    final expected = referenceAesGcm(
      encrypt: true,
      data: data,
      key: key,
      nonce: nonce,
    );
    final cipher = AesGcmStream(encrypt: true, key: key, nonce: nonce);
    final content = Uint8List.fromList(data);
    cipher.process(content);
    expect([...content, ...cipher.finish()], expected);
  });

  test('a file that changed does not open, and leaves nothing', () async {
    final (key, nonce) = (bytes(32), bytes(12));
    final data = bytes(3 * _megabyte);
    final (:file, :hash) = await encryptFile(
      await LocalFile.of(data),
      key: key,
      nonce: nonce,
    );
    final content = await file.read();
    final before = temporaries();
    for (final at in [0, 10, 2 * _megabyte, content.length - 1]) {
      final changed = await LocalFile.of(
        Uint8List.fromList(content)..[at] ^= 1,
      );
      await expectLater(
        decryptFile(changed, key: key, nonce: nonce),
        throwsA(isA<DamagedFileException>()),
      );
      await changed.discard();
    }
    final cut = await LocalFile.of(Uint8List.sublistView(content, 0, 9));
    await expectLater(
      decryptFile(cut, key: key, nonce: nonce),
      throwsA(isA<DamagedFileException>()),
    );
    await cut.discard();
    await expectLater(
      decryptFile(file, key: key, nonce: nonce, hash: '00' * 32),
      throwsA(isA<DamagedFileException>()),
    );
    expect(temporaries().difference(before), isEmpty);
  });

  test('a text goes through piece by piece as at once', () {
    final (key, nonce) = (bytes(32), bytes(12));
    final data = Uint8List.fromList(utf8.encode('a few words ' * 100));
    final whole = Uint8List.fromList(data);
    final atOnce = AesGcmStream(encrypt: true, key: key, nonce: nonce)
      ..process(whole);
    final pieces = AesGcmStream(encrypt: true, key: key, nonce: nonce);
    final cut = Uint8List.fromList(data);
    for (var at = 0; at < cut.length; at += 48) {
      pieces.process(Uint8List.sublistView(cut, at, min(at + 48, cut.length)));
    }
    expect(cut, whole);
    expect(pieces.finish(), atOnce.finish());
  });
}
