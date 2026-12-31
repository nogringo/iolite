import 'dart:convert';

import 'package:cbor/cbor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/cashu_tokens.dart';
import 'package:iolite/src/ui/cashu_card.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/message_cards.dart';
import 'package:material_ui/material_ui.dart';

// the examples of NUT-00
const _v3 =
    'cashuAeyJ0b2tlbiI6W3sibWludCI6Imh0dHBzOi8vODMzMy5zcGFjZTozMzM4IiwicHJvb2Zz'
    'IjpbeyJhbW91bnQiOjIsImlkIjoiMDA5YTFmMjkzMjUzZTQxZSIsInNlY3JldCI6IjQwNzkx'
    'NWJjMjEyYmU2MWE3N2UzZTZkMmFlYjRjNzI3OTgwYmRhNTFjZDA2YTZhZmMyOWUyODYxNzY4'
    'YTc4MzciLCJDIjoiMDJiYzkwOTc5OTdkODFhZmIyY2M3MzQ2YjVlNDM0NWE5MzQ2YmQyYTUw'
    'NmViNzk1ODU5OGE3MmYwY2Y4NTE2M2VhIn0seyJhbW91bnQiOjgsImlkIjoiMDA5YTFmMjkz'
    'MjUzZTQxZSIsInNlY3JldCI6ImZlMTUxMDkzMTRlNjFkNzc1NmIwZjhlZTBmMjNhNjI0YWNh'
    'YTNmNGUwNDJmNjE0MzNjNzI4YzcwNTdiOTMxYmUiLCJDIjoiMDI5ZThlNTA1MGI4OTBhN2Q2'
    'YzA5NjhkYjE2YmMxZDVkNWZhMDQwZWExZGUyODRmNmVjNjlkNjEyOTlmNjcxMDU5In1dfV0s'
    'InVuaXQiOiJzYXQiLCJtZW1vIjoiVGhhbmsgeW91LiJ9';
const _v4 =
    'cashuBo2F0gqJhaUgA_9SLj17PgGFwgaNhYQFhc3hAYWNjMTI0MzVlN2I4NDg0YzNjZjE4NT'
    'AxNDkyMThhZjkwZjcxNmE1MmJmNGE1ZWQzNDdlNDhlY2MxM2Y3NzM4OGFjWCECRFODGd5IXV'
    'W-07KaZCvuWHk3WrnnpiDhHki6SCQh88-iYWlIAK0mjE0fWCZhcIKjYWECYXN4QDEzMjNkM2'
    'Q0NzA3YTU4YWQyZTIzYWRhNGU5ZjFmNDlmNWE1YjRhYzdiNzA4ZWIwZDYxZjczOGY0ODMwN2'
    'U4ZWVhY1ghAjRWqhENhLSsdHrr2Cw7AFrKUL9Ffr1XN6RBT6w659lNo2FhAWFzeEA1NmJjYm'
    'NiYjdjYzY0MDZiM2ZhNWQ1N2QyMTc0ZjRlZmY4YjQ0MDJiMTc2OTI2ZDNhNTdkM2MzZGNiYj'
    'U5ZDU3YWNYIQJzEpxXGeWZN5qXSmJjY8MzxWyvwObQGr5G1YCCgHicY2FtdWh0dHA6Ly9sb2'
    'NhbGhvc3Q6MzMzOGF1Y3NhdA';

