import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'l10n.dart';

/// Between the messages and the sides, inside the band of a message.
const messageMargin = EdgeInsets.symmetric(horizontal: 16);

/// Whether a finger is what points, on a phone or a tablet: a long press and
/// a swipe act on a message, whose text is then selected from its menu.
bool get fingerFirst =>
    defaultTargetPlatform == TargetPlatform.iOS ||
    defaultTargetPlatform == TargetPlatform.android;

typedef MessageMenu = ({
  Widget button,
  bool isOpen,
  Key anchor,
  void Function(double y) openAt,
});

/// A right click on a message. Over a text it wins at once, or the text
/// selects a word and opens its own menu.
class RightClick extends TapGestureRecognizer {
  bool overText = false;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    if (overText) resolve(GestureDisposition.accepted);
  }
}

/// What a finger does on a message: a long press where it is opens its menu,
/// a swipe to the right answers it. A mouse selects the text with both.
class ByFinger extends StatefulWidget {
  /// Null for a message that has no menu.
  final void Function(Offset at)? onLongPress;

  /// Null for a message the user cannot answer.
  final VoidCallback? onSwipe;
  final Widget child;

  const ByFinger({
    super.key,
    required this.onLongPress,
    required this.onSwipe,
    required this.child,
  });

  @override
  State<ByFinger> createState() => _ByFingerState();
}

