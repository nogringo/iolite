import 'package:material_ui/material_ui.dart';

import '../language.dart';
import 'l10n.dart';

Future<void> showLanguageDialog(BuildContext context, Language language) =>
    showDialog<void>(
      context: context,
      builder: (_) => _LanguageDialog(language: language),
    );

class _LanguageDialog extends StatelessWidget {
  final Language language;

  const _LanguageDialog({required this.language});

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.language),
    contentPadding: const EdgeInsets.symmetric(vertical: 16),
    scrollable: true,
    // a choice applies at once and leaves the dialog open: the arrow keys
    // choose each language they go through
    content: ValueListenableBuilder(
      valueListenable: language,
      builder: (context, picked, _) => RadioGroup<Locale?>(
        groupValue: picked,
        onChanged: language.pick,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            RadioListTile<Locale?>(
              value: null,
              title: Text(context.l10n.systemLanguage),
            ),
            for (final locale in AppLocalizations.supportedLocales)
              RadioListTile<Locale?>(
                value: locale,
                title: Text(lookupAppLocalizations(locale).languageName),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.l10n.close),
      ),
    ],
  );
}
