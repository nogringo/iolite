import 'dart:convert';

const _charset = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';

/// A Lightning invoice nobody can pay: its signature is made of zeros.
/// [amount] comes with its multiplier, as in `25m`.
String fakeInvoice({
  String amount = '',
  String description = '',
  DateTime? createdAt,
  Duration? expiry = const Duration(days: 30),
}) {
  final prefix = 'lnbc$amount';
  final data = [
    ..._words((createdAt ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000, 7),
    ..._field(1, List.filled(52, 0)),
    ..._field(16, List.filled(52, 0)),
    ..._field(13, _wordsOf(utf8.encode(description))),
    if (expiry != null) ..._field(6, _words(expiry.inSeconds, 7)),
    ...List.filled(104, 0),
  ];
  final checksum = _polymod([
    for (final unit in prefix.codeUnits) unit >> 5,
    0,
    for (final unit in prefix.codeUnits) unit & 31,
    ...data,
    ...List.filled(6, 0),
  ]);
  final characters = [
    ...data,
    ..._words(checksum ^ 1, 6),
  ].map((word) => _charset[word]);
  return '${prefix}1${characters.join()}';
}

List<int> _field(int type, List<int> words) => [
  type,
  ..._words(words.length, 2),
  ...words,
];

List<int> _words(int number, int count) => [
  for (var i = count - 1; i >= 0; i--) number >> 5 * i & 31,
];

List<int> _wordsOf(List<int> bytes) {
  final bits = [for (final byte in bytes) byte.toRadixString(2).padLeft(8, '0')]
      .join();
  return [
    for (var at = 0; at < bits.length; at += 5)
      int.parse(
        bits.substring(at, (at + 5).clamp(0, bits.length)).padRight(5, '0'),
        radix: 2,
      ),
  ];
}

int _polymod(List<int> values) {
  const generator = [
    0x3b6a57b2,
    0x26508e6d,
    0x1ea119fa,
    0x3d4233dd,
    0x2a1462b3,
  ];
  var checksum = 1;
  for (final value in values) {
    final top = checksum >> 25;
    checksum = (checksum & 0x1ffffff) << 5 ^ value;
    for (final (i, word) in generator.indexed) {
      if (top >> i & 1 == 1) checksum ^= word;
    }
  }
  return checksum;
}
