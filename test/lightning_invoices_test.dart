import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/lightning_invoices.dart';
import 'package:iolite/src/ui/l10n.dart';
import 'package:iolite/src/ui/lightning_card.dart';
import 'package:iolite/src/ui/payments.dart';
import 'package:material_ui/material_ui.dart';

import 'fake_invoice.dart';

// the examples of BOLT 11
const _donation =
    'lnbc1pvjluezsp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygspp5qq'
    'qsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqdpl2pkx2ctnv5sxxmmwwd5'
    'kgetjypeh2ursdae8g6twvus8g6rfwvs8qun0dfjkxaq9qrsgq357wnc5r2ueh7ck6q93dj3'
    '2dlqnls087fxdwk8qakdyafkq3yap9us6v52vjjsrvywa6rt52cm9r9zqt8r2t7mlcwspyet'
    'p5h2tztugp9lfyql';
const _coffee =
    'lnbc2500u1pvjluezsp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygs'
    'pp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqdq5xysxxatsyp3k7e'
    'nxv4jsxqzpu9qrsgquk0rl77nj30yxdy8j9vdx85fkpmdla2087ne0xh8nhedh8w27kyke0l'
    'p53ut353s06fv3qfegext0eh0ymjpf39tuven09sam30g4vgpfna3rh';
const _nonsense =
    'lnbc2500u1pvjluezsp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygs'
    'pp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqdpquwpc4curk03c9w'
    'lrswe78q4eyqc7d8d0xqzpu9qrsgqhtjpauu9ur7fw2thcl4y9vfvh4m9wlfyz2gem29g5gh'
    'e2aak2pm3ps8fdhtceqsaagty2vph7utlgj48u0ged6a337aewvraedendscp573dxr';
const _hashed =
    'lnbc20m1pvjluezsp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygspp'
    '5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqhp58yjmdan79s6qqdhd'
    'zgynm4zwqd5d7xmw5fk98klysy043l2ahrqs9qrsgq7ea976txfraylvgzuxs8kgcw23ezlr'
    'szfnh8r6qtfpr6cxga50aj6txm9rxrydzd06dfeawfk6swupvz4erwnyutnjq7x39ymw6j38'
    'gp7ynn44';
const _pico =
    'lnbc9678785340p1pwmna7lpp5gc3xfm08u9qy06djf8dfflhugl6p7lgza6dsjxq454gxhj'
    '9t7a0sd8dgfkx7cmtwd68yetpd5s9xar0wfjn5gpc8qhrsdfq24f5ggrxdaezqsnvda3kkum'
    '5wfjkzmfqf3jkgem9wgsyuctwdus9xgrcyqcjcgpzgfskx6eqf9hzqnteypzxz7fzypfhg6t'
    'rddjhygrcyqezcgpzfysywmm5ypxxjemgw3hxjmn8yptk7untd9hxwg3q2d6xjcmtv4ezq7p'
    'qxgsxzmnyyqcjqmt0wfjjq6t5v4khxsp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg'
    '3zyg3zyg3zygsxqyjw5qcqp2rzjq0gxwkzc8w6323m55m4jyxcjwmy7stt9hwkwe2qxmy8zp'
    'sgg7jcuwz87fcqqeuqqqyqqqqlgqqqqn3qq9q9qrsgqrvgkpnmps664wgkp43l22qsgdw4ve'
    '24aca4nymnxddlnp8vh9v2sdxlu5ywdxefsfvm0fq3sesf08uf6q9a2ke0hc9j6z6wlxg5z5'
    'kqpu2v9wz';
const _uppercase =
    'LNBC25M1PVJLUEZPP5QQQSYQCYQ5RQWZQFQQQSYQCYQ5RQWZQFQQQSYQCYQ5RQWZQFQYPQDQ'
    '5VDHKVEN9V5SXYETPDEESSP5ZYG3ZYG3ZYG3ZYG3ZYG3ZYG3ZYG3ZYG3ZYG3ZYG3ZYG3ZYG3'
    'ZYGS9Q5SQQQQQQQQQQQQQQQQSGQ2A25DXL5HRNTDTN6ZVYDT7D66HYZSYHQS4WDYNAVYS42X'
    'GL6SGX9C4G7ME86A27T07MDTFRY458RTJR0V92CNMSWPSJSCGT2VCSE3SGPZ3UAPA';
