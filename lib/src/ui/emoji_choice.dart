import 'package:emoji_picker_flutter/emoji_picker_flutter.dart';
import 'package:material_ui/material_ui.dart';

import 'l10n.dart';

/// Lets the user pick any emoji: in a sheet on a phone, in a window elsewhere.
/// Null when they pick none.
Future<String?> pickEmoji(BuildContext context) {
  if (MediaQuery.sizeOf(context).shortestSide < 600) {
    return showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (_) => const SafeArea(child: _EmojiChoice(height: 320)),
    );
  }
  return showDialog<String>(
    context: context,
    builder: (_) => const Dialog(
      clipBehavior: Clip.antiAlias,
      child: SizedBox(width: 380, child: _EmojiChoice(height: 380)),
    ),
  );
}

/// The languages of iolite alone: those of the package would all end up in the
/// app otherwise.
List<CategoryEmoji> _emojiSetOf(Locale locale) => switch (locale.languageCode) {
  'de' => emojiSetGerman,
  'es' => emojiSetSpanish,
  'fi' => emojiSetFinnish,
  'fr' => emojiSetFrance,
  'it' => emojiSetItalian,
  'ja' => emojiSetJapanese,
  'pt' => emojiSetPortuguese,
  'ru' => emojiSetRussian,
  'zh' => emojiSetChinese,
  _ => emojiSetEnglish,
};

class _EmojiChoice extends StatelessWidget {
  final double height;

  const _EmojiChoice({required this.height});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final locale = Localizations.localeOf(context);
    final background =
        Theme.of(context).dialogTheme.backgroundColor ??
        scheme.surfaceContainerHigh;
    return EmojiPicker(
      onEmojiSelected: (_, emoji) => Navigator.of(context).pop(emoji.emoji),
      config: Config(
        height: height,
        locale: locale,
        emojiSet: _emojiSetOf,
        emojiViewConfig: EmojiViewConfig(
          columns: 8,
          emojiSizeMax: 28,
          backgroundColor: background,
        ),
        categoryViewConfig: CategoryViewConfig(
          // the package keeps them apart from the store of iolite, for every
          // identity of the device at once
          recentTabBehavior: RecentTabBehavior.NONE,
          initCategory: Category.SMILEYS,
          backgroundColor: background,
          indicatorColor: scheme.primary,
          iconColor: scheme.onSurfaceVariant,
          iconColorSelected: scheme.primary,
          dividerColor: scheme.outlineVariant,
        ),
        skinToneConfig: SkinToneConfig(
          dialogBackgroundColor: scheme.surfaceContainerHighest,
          indicatorColor: scheme.onSurfaceVariant,
        ),
        bottomActionBarConfig: BottomActionBarConfig(
          showBackspaceButton: false,
          backgroundColor: background,
          buttonColor: background,
          buttonIconColor: scheme.onSurfaceVariant,
        ),
        searchViewConfig: SearchViewConfig(
          backgroundColor: background,
          buttonIconColor: scheme.onSurfaceVariant,
          hintText: context.l10n.search,
          inputTextStyle: TextStyle(color: scheme.onSurface),
          hintTextStyle: TextStyle(color: scheme.onSurfaceVariant),
          includeEnglishKeywords: locale.languageCode != 'en',
        ),
      ),
    );
  }
}
