import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iolite/src/cashu_tokens.dart';
import 'package:iolite/src/chat/cashu_checks.dart';
import 'package:iolite/src/chat/chat_store.dart';
import 'package:iolite/src/storage/sqlite_local_store.dart';

CashuToken _token({
  String mint = 'https://mint.example.com/Bitcoin/',
  List<String> secrets = const ['one', 'two'],
}) => CashuToken(
  encoded: 'cashuB $mint $secrets',
  amount: 1,
  unit: 'sat',
  mint: Uri.parse(mint),
  secrets: secrets,
);

http.Response _answer(Map<String, String> states) => http.Response(
  jsonEncode({
    'states': [
      for (final MapEntry(:key, :value) in states.entries)
        {'Y': key, 'state': value, 'witness': null},
    ],
  }),
  200,
);

/// Answers nothing until it is given up on, which [MockClient] never is.
class _SilentMint extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    await (request as http.Abortable).abortTrigger;
    throw http.RequestAbortedException(request.url);
  }
}

void main() {
  final one = cashuPointOf('one');
  final two = cashuPointOf('two');
  late ChatStore store;
  late List<CashuStatus?> seen;

  setUp(() {
    store = ChatStore(SqliteLocalStore.inMemory());
    seen = [];
  });

  Future<CashuChecks> open(
    http.Response Function(http.Request request) mint,
  ) async {
    late final CashuChecks checks;
    checks = CashuChecks(
      client: MockClient((request) async => mint(request)),
      store: store,
      onChanged: () => seen.add(checks.of(_token())?.status),
      closed: Completer<void>().future,
    );
    await checks.open();
    return checks;
  }

  test('a secret gives the point of the spec', () {
    // the examples of NUT-00: 32 bytes, the last one 0, 1 or 2
    expect(
      [
        for (var i = 0; i < 3; i++)
          cashuPointOf(
            '${'\x00' * 31}'
            '${String.fromCharCode(i)}',
          ),
      ],
      [
        '024cce997d3b518f739663b757deaec95bcd9473c30a14ac2fd04023a739d1a725',
        '022e7158e11c9506f1aa4248bf531298daa7febd6194f003edcd9b93ade6253acf',
        '026cdbe15362df59cd1dd3c9c11de8aedac2106eca69236ecd9fbe117af897be4f',
      ],
    );
  });

  test('the mint is asked for the points alone, at its own address', () async {
    late http.Request asked;
    final checks = await open((request) {
      asked = request;
      return _answer({one: 'UNSPENT', two: 'UNSPENT'});
    });
    expect(checks.of(_token()), isNull);
    await checks.check(_token(mint: 'https://a@mint.example.com/Bitcoin/?b#c'));
    expect(asked.method, 'POST');
    expect('${asked.url}', 'https://mint.example.com/Bitcoin/v1/checkstate');
    expect(asked.headers['content-type'], 'application/json');
    expect(asked.followRedirects, isFalse);
    expect(jsonDecode(asked.body), {
      'Ys': [one, two],
    });
  });

  test(
    'what the mint says of each proof makes the state of the token',
    () async {
      for (final (states, status) in [
        (('UNSPENT', 'UNSPENT'), CashuStatus.unclaimed),
        (('SPENT', 'SPENT'), CashuStatus.claimed),
        (('SPENT', 'UNSPENT'), CashuStatus.partlyClaimed),
        (('PENDING', 'UNSPENT'), CashuStatus.pending),
        (('UNSPENT', 'WHO KNOWS'), CashuStatus.unanswered),
      ]) {
        store = ChatStore(SqliteLocalStore.inMemory());
        seen = [];
        final checks = await open(
          (_) => _answer({one.toUpperCase(): states.$1, two: states.$2}),
        );
        await checks.check(_token());
        expect(seen, [CashuStatus.checking, status], reason: '$states');
      }
    },
  );

  test('a mint that does not tell can be asked again', () async {
    final answers = [
      http.Response('not found', 404),
      http.Response('', 307, headers: {'location': 'http://192.168.1.1/'}),
      http.Response('<html>', 200),
      http.Response('[]', 200),
      _answer({one: 'SPENT'}),
    ];
    final checks = await open((_) => answers.removeAt(0));
    while (answers.isNotEmpty) {
      await checks.check(_token());
      expect(checks.of(_token())!.status, CashuStatus.unanswered);
    }
  });

  test('a claimed token stays so at the next launch, and its mint is not '
      'asked again', () async {
    var asked = 0;
    http.Response mint(http.Request _) {
      asked++;
      return _answer({one: 'SPENT', two: 'SPENT'});
    }

    await (await open(mint)).check(_token());
    final checks = await open(mint);
    expect(checks.of(_token()), (status: CashuStatus.claimed, at: null));
    await checks.check(_token());
    expect(asked, 1);
    expect((await store.claimedTokens()).single, isNot(contains('cashu')));
  });

  test('a mint that is silent is given up on, and so is one asked when iolite '
      'closes', () async {
    CashuChecks open({
      required Duration timeout,
      required Future<void> closed,
    }) => CashuChecks(
      client: _SilentMint(),
      store: store,
      onChanged: () {},
      closed: closed,
      timeout: timeout,
    );
    final slow = open(
      timeout: const Duration(milliseconds: 20),
      closed: Completer<void>().future,
    );
    await slow.check(_token()).timeout(const Duration(seconds: 2));
    expect(slow.of(_token())!.status, CashuStatus.unanswered);

    final closed = Completer<void>();
    final check = open(
      timeout: const Duration(minutes: 1),
      closed: closed.future,
    ).check(_token());
    closed.complete();
    await check.timeout(const Duration(seconds: 2));
  });

  test('neither a mint of the network of the device nor a token without '
      'secrets is asked about', () {
    expect(CashuChecks.canCheck(_token()), isTrue);
    expect(CashuChecks.canCheck(_token(secrets: const [])), isFalse);
    for (final mint in ['http://localhost:3338', 'http://192.168.1.1/admin']) {
      expect(CashuChecks.canCheck(_token(mint: mint)), isFalse, reason: mint);
    }
  });
}
