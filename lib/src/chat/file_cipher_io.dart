import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../storage/local_file.dart';
import 'aes_gcm.dart';
import 'file_cipher.dart';

/// Encrypts [clear] with AES-GCM, with the 16 bytes of its tag at the end, into
/// a temporary file, and gives the sha256 of that one.
Future<({LocalFile file, String hash})> encryptFile(
  LocalFile clear, {
  required Uint8List key,
  required Uint8List nonce,
}) async {
  final (from, to) = (clear.path, await LocalFile.newPath());
  final hash = await _into(
    to,
    () => Isolate.run(() => _encrypt(from, to, key, nonce)),
  );
  return (file: await LocalFile.at(to), hash: hash);
}

/// Decrypts [encrypted] into a temporary file. Throws a [DamagedFileException],
/// and leaves nothing, when its sha256 is not [hash], where there is one, or
/// when its tag is not the one [key] and [nonce] give.
Future<LocalFile> decryptFile(
  LocalFile encrypted, {
  required Uint8List key,
  required Uint8List nonce,
  String? hash,
}) async {
  final (from, to) = (encrypted.path, await LocalFile.newPath());
  await _into(
    to,
    () => Isolate.run(() => _decrypt(from, to, key, nonce, hash)),
  );
  return LocalFile.at(to);
}

/// Deletes [path] when [write] does not fill it.
Future<T> _into<T>(String path, Future<T> Function() write) => onDisk(() async {
  try {
    return await write();
  } catch (_) {
    await deleteEntry(File(path).parent);
    rethrow;
  }
});

const _pieceLength = 1024 * 1024;

String _encrypt(String from, String to, Uint8List key, Uint8List nonce) =>
    _through(from, to, (input, output) {
      final cipher = AesGcmStream(encrypt: true, key: key, nonce: nonce);
      final hash = _Hash();
      _eachPiece(input, input.lengthSync(), (piece) {
        cipher.process(piece);
        hash.add(piece);
        output.writeFromSync(piece);
      });
      final tag = cipher.finish();
      hash.add(tag);
      output.writeFromSync(tag);
      return hash.finish();
    });

void _decrypt(
  String from,
  String to,
  Uint8List key,
  Uint8List nonce,
  String? expected,
) => _through(from, to, (input, output) {
  final length = input.lengthSync() - AesGcmStream.tagLength;
  if (length < 0) throw const DamagedFileException();
  final cipher = AesGcmStream(encrypt: false, key: key, nonce: nonce);
  final hash = _Hash();
  _eachPiece(input, length, (piece) {
    hash.add(piece);
    cipher.process(piece);
    output.writeFromSync(piece);
  });
  final tag = input.readSync(AesGcmStream.tagLength);
  hash.add(tag);
  if (!sameTag(cipher.finish(), tag) ||
      (expected != null && hash.finish() != expected)) {
    throw const DamagedFileException();
  }
});

T _through<T>(
  String from,
  String to,
  T Function(RandomAccessFile input, RandomAccessFile output) body,
) {
  final input = File(from).openSync();
  try {
    final output = File(to).openSync(mode: FileMode.writeOnly);
    try {
      return body(input, output);
    } finally {
      output.closeSync();
    }
  } finally {
    input.closeSync();
  }
}

/// Gives the first [length] bytes of [input] to [use], in pieces that are whole
/// blocks of the cipher but for the last.
void _eachPiece(
  RandomAccessFile input,
  int length,
  void Function(Uint8List piece) use,
) {
  final buffer = Uint8List(min(length, _pieceLength));
  var left = length;
  while (left > 0) {
    final size = min(left, _pieceLength);
    var filled = 0;
    while (filled < size) {
      final count = input.readIntoSync(buffer, filled, size);
      if (count == 0) {
        throw FileSystemException('It got shorter while it was read');
      }
      filled += count;
    }
    use(Uint8List.sublistView(buffer, 0, size));
    left -= size;
  }
}

class _Hash {
  Digest? _digest;
  late final _input = sha256.startChunkedConversion(
    ChunkedConversionSink.withCallback((digests) => _digest = digests.single),
  );

  void add(Uint8List bytes) => _input.add(bytes);

  String finish() {
    _input.close();
    return '$_digest';
  }
}