const _ignoredFields =
    'lnbc25m1pvjluezpp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqdq'
    '5vdhkven9v5sxyetpdeessp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3'
    'zygs9q5sqqqqqqqqqqqqqqqqsgq2qrqqqfppnqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqcse'
    'njd934c02h7v9deyju0t43ye2y38nd2h2wr0ykzlqs7v873jkvvg36kfwwmp9lftrn8a3gp4'
    'ax52zpvyc7quffgjjj7avx7we9zcp3dce9d';
const _testnet =
    'lntb20m1pvjluezsp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygshp'
    '58yjmdan79s6qqdhdzgynm4zwqd5d7xmw5fk98klysy043l2ahrqspp5qqqsyqcyq5rqwzqf'
    'qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqfpp3x9et2e20v6pu37c5d9vax37wxq72un98'
    '9qrsgqdj545axuxtnfemtpwkc45hx9d2ft7x04mt8q7y6t0k2dge9e7h8kpy9p34ytyslj3y'
    'u569aalz2xdk8xkd7ltxqld94u8h2esmsmacgpghe9k8';
const _wrongLength =
    'lnbc25m1pvjluezpp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqdq'
    '5vdhkven9v5sxyetpdeessp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3'
    'zygs9q5sqqqqqqqqqqqqqqqqsgqnp5qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq'
    'qqqqqqqqqqf9dt6rzhc3ynq3u7axf4xc3zaw3fy2kyqal6n86nh5j3lhgcutdjzhvswudd5l'
    '8ay9acgrrpd2e6vw9sdqxq6dzq983sgt7dpxk5wacqacdc2y';
const _noPaymentHash =
    'lnbc25m1pvjluezdq5vdhkven9v5sxyetpdeessp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg'
    '3zyg3zyg3zyg3zyg3zygs9q5sqqqqqqqqqqqqqqqqsgqjy08jd52dtj25pefkh0enc54lxtj'
    'tr8wnum2msrq2d8uztp9vhhpccq93ljpff0kkjgzkzcp2czlyenjphf6upazjlc8uxw7za0y'
    'nusqrfhg8u';
const _twoPaymentHashes =
    'lnbc1pvjluezpp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqpp5ll'
    'lllllllllllllllllllllllllllllllllllllllllllllllllsdpyv36hqmrfvdshgefqwps'
    'hjmt9de6zq6rpwd5qsp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygs'
    '9g3f93cqturay6zk2fyfcmeflphlzew9wfq0n5nf9hqnlwxthtzqcljcuurljyd2vngkya5h'
    'ndakf33ghly97qm5nc3umj7jep22nfsq3nr0w8';
const _samePaymentHashTwice =
    'lnbc1pvjluezpp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqpp5qq'
    'qsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqdpyv36hqmrfvdshgefqwps'
    'hjmt9de6zq6rpwd5qsp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygs'
    '29wywgsx0wpv9t045f683nj97nnjk55wt0exe3eassl6smx60nk9hlaae8vhe0hwv25s6fth'
    'cwqkxsw2hpjeptxz7xujtexa3l8jrkcqyn037r';
const _twoSecrets =
    'lnbc25m1pvjluezpp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqdq'
    '5vdhkven9v5sxyetpdeessp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3'
    'zygssp5yg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3q9q5sqqqqqqqqq'
    'qqqqqqqsgqy23f0q2mhf0mnhfesz2lt3j9n8negrgr2a7wd554fppeqnvwz9749j2zmp2jd2'
    'sfvn3lzlajhalyxlv2h6ccs6p3yg7wg43y22cazccp5vkkte';
const _wrongChecksum =
    'lnbc2500u1pvjluezpp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypq'
    'dpquwpc4curk03c9wlrswe78q4eyqc7d8d0xqzpuyk0sg5g70me25alkluzd2x62aysf2pyy'
    '8edtjeevuv4p2d5p76r4zkmneet7uvyakky2zr4cusd45tftc9c5fh0nnqpnl2jfll544esq'
    'chsrnt';
