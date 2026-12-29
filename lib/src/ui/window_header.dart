import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

const _channel = MethodChannel('iolite/window');

/// On macOS the headers take the place of the title bar, next to the buttons of
/// the window (MainFlutterWindow.swift).
bool get _isTitleBar =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

/// On macOS, as tall as the bar the system centers its buttons in.
double get headerHeight => _isTitleBar ? 52 : kToolbarHeight;

/// Follows the buttons of the window, which full screen hides.
class WindowFrame extends StatefulWidget {
  final Widget child;

  const WindowFrame({super.key, required this.child});

  @override
  State<WindowFrame> createState() => _WindowFrameState();
}

class _WindowFrameState extends State<WindowFrame> {
  var _isFullScreen = false;

  @override
  void initState() {
    super.initState();
    if (!_isTitleBar) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'fullScreen') throw MissingPluginException();
      setState(() => _isFullScreen = call.arguments as bool);
    });
  }

  @override
  void dispose() {
    if (_isTitleBar) _channel.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => WindowButtons(
    width: _isTitleBar && !_isFullScreen ? 84 : 0,
    child: widget.child,
  );
}

/// The width the buttons of the window take in its top left corner, 0 for what
/// is not in that corner.
class WindowButtons extends InheritedWidget {
  final double width;

  const WindowButtons({super.key, required this.width, required super.child});

  static double widthOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WindowButtons>()?.width ?? 0;

  @override
  bool updateShouldNotify(WindowButtons oldWidget) => width != oldWidget.width;
}

/// A header at the top of the window, whose safe area is clear of its buttons.
/// A double click between what it holds does what it does on a title bar.
class WindowHeader extends StatefulWidget implements PreferredSizeWidget {
  final Widget child;

  const WindowHeader({super.key, required this.child});

  @override
  Size get preferredSize => switch (child) {
    PreferredSizeWidget(:final preferredSize) => preferredSize,
    _ => Size.fromHeight(headerHeight),
  };

  @override
  State<WindowHeader> createState() => _WindowHeaderState();
}

class _WindowHeaderState extends State<WindowHeader> {
  final _sinceClick = Stopwatch();
  var _clickedAt = Offset.zero;

  /// A recognizer of double taps would hold back the buttons of the header.
  void _onClick(TapUpDetails click) {
    final at = click.globalPosition;
    final isSecond =
        _sinceClick.isRunning &&
        _sinceClick.elapsed < kDoubleTapTimeout &&
        (at - _clickedAt).distance < kDoubleTapSlop;
    _sinceClick.reset();
    if (isSecond) {
      _sinceClick.stop();
      unawaited(_channel.invokeMethod('doubleClick'));
    } else {
      _sinceClick.start();
      _clickedAt = at;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_isTitleBar) return widget.child;
    final media = MediaQuery.of(context);
    final padding = media.padding;
    return MediaQuery(
      data: media.copyWith(
        padding: padding.copyWith(
          left: padding.left + WindowButtons.widthOf(context),
        ),
      ),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTapUp: _onClick,
        child: widget.child,
      ),
    );
  }
}
