import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/ui/keyring_screen.dart';

void main() {
  const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

  testWidgets('a keyring that opens shows nothing', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      storage,
      (_) async => false,
    );
    await untilKeyringOpens();
    await tester.pump();
    expect(find.text('Try again'), findsNothing);
  });

  testWidgets('a missing keyring is told, until it opens', (tester) async {
    var isOpen = false;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      storage,
      (_) async =>
          isOpen ? false : throw PlatformException(code: 'Libsecret error'),
    );
    var hasOpened = false;
    unawaited(untilKeyringOpens().then((_) => hasOpened = true));
    await tester.pumpAndSettle();
    expect(find.text('Your keyring is not open'), findsOneWidget);

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('Your keyring is not open'), findsOneWidget);
    expect(hasOpened, isFalse);

    isOpen = true;
    await tester.tap(find.text('Try again'));
    await tester.pump();
    expect(hasOpened, isTrue);
  });
}
