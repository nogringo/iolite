import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

extension type _AesGcmParams._(JSObject _) implements JSObject {
  external factory _AesGcmParams({String name, JSUint8Array iv});
}

/// AES-GCM over [data], with the 16 bytes of its tag at the end of what is
/// encrypted. Throws when [data] does not decrypt with [key] and [nonce].
///
/// Pure Dart is slow in a browser, so the web goes through Web Crypto.
Future<Uint8List> aesGcm({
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