const _mixedCase =
    'LNBC2500u1pvjluezpp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypq'
    'dpquwpc4curk03c9wlrswe78q4eyqc7d8d0xqzpuyk0sg5g70me25alkluzd2x62aysf2pyy'
    '8edtjeevuv4p2d5p76r4zkmneet7uvyakky2zr4cusd45tftc9c5fh0nnqpnl2jfll544esq'
    'chsrny';
const _tooShort =
    'lnbc1pvjluezpp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqdpl2p'
    'kx2ctnv5sxxmmwwd5kgetjypeh2ursdae8g6na6hlh';
const _wrongMultiplier =
    'lnbc2500x1pvjluezpp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypq'
    'dq5xysxxatsyp3k7enxv4jsxqzpusp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3z'
    'yg3zyg3zygs9qrsgqrrzc4cvfue4zp3hggxp47ag7xnrlr8vgcmkjxk3j5jqethnumgkpqp2'
    '3z9jclu3v0a7e0aruz366e9wqdykw6dxhdzcjjhldxq0w6wgqcnu43j';
const _subMillisatoshi =
    'lnbc2500000001p1pvjluezpp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwz'
    'qfqypqdq5xysxxatsyp3k7enxv4jsxqzpusp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg'
    '3zyg3zyg3zyg3zygs9qrsgq0lzc236j96a95uv0m3umg28gclm5lqxtqqwk32uuk4k6673k6'
    'n5kfvx3d2h8s295fad45fdhmusm8sjudfhlf6dcsxmfvkeywmjdkxcp99202x';
