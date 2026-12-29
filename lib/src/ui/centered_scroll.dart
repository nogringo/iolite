import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'window_header.dart';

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
      child: _CenteredColumn(
        minHeight: constraints.maxHeight,
        maxWidth: maxWidth,
        padding: padding,
        alignment: alignment,
        child: child,
      ),
    ),
  );
}

/// The column of a [CenteredScroll] as the last sliver of a scroll view: it is
/// centered in what the others leave.
class SliverCenteredColumn extends StatelessWidget {
  final double maxWidth;
  final Widget child;

  const SliverCenteredColumn({
    super.key,
    required this.maxWidth,
    required this.child,
  });

  // a SliverFillRemaining would measure the child wider than maxWidth
  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(
    builder: (context, constraints) => SliverToBoxAdapter(
      child: _CenteredColumn(
        minHeight: math.max(
          0,
          constraints.viewportMainAxisExtent -
              constraints.precedingScrollExtent,
        ),
        maxWidth: maxWidth,
        padding: const EdgeInsets.all(24),
        alignment: Alignment.center,
        child: child,
      ),
    ),
  );
}

class _CenteredColumn extends StatelessWidget {
  final double minHeight;
  final double maxWidth;
  final EdgeInsets padding;
  final AlignmentGeometry alignment;
  final Widget child;

  const _CenteredColumn({
    required this.minHeight,
    required this.maxWidth,
    required this.padding,
    required this.alignment,
    required this.child,
  });

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(minHeight: minHeight),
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
  );
}

/// An app bar whose title lines up with the column of a [CenteredScroll] of
/// [maxWidth] and [gutter], its back button just before it, once the screen
/// is wide enough for that. A line parts it from what scrolls under it.
class ColumnAppBar extends StatefulWidget implements PreferredSizeWidget {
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
  Size get preferredSize => Size.fromHeight(headerHeight);

  @override
  State<ColumnAppBar> createState() => _ColumnAppBarState();
}

class _ColumnAppBarState extends State<ColumnAppBar> {
  ScrollNotificationObserverState? _scrolls;
  var _scrolledUnder = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scrolls?.removeListener(_onScroll);
    _scrolls = ScrollNotificationObserver.maybeOf(context);
    _scrolls?.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrolls?.removeListener(_onScroll);
    super.dispose();
  }

  void _onScroll(ScrollNotification scroll) {
    if (scroll is! ScrollUpdateNotification ||
        scroll.depth != 0 ||
        scroll.metrics.axis != Axis.vertical) {
      return;
    }
    final scrolledUnder = scroll.metrics.extentBefore > 0;
    if (scrolledUnder != _scrolledUnder) {
      setState(() => _scrolledUnder = scrolledUnder);
    }
  }

  @override
  Widget build(BuildContext context) => WindowHeader(child: _bar(context));

  Widget _bar(BuildContext context) {
    final ColumnAppBar(:title, :maxWidth, :gutter) = widget;
    final width = MediaQuery.sizeOf(context).width;
    final start =
        gutter +
        math.max(0.0, (width - 2 * gutter - maxWidth) / 2) -
        WindowButtons.widthOf(context);
    final leadingWidth = start - NavigationToolbar.kMiddleSpacing;
    final line =
        DividerTheme.of(context).color ??
        Theme.of(context).colorScheme.outlineVariant;
    final shape = Border(
      bottom: BorderSide(color: _scrolledUnder ? line : line.withAlpha(0)),
    );
    if (leadingWidth <= kToolbarHeight) {
      return AppBar(shape: shape, title: title);
    }
    final route = ModalRoute.of(context);
    if (!(route?.impliesAppBarDismissal ?? false)) {
      return AppBar(
        shape: shape,
        automaticallyImplyLeading: false,
        titleSpacing: start,
        title: title,
      );
    }
    return AppBar(
      shape: shape,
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