String _token({
  List<int> amounts = const [1],
  String unit = 'sat',
  String mint = 'https://mint.example.com',
  String? memo,
}) {
  final bytes = cbor.encode(
    CborValue({
      'm': mint,
      'u': unit,
      'd': ?memo,
      't': [
        {
          'i': CborBytes([0, 1]),
          'p': [
            for (final amount in amounts) {'a': amount, 's': 'secret'},
          ],
        },
      ],
    }),
  );
  return 'cashuB${base64Url.encode(bytes).replaceAll('=', '')}';
}

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  final fr = lookupAppLocalizations(const Locale('fr'));

  test('the tokens of the spec read', () {
    final v4 = CashuToken.tryParse(_v4)!;
    expect((v4.amount, v4.unit, v4.memo), (4, 'sat', null));
    expect(v4.mint, Uri.parse('http://localhost:3338'));
    final v3 = CashuToken.tryParse(_v3)!;
    expect((v3.amount, v3.unit, v3.memo), (10, 'sat', 'Thank you.'));
    expect(v3.mint, Uri.parse('https://8333.space:3338'));
    expect(v4.secrets, hasLength(3));
    expect(v3.secrets, [
      '407915bc212be61a77e3e6d2aeb4c727980bda51cd06a6afc29e2861768a7837',
      'fe15109314e61d7756b0f8ee0f23a624acaa3f4e042f61433c728c7057b931be',
    ]);
  });

  test('a token on the curve of the newer keysets shows, without what would '
      'ask its mint', () {
    // the example of NUT-00
    const token =
        'cashuBo2FtcWh0dHBzOi8vbWludC50ZXN0YXVjc2F0YXSBomFpSAIlRqsKLe6fYXCBpG'
        'FhCGFzeEIwMjQwYzE4NmYzZTE5ZjZmOGNkMDBkYjgxYzUyNjZkNWM3NGRkY2E0OGZmOD'
        'Q4ZWZkMGUzZTEyNWIyODQ2ZjMwZDlhY1gwoz3U3ibqlQBgrlxFvcQI1yqvUbqfTM3u5K'
        'BA3wZ8qHx5mkBv7IjCoyi3WykOJ_e2YnNpoWFrWCCTDIitnchTHBR4YtTvnAmBIA_x9R'
        'DAqeHAJNtyWh1Wxg';
    final read = CashuToken.tryParse(token)!;
    expect(read.amount, 8);
    expect(read.secrets, isEmpty);
  });

  test('what does not read as a token stays text', () {
    for (final text in [
      'cashuB',
      'cashuBuddies',
      _v4.substring(0, 90),
      _token(amounts: []),
      _token(amounts: [5, -4]),
      _token(amounts: [9007199254740991, 1]),
      _token(mint: 'javascript:alert(1)'),
      _token(unit: 'sat of gold'),
    ]) {
      expect(cashuTokensIn('see $text'), isEmpty, reason: text);
    }
  });

  test('a token is found in a sentence, with the marks around it', () {
    final token = _token();
    String shown(String text) => nameCards(en, text);
    expect(shown('Here: $token, enjoy'), 'Here: Cashu token, 1 sat, enjoy');
    expect(
      shown('cashu:$token\n$token'),
      'Cashu token, 1 sat\nCashu token, 1 sat',
    );
    expect(shown('```\n$token\n```'), 'Cashu token, 1 sat');
    expect(shown('`$token`'), 'Cashu token, 1 sat');
    final address = 'https://wallet.example.com/?token=$token';
    expect(shown(address), address);
    expect(cashuTokensIn('cashu:$token').single.token.encoded, token);
  });

  test('an amount shows in its unit', () {
    String shown(AppLocalizations l10n, int amount, String unit) => cashuAmount(
      l10n,
      CashuToken.tryParse(_token(amounts: [amount], unit: unit))!,
    );
    expect(shown(en, 1, 'sat'), '1 sat');
    expect(shown(en, 21000, 'sat'), '21,000 sats');
    expect(shown(fr, 1, 'sat'), '1 sat');
    expect(shown(fr, 21, 'sat'), '21 sats');
    expect(shown(en, 1050, 'usd'), '10.50 USD');
    expect(shown(fr, 1050, 'eur'), '10,50 EUR');
    expect(shown(en, 1050, 'usdc'), '10.50 USDC');
    expect(shown(en, 1050, 'jpy'), '1,050 JPY');
    expect(shown(en, 1050, 'msat'), '1,050 msat');
  });

  testWidgets('a card names the mint, and copies the token', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    final token = _token(
      amounts: [16, 4, 1],
      mint: 'https://trusted.com@mint.example.com/Bitcoin',
      memo: 'for the coffee',
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: CashuCard(
            token: CashuToken.tryParse(token)!,
            foreground: Colors.black,
            check: null,
            onCheck: null,
          ),
        ),
      ),
    );
    expect(find.text('21 sats'), findsOneWidget);
    expect(find.text('Cashu, mint.example.com/Bitcoin'), findsOneWidget);
    expect(find.text('for the coffee'), findsOneWidget);
    await tester.tap(find.text('Copy the token'));
    await tester.pump();
    expect(copied, token);
    expect(find.text('Copied'), findsOneWidget);
  });
}
