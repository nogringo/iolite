import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/ui/centered_scroll.dart';
import 'package:iolite/src/ui/window_header.dart';
import 'package:material_ui/material_ui.dart';

const _channel = MethodChannel('iolite/window');

/// Where the last button of the window ends, with some air.
const _buttonsEnd = 84.0;

final _onMacOS = TargetPlatformVariant.only(TargetPlatform.macOS);

Widget _app(PreferredSizeWidget header) => MaterialApp(
  // the theme of iolite keeps the height of the first platform
  theme: ThemeData(
    appBarTheme: AppBarTheme(toolbarHeight: headerHeight, centerTitle: false),
  ),
  builder: (context, child) => WindowFrame(child: child!),
  home: Scaffold(appBar: header),
);

Future<void> _setFullScreen(WidgetTester tester, bool isFull) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    _channel.name,
    _channel.codec.encodeMethodCall(MethodCall('fullScreen', isFull)),
    (_) {},
  );
  await tester.pump();
}

void main() {
  final header = WindowHeader(
    child: AppBar(leading: const BackButton(), title: const Text('title')),
  );
  double leftOf(WidgetTester tester, Finder finder) =>
      tester.getTopLeft(finder).dx;

  testWidgets('a header is clear of the buttons of the window, but in full '
      'screen', (tester) async {
    await tester.pumpWidget(_app(header));
    final back = find.byType(BackButton);
    expect(leftOf(tester, back), greaterThanOrEqualTo(_buttonsEnd));
    // the system centers its buttons in 52
    expect(tester.getCenter(find.text('title')).dy, 26);

    await _setFullScreen(tester, true);
    expect(leftOf(tester, back), lessThan(_buttonsEnd));
    await _setFullScreen(tester, false);
    expect(leftOf(tester, back), greaterThanOrEqualTo(_buttonsEnd));
  }, variant: _onMacOS);

  testWidgets('elsewhere, a header starts at the edge', (tester) async {
    await tester.pumpWidget(_app(header));
    expect(leftOf(tester, find.byType(BackButton)), lessThan(_buttonsEnd));
    expect(tester.getCenter(find.text('title')).dy, kToolbarHeight / 2);
  }, variant: TargetPlatformVariant.all(excluding: {TargetPlatform.macOS}));

  testWidgets('a centered title stays over its column, or gives way to the '
      'buttons of the window', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const bar = ColumnAppBar(title: Text('title'), maxWidth: 600, gutter: 24);
    for (final (width, left) in [(1200.0, 300.0), (640.0, 100.0)]) {
      tester.view.physicalSize = Size(width, 700);
      await tester.pumpWidget(_app(bar));
      expect(leftOf(tester, find.text('title')), left);
    }
  }, variant: _onMacOS);

  testWidgets('a double click on a header reaches the window, unless it is on '
      'one of its buttons', (tester) async {
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
      call,
    ) async {
      calls.add(call.method);
      return null;
    });
    var pressed = 0;
    await tester.pumpWidget(
      _app(
        WindowHeader(
          child: AppBar(
            title: const Text('title'),
            actions: [
              IconButton(
                onPressed: () => pressed++,
                icon: const Icon(Icons.call),
              ),
            ],
          ),
        ),
      ),
    );
    Future<void> click(Offset at) =>
        tester.tapAt(at, kind: PointerDeviceKind.mouse);

    final button = tester.getCenter(find.byType(IconButton));
    await click(button);
    // at once: nothing waits to know whether a second click comes
    expect(pressed, 1);
    await click(button);
    expect(pressed, 2);
    expect(calls, isEmpty);

    final empty = tester.getCenter(find.byType(AppBar));
    await click(empty);
    expect(calls, isEmpty);
    await click(empty);
    expect(calls, ['doubleClick']);
    // a third click starts over
    await click(empty);
    expect(calls, hasLength(1));
    await tester.pumpAndSettle();
  }, variant: _onMacOS);
}