const _noSecret =
    'lnbc20m1pvjluezpp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqhp'
    '58yjmdan79s6qqdhdzgynm4zwqd5d7xmw5fk98klysy043l2ahrqs9qrsgq7ea976txfrayl'
    'vgzuxs8kgcw23ezlrszfnh8r6qtfpr6cxga50aj6txm9rxrydzd06dfeawfk6swupvz4erwn'
    'yutnjq7x39ymw6j38gp49qdkj';

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  final fr = lookupAppLocalizations(const Locale('fr'));

  test('the invoices of the spec read', () {
    (int?, String?, int) read(String encoded) {
      final invoice = LightningInvoice.tryParse(encoded)!;
      expect(invoice.encoded, encoded);
      return (
        invoice.millisatoshis,
        invoice.description,
        invoice.expiresAt.millisecondsSinceEpoch ~/ 1000,
      );
    }

    const createdAt = 1496314658;
    expect(read(_donation), (
      null,
      'Please consider supporting this project',
      createdAt + 3600,
    ));
    expect(read(_coffee), (250000000, '1 cup coffee', createdAt + 60));
    expect(read(_nonsense), (250000000, 'ナンセンス 1杯', createdAt + 60));
    expect(read(_hashed), (2000000000, null, createdAt + 3600));
    expect(read(_pico), (
      967878534,
      'Blockstream Store: 88.85 USD for Blockstream Ledger Nano S x 1, '
          '"Back In My Day" Sticker x 2, "I Got Lightning Working" Sticker x 2 '
          'and 1 more items',
      1572468703 + 604800,
    ));
    const beans = (2500000000, 'coffee beans', createdAt + 3600);
    expect(read(_uppercase), beans);
    expect(read(_ignoredFields), beans);
  });

  test('what does not read as an invoice to pay stays text', () {
    for (final text in [
      'lnbc',
      'lnbc1',
      _testnet,
      _wrongLength,
      _noPaymentHash,
      _twoPaymentHashes,
      _samePaymentHashTwice,
      _twoSecrets,
      _wrongChecksum,
      _mixedCase,
      _tooShort,
      _wrongMultiplier,
      _subMillisatoshi,
      _noSecret,
      _coffee.substring(0, 200),
      '${_coffee}q',
      fakeInvoice(amount: '99999999999999999999999'),
    ]) {
      expect(lightningInvoicesIn('see $text'), isEmpty, reason: text);
    }
  });

  test('an invoice is found in a sentence, with the marks around it', () {
    String shown(String text) => namePayments(en, text);
    const named = 'Lightning invoice, 250,000 sats';
    expect(shown('Here: $_coffee, thanks'), 'Here: $named, thanks');
    expect(
      shown('lightning:$_coffee\n$_donation'),
      '$named\nLightning invoice',
    );
    expect(shown('LIGHTNING:$_uppercase'), 'Lightning invoice, 2,500,000 sats');
    expect(shown('```\n$_coffee\n```'), named);
    const address = 'bitcoin:bc1qexample?lightning=$_coffee';
    expect(shown(address), address);
    expect(
      lightningInvoicesIn('lightning:$_coffee').single.invoice.encoded,
      _coffee,
    );
  });

  test('a token and an invoice share a message, even a mark of code', () {
    // 1 sat of https://mint.example.com, for nobody to claim
    const token =
        'cashuBo2FteBhodHRwczovL21pbnQuZXhhbXBsZS5jb21hdWNzYXRhdIGiYWlCAAFhcIGi'
        'YWEBYXNmc2VjcmV0';
    expect(
      namePayments(en, '$_coffee or $token'),
      'Lightning invoice, 250,000 sats or Cashu token, 1 sat',
    );
    expect(
      namePayments(en, '`$token`$_coffee`'),
      'Cashu token, 1 sat$_coffee`',
    );
  });

  test('an amount shows in satoshis, down to their thousandths', () {
    String? shown(AppLocalizations l10n, String amount) => invoiceAmount(
      l10n,
      LightningInvoice.tryParse(fakeInvoice(amount: amount))!,
    );
    expect(shown(en, '21740n'), '2,174 sats');
    expect(shown(en, '10n'), '1 sat');
    expect(shown(fr, '10n'), '1 sat');
    expect(shown(en, '1n'), '0.1 sats');
    expect(shown(fr, '1n'), '0,1 sat');
    expect(shown(en, '15n'), '1.5 sats');
    expect(shown(en, '10p'), '0.001 sats');
    expect(shown(en, '2'), '200,000,000 sats');
    expect(shown(en, ''), isNull);
  });

  Future<void> pumpCard(
    WidgetTester tester,
    String encoded, {
    VoidCallback? onPay,
  }) => tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: LightningCard(
          invoice: LightningInvoice.tryParse(encoded)!,
          foreground: Colors.black,
          onPay: onPay,
        ),
      ),
    ),
  );

  testWidgets('a card says what is asked, until when, and copies the invoice', (
    tester,
  ) async {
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
    var paid = 0;
    final invoice = fakeInvoice(
      amount: '21740n',
      description: 'for the coffee',
      createdAt: DateTime(2098, 12, 26, 13, 45),
    );
    await pumpCard(tester, invoice, onPay: () => paid++);
    expect(find.text('2,174 sats'), findsOneWidget);
    expect(find.text('Lightning invoice'), findsOneWidget);
    expect(find.text('Expires on Jan 25, 2099'), findsOneWidget);
    expect(find.text('for the coffee'), findsOneWidget);
    await tester.tap(find.text('Pay'));
    expect(paid, 1);
    await tester.tap(find.text('Copy the invoice'));
    await tester.pump();
    expect(copied, invoice);
    expect(find.text('Copied'), findsOneWidget);

    // edited into another
    await pumpCard(tester, fakeInvoice());
    expect(find.text('Any amount'), findsOneWidget);
    expect(find.text('Pay'), findsNothing);
    expect(find.text('Copied'), findsNothing);
  });

  testWidgets('an invoice that expired is not to pay', (tester) async {
    await pumpCard(tester, _coffee, onPay: () {});
    expect(find.text('Expired'), findsOneWidget);
    expect(find.text('Pay'), findsNothing);
    expect(find.text('Copy the invoice'), findsOneWidget);
  });

  testWidgets('an invoice expires while it is on screen', (tester) async {
    final invoice = fakeInvoice(expiry: const Duration(seconds: 2));
    await pumpCard(tester, invoice, onPay: () {});
    expect(find.text('Pay'), findsOneWidget);
    // the invoice expires on the clock of the device, not on that of the test
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 2100)),
    );
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Expired'), findsOneWidget);
    expect(find.text('Pay'), findsNothing);
  });
}
