import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Secondary actions at the start and the main one at the end, on one line
/// when it fits and stacked when it does not.
class SplitActions extends StatelessWidget {
  final List<Widget> start;
  final Widget end;

  const SplitActions({super.key, required this.start, required this.end});

  @override
  Widget build(BuildContext context) => OverflowBar(
    alignment: MainAxisAlignment.spaceBetween,
    overflowAlignment: OverflowBarAlignment.end,
    overflowSpacing: 8,
    children: [
      Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: start),
      end,
    ],
  );
}

/// What a key does, laid out so that its text lines up with the choices of a
/// SignerForm.
class KeyRole extends StatelessWidget {
  static const markWidth = 24.0;
  static const gap = 16.0;

  final KeyAxis axis;
  final Widget child;

  const KeyRole({super.key, required this.axis, required this.child});

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Container(
        width: markWidth,
        margin: const EdgeInsets.only(top: 6, right: gap),
        alignment: Alignment.topCenter,
        child: KeyMark(axis),
      ),
      Expanded(child: child),
    ],
  );
}

/// More choices under a title, which show once the user asks for them.
class FoldedChoices extends StatelessWidget {
  final String title;
  final Widget child;

  FoldedChoices({required this.title, required this.child})
    : super(key: PageStorageKey(title));

  @override
  Widget build(BuildContext context) => ExpansionTile(
    title: Text(title, style: Theme.of(context).textTheme.labelLarge),
    tilePadding: const EdgeInsetsDirectional.only(end: 8),
    shape: const Border(),
    collapsedShape: const Border(),
    children: [child],
  );
}

/// Keeps the hint of a text field without a label as its name for screen
/// readers: the hint itself leaves with the first character typed.
class NamedByHint extends StatelessWidget {
  final TextEditingController controller;
  final String hint;
  final Widget child;

  const NamedByHint({
    super.key,
    required this.controller,
    required this.hint,
    required this.child,
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, child) => Semantics(
      // or it would be read twice
      label: controller.text.isEmpty ? null : hint,
      child: child,
    ),
    child: child,
  );
}

/// What went wrong, read out by a screen reader when it appears.
class ErrorText extends StatelessWidget {
  final String text;

  const ErrorText(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Text(
      text,
      style: TextStyle(color: Theme.of(context).colorScheme.error),
    ),
  );
}
