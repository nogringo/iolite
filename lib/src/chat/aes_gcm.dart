import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

/// AES-GCM (NIST SP 800-38D) over data that comes piece by piece: `cryptography`
/// only has it over data held whole. It gives the AES in counter mode, and the
/// tag is made here. It counts on 64-bit integers, which the web does not have.
class AesGcmStream {
  static const tagLength = 16;
  static const _block = 16;

  final bool _encrypts;
  final SecretKeyData _key;

  /// The counter block the tag is masked with. The data starts at the next.
  final Uint8List _first;
  final _Ghash _hash;
  late DartCipherState _stream;

  /// The blocks left before the 32 bits of the counter start again at zero.
  late int _left;
  var _length = 0;

  AesGcmStream._(this._encrypts, this._key, this._first, this._hash) {
    _count(from: _counterOf(_first) + 1);
  }

  factory AesGcmStream({
    required bool encrypt,
    required Uint8List key,
    required Uint8List nonce,
  }) {
    final secret = SecretKeyData(key);
    final hashKey = _keyStream(secret, Uint8List(_block));
    final first = Uint8List(_block);
    if (nonce.length == 12) {
      first.setAll(0, nonce);
      first[15] = 1;
    } else {
      final hash = _Ghash(hashKey)
        ..add(nonce)
        ..addLengths(0, nonce.length);
      first.setAll(0, hash.value);
    }
    return AesGcmStream._(encrypt, secret, first, _Ghash(hashKey));
  }

  /// Encrypts or decrypts [data] where it is. Only the last piece may not be a
  /// whole number of blocks of 16 bytes.
  void process(Uint8List data) {
    if (_length % _block != 0) {
      throw StateError('A piece came after one cut in the middle of a block');
    }
    if (!_encrypts) _hash.add(data);
    var at = 0;
    while (at < data.length) {
      final size = min(data.length - at, _left * _block);
      final piece = Uint8List.sublistView(data, at, at + size);
      _stream.convertChunkSync(piece, possibleBuffer: piece);
      _left -= (size + _block - 1) ~/ _block;
      at += size;
      if (_left == 0) _count(from: 0);
    }
    if (_encrypts) _hash.add(data);
    _length += data.length;
  }

  /// The tag of all that went through, which ends it.
  Uint8List finish() {
    final tag = (_hash..addLengths(0, _length)).value;
    final mask = _keyStream(_key, _first);
    for (var i = 0; i < tagLength; i++) {
      tag[i] ^= mask[i];
    }
    return tag;
  }

  /// GCM only counts on the last 32 bits, where `cryptography` carries on to
  /// those before them.
  void _count({required int from}) {
    final counter = from & 0xFFFFFFFF;
    final block = Uint8List.fromList(_first);
    ByteData.sublistView(block).setUint32(12, counter);
    _stream = _counterMode(_key, block);
    _left = 0x100000000 - counter;
  }

  static int _counterOf(Uint8List block) =>
      ByteData.sublistView(block).getUint32(12);

  static DartCipherState _counterMode(SecretKeyData key, Uint8List counter) =>
      DartAesCtr(
          macAlgorithm: MacAlgorithm.empty,
          secretKeyLength: key.bytes.length,
        ).newState()
        ..initializeSync(isEncrypting: true, secretKey: key, nonce: counter);

  static Uint8List _keyStream(SecretKeyData key, Uint8List counter) {
    final block = Uint8List(_block);
    _counterMode(key, counter).convertChunkSync(block, possibleBuffer: block);
    return block;
  }
}

/// Whether two tags are the same, in a time that does not say where they differ.
bool sameTag(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  var difference = 0;
  for (var i = 0; i < a.length; i++) {
    difference |= a[i] ^ b[i];
  }
  return difference == 0;
}

/// The hash of GCM, a byte at a time with the 256 multiples of its key.
class _Ghash {
  static final _reductions = _reductionTable();

  final _high = Uint64List(256), _low = Uint64List(256);
  var _h = 0, _l = 0;

  _Ghash(Uint8List key) {
    final data = ByteData.sublistView(key);
    var high = data.getUint64(0), low = data.getUint64(8);
    _high[128] = high;
    _low[128] = low;
    for (var i = 64; i > 0; i >>= 1) {
      final carry = low & 1;
      low = (low >>> 1) | (high << 63);
      high = (high >>> 1) ^ (carry == 0 ? 0 : 0xE1 << 56);
      _high[i] = high;
      _low[i] = low;
    }
    for (var i = 2; i < 256; i <<= 1) {
      for (var j = 1; j < i; j++) {
        _high[i + j] = _high[i] ^ _high[j];
        _low[i + j] = _low[i] ^ _low[j];
      }
    }
  }

  static Uint64List _reductionTable() {
    final table = Uint64List(256);
    for (var i = 0; i < 256; i++) {
      var high = 0, low = i;
      for (var bit = 0; bit < 8; bit++) {
        final carry = low & 1;
        low = (low >>> 1) | ((high & 1) << 63);
        high = (high >>> 1) ^ (carry == 0 ? 0 : 0xE1 << 56);
      }
      table[i] = high;
    }
    return table;
  }

  /// Zeros fill the last block.
  void add(Uint8List data) {
    final whole = data.length - data.length % 16;
    final view = ByteData.sublistView(data);
    for (var i = 0; i < whole; i += 16) {
      _multiply(view.getUint64(i), view.getUint64(i + 8));
    }
    if (whole == data.length) return;
    final last = ByteData(16);
    for (var i = whole; i < data.length; i++) {
      last.setUint8(i - whole, data[i]);
    }
    _multiply(last.getUint64(0), last.getUint64(8));
  }

  /// The lengths, in bytes, that end what is hashed.
  void addLengths(int associated, int data) =>
      _multiply(associated * 8, data * 8);

  void _multiply(int high, int low) {
    final x = _h ^ high, y = _l ^ low;
    final highs = _high, lows = _low, reductions = _reductions;
    var h = highs[y & 255], l = lows[y & 255];
    for (var shift = 8; shift < 64; shift += 8) {
      final out = l & 255;
      final i = (y >>> shift) & 255;
      l = ((l >>> 8) | (h << 56)) ^ lows[i];
      h = (h >>> 8) ^ reductions[out] ^ highs[i];
    }
    for (var shift = 0; shift < 64; shift += 8) {
      final out = l & 255;
      final i = (x >>> shift) & 255;
      l = ((l >>> 8) | (h << 56)) ^ lows[i];
      h = (h >>> 8) ^ reductions[out] ^ highs[i];
    }
    _h = h;
    _l = l;
  }

  Uint8List get value => Uint8List.sublistView(
    ByteData(16)
      ..setUint64(0, _h)
      ..setUint64(8, _l),
  );
}
