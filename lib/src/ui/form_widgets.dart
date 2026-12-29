import 'package:material_ui/material_ui.dart';

import 'l10n.dart';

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

/// Where the user edits a list: [children], then the [folded] choices.
class ListDialog extends StatelessWidget {
  final String title;
  final List<Widget> children;
  final List<FoldedChoices> folded;
  final List<Widget> actions;

  const ListDialog({
    super.key,
    required this.title,
    required this.children,
    required this.folded,
    required this.actions,
  });

  static const _side = 24 - FoldedChoices._outset;

  @override
  Widget build(BuildContext context) {
    // the title keeps its place, unless a low screen or a large text leaves no
    // room for that once the keyboard is open
    final minHeight = 500 * MediaQuery.textScalerOf(context).scale(14) / 14;
    return AlertDialog(
      title: Text(title),
      scrollable: MediaQuery.sizeOf(context).height < minHeight,
      contentPadding: const EdgeInsets.fromLTRB(_side, 16, _side, 24),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 420 + 2 * FoldedChoices._outset,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: FoldedChoices._outset,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
              ...folded,
            ],
          ),
        ),
      ),
      actions: actions,
    );
  }
}

/// More choices under a title, which show once the user asks for them.
class FoldedChoices extends StatelessWidget {
  /// How far the highlight goes past the text on each side.
  static const _outset = 12.0;

  final String title;
  final Widget child;

  FoldedChoices({required this.title, required this.child})
    : super(key: PageStorageKey(title));

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: ListTileTheme.merge(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      // the highlight would otherwise show past the edges of the scroll view
      child: Material(
        type: MaterialType.transparency,
        child: ExpansionTile(
          title: Text(title, style: Theme.of(context).textTheme.labelLarge),
          tilePadding: const EdgeInsetsDirectional.only(
            start: _outset,
            end: _outset + 8,
          ),
          childrenPadding: const EdgeInsets.symmetric(horizontal: _outset),
          shape: const Border(),
          collapsedShape: const Border(),
          children: [child],
        ),
      ),
    ),
  );
}

/// What few want to know, behind a button that gives way to it.
class Details extends StatefulWidget {
  final String text;

  const Details(this.text, {super.key});

  @override
  State<Details> createState() => _DetailsState();
}

class _DetailsState extends State<Details> {
  /// What a text button keeps before its label.
  static const _padding = 12.0;

  var _isOpen = false;

  @override
  Widget build(BuildContext context) => _isOpen
      ? Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Semantics(
            liveRegion: true,
            child: Text(
              widget.text,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        )
      : Transform.translate(
          offset: const Offset(-_padding, 0),
          child: TextButton(
            onPressed: () => setState(() => _isOpen = true),
            child: Text(context.l10n.details),
          ),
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
