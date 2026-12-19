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
