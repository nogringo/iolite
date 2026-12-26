import 'dart:convert';

/// What a Lightning invoice (BOLT 11) says of itself. Whether it was paid is
/// not in it, and its signature is left to the wallet that pays it.
class LightningInvoice {
  /// What a wallet takes.
  final String encoded;

  /// In thousandths of a satoshi. Null when the payer chooses.
  final int? millisatoshis;
  final DateTime expiresAt;

  /// Null too when the invoice only holds the hash of a longer one.
  final String? description;

  const LightningInvoice({
    required this.encoded,
    required this.millisatoshis,
    required this.expiresAt,
    this.description,
  });

  bool get isExpired => !expiresAt.isAfter(DateTime.now());

  /// Null when [encoded] is not a whole invoice for bitcoin itself: the coins
  /// of its test networks are worth nothing.
  static LightningInvoice? tryParse(String encoded) {
    final lowercase = encoded.toLowerCase();
    if (encoded != lowercase && encoded != encoded.toUpperCase()) return null;
    final match = _shape.firstMatch(lowercase);
    if (match == null) return null;
    final data = [
      for (final unit in match[3]!.split('')) _charset.indexOf(unit),
    ];
    if (data.length < _timestampLength + _signatureLength + _checksumLength ||
        !_hasValidChecksum('lnbc${match[1] ?? ''}${match[2] ?? ''}', data)) {
      return null;
    }

    int? millisatoshis;
    if (match[1] case final digits?) {
      millisatoshis = _millisatoshisOf(digits, match[2] ?? '');
      if (millisatoshis == null) return null;
    }

    final fields = _fieldsOf(
      data.sublist(
        _timestampLength,
        data.length - _signatureLength - _checksumLength,
      ),
    );
    if (fields == null ||
        fields[_paymentHash]?.length != _hashLength ||
        fields[_paymentSecret]?.length != _hashLength ||
        (fields[_descriptionHash]?.length ?? _hashLength) != _hashLength ||
        (fields[_payee]?.length ?? _payeeLength) != _payeeLength ||
        fields.containsKey(_description) ==
            fields.containsKey(_descriptionHash)) {
      return null;
    }

    final String description;
    try {
      description = utf8.decode(_bytesOf(fields[_description] ?? [])).trim();
    } on FormatException {
      return null;
    }
    final expiry = fields[_expiry];
    final expiresAt =
        _numberOf(data.take(_timestampLength)) +
        (expiry == null ? _defaultExpiry : _numberOf(expiry));
    return LightningInvoice(
      encoded: encoded,
      millisatoshis: millisatoshis,
      expiresAt: DateTime.fromMillisecondsSinceEpoch(
        expiresAt.clamp(0, _latest) * 1000,
      ),
      description: description.isEmpty ? null : description,
    );
  }

  static const _charset = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';
  static final _shape = RegExp(
    '^lnbc(?:([1-9]\\d*)([munp])?)?1([$_charset]+)\$',
  );

  // counted in characters, of 5 bits each
  static const _timestampLength = 7;
  static const _signatureLength = 104;
  static const _checksumLength = 6;
  static const _hashLength = 52;
  static const _payeeLength = 53;

  static const _paymentHash = 1;
  static const _expiry = 6;
  static const _description = 13;
  static const _paymentSecret = 16;
  static const _payee = 19;
  static const _descriptionHash = 23;
  static const _once = {
    _paymentHash,
    _expiry,
    _description,
    _paymentSecret,
    _descriptionHash,
  };

  /// In seconds.
  static const _defaultExpiry = 3600;

  /// The end of the year 9999, in seconds.
  static const _latest = 253402300799;

  /// The largest integer the web counts without a mistake.
  static const _maxAmount = 9007199254740991;

  static int? _millisatoshisOf(String digits, String multiplier) {
    final amount = int.tryParse(digits);
    if (amount == null) return null;
    if (multiplier == 'p') {
      return amount % 10 == 0 && amount <= _maxAmount ? amount ~/ 10 : null;
    }
    final unit = switch (multiplier) {
      'm' => 100000000,
      'u' => 100000,
      'n' => 100,
      _ => 100000000000,
    };
    return amount <= _maxAmount ~/ unit ? amount * unit : null;
  }

  /// By type. Null when one is cut short, or there twice when it cannot be.
  static Map<int, List<int>>? _fieldsOf(List<int> data) {
    final fields = <int, List<int>>{};
    var at = 0;
    while (at < data.length) {
      if (at + 3 > data.length) return null;
      final type = data[at];
      final start = at + 3;
      at = start + data[at + 1] * 32 + data[at + 2];
      if (at > data.length) return null;
      if (_once.contains(type) && fields.containsKey(type)) return null;
      fields[type] = data.sublist(start, at);
    }
    return fields;
  }

  /// No more than a little over [_latest], however long [data] is.
  static int _numberOf(Iterable<int> data) => data.fold(
    0,
    // not shifted: the web only shifts 32 bits
    (number, value) => number > _latest ? number : number * 32 + value,
  );

  static List<int> _bytesOf(List<int> data) {
    final bytes = <int>[];
    var held = 0;
    var bits = 0;
    for (final value in data) {
      held = (held << 5 | value) & 0xfff;
      bits += 5;
      if (bits >= 8) {
        bits -= 8;
        bytes.add(held >> bits & 0xff);
      }
    }
    return bytes;
  }

  /// The checksum of bech32 (BIP-173).
  static bool _hasValidChecksum(String prefix, List<int> data) {
    const generator = [
      0x3b6a57b2,
      0x26508e6d,
      0x1ea119fa,
      0x3d4233dd,
      0x2a1462b3,
    ];
    var checksum = 1;
    for (final value in [
      for (final unit in prefix.codeUnits) unit >> 5,
      0,
      for (final unit in prefix.codeUnits) unit & 31,
      ...data,
    ]) {
      final top = checksum >> 25;
      checksum = (checksum & 0x1ffffff) << 5 ^ value;
      for (final (i, word) in generator.indexed) {
        if (top >> i & 1 == 1) checksum ^= word;
      }
    }
    return checksum == 1;
  }
}

const _invoice = r'(?:lightning:(?://)?)?(lnbc[a-z0-9]+)';
final _invoices = RegExp(
  // the marks of code around an invoice go with it
  '(`{1,3})\\s*$_invoice\\s*\\1'
  // one in an address belongs to it
  '|(?<![\\w/=?&#%.+-])$_invoice',
  caseSensitive: false,
);

typedef FoundLightningInvoice = ({
  int start,
  int end,
  LightningInvoice invoice,
});

/// The Lightning invoices in [text], in order. What looks like one and does not
/// read as one is left out.
List<FoundLightningInvoice> lightningInvoicesIn(String text) => [
  for (final match in _invoices.allMatches(text))
    if (LightningInvoice.tryParse((match[2] ?? match[3])!) case final invoice?)
      (start: match.start, end: match.end, invoice: invoice),
];
