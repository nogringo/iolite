import 'package:material_ui/material_ui.dart';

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
