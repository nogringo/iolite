import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// A centered column of content that scrolls over the full width, so the
/// scroll bar sits at the window edge and not at the column's.
class CenteredScroll extends StatelessWidget {
  final double maxWidth;
  final EdgeInsets padding;
  final AlignmentGeometry alignment;
  final Widget child;

  const CenteredScroll({
    super.key,
    required this.maxWidth,
    required this.child,
    this.padding = const EdgeInsets.all(24),
    this.alignment = Alignment.center,
  });

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => SingleChildScrollView(
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: constraints.maxHeight),
        child: Align(
          alignment: alignment,
          child: Padding(
            padding:
                padding +
                EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: SizedBox(width: double.infinity, child: child),
            ),
          ),
        ),
      ),
    ),
  );
}

/// An app bar whose title lines up with the column of a [CenteredScroll] of
/// [maxWidth] and [gutter], its back button just before it, once the screen
/// is wide enough for that.
class ColumnAppBar extends StatelessWidget implements PreferredSizeWidget {
  final Widget title;
  final double maxWidth;
  final double gutter;

  const ColumnAppBar({
    super.key,
    required this.title,
    required this.maxWidth,
    required this.gutter,
  });

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final start = gutter + math.max(0.0, (width - 2 * gutter - maxWidth) / 2);
    final leadingWidth = start - NavigationToolbar.kMiddleSpacing;
    if (leadingWidth <= kToolbarHeight) return AppBar(title: title);
    final route = ModalRoute.of(context);
    if (!(route?.impliesAppBarDismissal ?? false)) {
      return AppBar(
        automaticallyImplyLeading: false,
        titleSpacing: start,
        title: title,
      );
    }
    return AppBar(
      leadingWidth: leadingWidth,
      leading: Align(
        alignment: AlignmentDirectional.centerEnd,
        child: route is PageRoute && route.fullscreenDialog
            ? const CloseButton()
            : const BackButton(),
      ),
      title: title,
    );
  }
}
