import 'dart:js_interop';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:web/web.dart' as web;

import '../storage/local_file.dart';
import 'file_cipher.dart';

extension type _AesGcmParams._(JSObject _) implements JSObject {
  external factory _AesGcmParams({String name, JSUint8Array iv});
}

/// Encrypts [clear] with AES-GCM, with the 16 bytes of its tag at the end, and
/// gives the sha256 of the result.
Future<({LocalFile file, String hash})> encryptFile(
  LocalFile clear, {
  required Uint8List key,
  required Uint8List nonce,
}) async {
  final encrypted = await _aesGcm(
    encrypt: true,
    data: await clear.read(),
    key: key,
    nonce: nonce,
  );
  return (
    file: await LocalFile.of(encrypted),
    hash: '${sha256.convert(encrypted)}',
  );
}

/// Decrypts [encrypted]. Throws a [DamagedFileException] when its sha256 is not
/// [hash], where there is one, or when its tag is not the one [key] and [nonce]
/// give.
Future<LocalFile> decryptFile(
  LocalFile encrypted, {
  required Uint8List key,
  required Uint8List nonce,
  String? hash,
}) async {
  final data = await encrypted.read();
  if (hash != null && '${sha256.convert(data)}' != hash) {
    throw const DamagedFileException();
  }
  final Uint8List clear;
  try {
    clear = await _aesGcm(encrypt: false, data: data, key: key, nonce: nonce);
  } catch (_) {
    throw const DamagedFileException();
  }
  return LocalFile.of(clear);
}

/// Pure Dart is slow in a browser, so the web goes through Web Crypto.
Future<Uint8List> _aesGcm({
  required bool encrypt,
  required Uint8List data,
  required Uint8List key,
  required Uint8List nonce,
}) async {
  final subtle = web.window.crypto.subtle;
  final cryptoKey = await subtle
      .importKey(
        'raw',
        key.toJS,
        'AES-GCM'.toJS,
        false,
        [(encrypt ? 'encrypt' : 'decrypt').toJS].toJS,
      )
      .toDart;
  final params = _AesGcmParams(name: 'AES-GCM', iv: nonce.toJS);
  final result =
      await (encrypt
              ? subtle.encrypt(params, cryptoKey, data.toJS)
              : subtle.decrypt(params, cryptoKey, data.toJS))
          .toDart;
  return (result as JSArrayBuffer).toDart.asUint8List();
}
