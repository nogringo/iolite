export 'file_cipher_io.dart'
    if (dart.library.js_interop) 'file_cipher_web.dart';

/// What was to be decrypted is not the file its message names, or was changed.
class DamagedFileException implements Exception {
  const DamagedFileException();
}
