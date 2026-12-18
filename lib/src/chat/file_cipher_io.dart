import 'dart:isolate';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// AES-GCM over [data], with the 16 bytes of its tag at the end of what is
/// encrypted. Throws when [data] does not decrypt with [key] and [nonce].
Future<Uint8List> aesGcm({
  required bool encrypt,
  required Uint8List data,
  required Uint8List key,
  required Uint8List nonce,
}) => Isolate.run(() {
  final cipher = GCMBlockCipher(
    AESEngine(),
  )..init(encrypt, AEADParameters(KeyParameter(key), 128, nonce, Uint8List(0)));
  return cipher.process(data);
});