class _ByFingerState extends State<ByFinger>
    with SingleTickerProviderStateMixin {
  static const _fingers = {PointerDeviceKind.touch, PointerDeviceKind.stylus};

  /// How far the message follows the finger, and from where it is answered.
  static const _reach = 64.0;
  static const _answersFrom = 48.0;

  /// How far the message is from its place.
  late final _moved = AnimationController(vsync: this, upperBound: _reach);

  /// Where the message would be under the finger, had it not moved.
  Offset _from = Offset.zero;

  /// From there to the finger, which goes further than the message.
  Offset _pull = Offset.zero;

  /// Not for a finger that went up or down more than aside: it was scrolling.
  bool get _answers =>
      _moved.value >= _answersFrom && _pull.dx > _pull.dy.abs();

  @override
  void dispose() {
    _moved.dispose();
    super.dispose();
  }

  void _follow(DragUpdateDetails details) {
    final answered = _answers;
    _pull = details.globalPosition - _from;
    _moved.value = _pull.dx;
    if (_answers && !answered) HapticFeedback.selectionClick();
  }

  void _release({required bool answers}) {
    if (answers && _answers) widget.onSwipe!();
    _moved.animateBack(
      0,
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    final onLongPress = widget.onLongPress;
    final swipes = widget.onSwipe != null;
    if (onLongPress == null && !swipes) return widget.child;
    final settings = MediaQuery.maybeGestureSettingsOf(context);
    return RawGestureDetector(
      // a screen reader has the button of the menu
      excludeFromSemantics: true,
      gestures: {
        if (onLongPress != null)
          LongPressGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                () => LongPressGestureRecognizer(supportedDevices: _fingers),
                (press) => press
                  ..gestureSettings = settings
                  ..onLongPressStart = (details) =>
                      onLongPress(details.globalPosition),
              ),
        if (swipes)
          HorizontalDragGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<
                HorizontalDragGestureRecognizer
              >(
                () =>
                    HorizontalDragGestureRecognizer(supportedDevices: _fingers),
                (swipe) => swipe
                  // twice as far as the list needs to scroll, which a thumb
                  // starts sideways
                  ..gestureSettings = DeviceGestureSettings(
                    touchSlop: 2 * (settings?.touchSlop ?? kTouchSlop),
                  )
                  // a message on its way back from another swipe is caught
                  // where it is
                  ..onStart = ((details) =>
                      _from = details.globalPosition - Offset(_moved.value, 0))
                  ..onUpdate = _follow
                  ..onEnd = ((_) => _release(answers: true))
                  ..onCancel = (() => _release(answers: false)),
              ),
      },
      child: AnimatedBuilder(
        animation: _moved,
        child: widget.child,
        // the message stays the last, or what it holds would start over
        builder: (context, child) => Stack(
          fit: StackFit.passthrough,
          children: [
            if (_moved.value > 0) Positioned.fill(child: _arrow(context)),
            Transform.translate(offset: Offset(_moved.value, 0), child: child),
          ],
        ),
      ),
    );
  }

  /// Comes out from under the message, and tells once it is far enough.
  Widget _arrow(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final shown = min(_moved.value / _answersFrom, 1.0);
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: EdgeInsets.only(left: messageMargin.left),
        child: Opacity(
          opacity: shown,
          child: Transform.scale(
            scale: 0.5 + shown / 2,
            child: Icon(
              Icons.reply,
              color: _answers ? scheme.primary : scheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// Keeps the pointers off its child, which the keyboard and a screen reader
/// still reach: an [IgnorePointer] turns the screen reader away too.
class _OutOfReach extends SingleChildRenderObjectWidget {
  final bool isOut;

  const _OutOfReach({required this.isOut, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderOutOfReach()..isOut = isOut;

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderOutOfReach renderObject,
  ) => renderObject.isOut = isOut;
}

class _RenderOutOfReach extends RenderProxyBox {
  bool isOut = false;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      !isOut && super.hitTest(result, position: position);
}

/// A message beside the button of its menu, which a right click opens too.
/// Where there is a mouse, the button shows only on the message under it, or
/// once the keyboard is on it. Where a finger points, it shows only for the
/// keyboard and for a screen reader: a long press opens the menu.
class MenuOnHover extends StatefulWidget {
  final PopupMenuItemBuilder<VoidCallback> items;

  /// Whether the menu opens on the left of the message, where it leaves it in
  /// sight, or on its right.
  final bool opensOnLeft;
  final Widget Function(BuildContext context, MessageMenu menu) builder;

  const MenuOnHover({
    super.key,
    required this.items,
    required this.opensOnLeft,
    required this.builder,
  });

  @override
  State<MenuOnHover> createState() => _MenuOnHoverState();
}

class _MenuOnHoverState extends State<MenuOnHover> {
  /// On macOS, a mouse that leaves the window is no mouse any more to
  /// Flutter, yet it comes back: the buttons stay hidden.
  static var _mouseCame = false;

  bool _hovered = false;
  bool _focused = false;
  bool _open = false;

  /// The message and its button, which the menu stays clear of.
  final _anchor = GlobalKey();

  /// Opens the menu beside the message, from the height [y] down.
  Future<void> _openAt(double y) async {
    const gap = 8.0;
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final anchor = _anchor.currentContext!.findRenderObject()! as RenderBox;
    final message =
        anchor.localToGlobal(Offset.zero, ancestor: overlay) & anchor.size;
    final top = overlay.globalToLocal(Offset(0, y)).dy;
    final width = overlay.size.width;
    setState(() => _open = true);
    final action = await showMenu<VoidCallback>(
      context: context,
      // a menu grows away from the larger inset: these pick its side
      position: widget.opensOnLeft
          ? RelativeRect.fromLTRB(width, top, width - message.left + gap, 0)
          : RelativeRect.fromLTRB(message.right + gap, top, width, 0),
      items: widget.items(context),
    );
    if (!mounted) return;
    setState(() => _open = false);
    action?.call();
  }

  @override
  Widget build(BuildContext context) {
    final mouse = RendererBinding.instance.mouseTracker;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: widget.builder(context, (
        isOpen: _open,
        anchor: _anchor,
        openAt: _openAt,
        button: ListenableBuilder(
          listenable: mouse,
          builder: (context, button) {
            _mouseCame |= mouse.mouseIsConnected;
            final shown =
                _hovered ||
                _focused ||
                _open ||
                MediaQuery.accessibleNavigationOf(context) ||
                !(_mouseCame || fingerFirst);
            return _OutOfReach(
              // no finger opens the menu from where nothing shows
              isOut: !shown && !_mouseCame,
              child: Opacity(
                opacity: shown ? 1 : 0,
                // hidden from the eye only
                alwaysIncludeSemantics: true,
                child: button,
              ),
            );
          },
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onFocusChange: (focused) => setState(() => _focused = focused),
            child: Builder(
              builder: (button) => IconButton(
                tooltip: context.l10n.messageActions,
                icon: Semantics(
                  expanded: _open,
                  child: Icon(
                    Icons.more_horiz,
                    size: 18,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                // as tall as a bubble of one line
                style: IconButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () => _openAt(
                  (button.findRenderObject()! as RenderBox)
                      .localToGlobal(Offset.zero)
                      .dy,
                ),
              ),
            ),
          ),
        ),
      )),
    );
  }
}
