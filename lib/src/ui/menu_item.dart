import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// An entry of a menu. A [PopupMenuItem] stays 48 high even where a mouse
/// points and the platform asks for less.
class MenuItem<T> extends PopupMenuItem<T> {
  /// Whether it deletes something, which its color tells.
  final bool destroys;

  MenuItem({
    super.key,
    super.value,
    super.enabled,
    this.destroys = false,
    required Widget super.child,
  }) : super(
         height:
             kMinInteractiveDimension +
             VisualDensity.defaultDensityForPlatform(defaultTargetPlatform)
                 .baseSizeAdjustment
                 .dy,
       );

  @override
  PopupMenuItemState<T, MenuItem<T>> createState() => _MenuItemState<T>();
}

class _MenuItemState<T> extends PopupMenuItemState<T, MenuItem<T>> {
  @override
  Widget? buildChild() => widget.destroys && widget.enabled
      ? DefaultTextStyle.merge(
          style: TextStyle(color: Theme.of(context).colorScheme.error),
          child: widget.child!,
        )
      : widget.child;
}
