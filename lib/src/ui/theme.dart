import 'package:material_ui/material_ui.dart';

import 'window_header.dart';

/// Iolite shows violet-blue along one axis and honey along another. The app
/// uses the same pair: violet (primary) for what the identity does, honey
/// (tertiary) for what the data keys do.
abstract final class IoliteTheme {
  static const _violet = Color(0xFF474B9C);
  static const _honey = Color(0xFF856313);

  static final light = _theme(
    ColorScheme.fromSeed(
      seedColor: _violet,
      primary: _violet,
      tertiary: _honey,
      tertiaryContainer: const Color(0xFFF6E7BF),
      onTertiaryContainer: const Color(0xFF3F2E00),
      surface: const Color(0xFFFBFAFD),
      surfaceContainerLow: const Color(0xFFF3F2F8),
      surfaceContainer: const Color(0xFFECEBF3),
    ),
  );

  static final dark = _theme(
    ColorScheme.fromSeed(
      seedColor: _violet,
      brightness: Brightness.dark,
      primary: const Color(0xFFB4B7F2),
      onPrimary: const Color(0xFF1B1E5C),
      primaryContainer: const Color(0xFF3A3E8C),
      onPrimaryContainer: const Color(0xFFE2E2FF),
      tertiary: const Color(0xFFE3BE6A),
      tertiaryContainer: const Color(0xFF4A3A0E),
      onTertiaryContainer: const Color(0xFFF6E7BF),
      surface: const Color(0xFF13131D),
      surfaceContainerLow: const Color(0xFF191926),
      surfaceContainer: const Color(0xFF20202F),
    ),
  );

  static ThemeData _theme(ColorScheme scheme) {
    final base = ThemeData(colorScheme: scheme, useMaterial3: true);
    // Material spaces out the letters of its small sizes, which reads loose
    // next to the tight titles
    TextStyle? flat(TextStyle? style) => style?.copyWith(letterSpacing: 0);
    final text = base.textTheme;
    return base.copyWith(
      scaffoldBackgroundColor: scheme.surface,
      textTheme: text.copyWith(
        headlineMedium: text.headlineMedium?.copyWith(
          fontWeight: FontWeight.w600,
          letterSpacing: -0.6,
        ),
        titleLarge: text.titleLarge?.copyWith(
          fontWeight: FontWeight.w600,
          letterSpacing: -0.3,
        ),
        titleMedium: flat(text.titleMedium)
            ?.copyWith(fontWeight: FontWeight.w600),
        titleSmall: flat(text.titleSmall),
        bodyLarge: flat(text.bodyLarge)?.copyWith(fontSize: 15, height: 1.45),
        bodyMedium: flat(text.bodyMedium)?.copyWith(height: 1.45),
        bodySmall: flat(text.bodySmall),
        labelLarge: flat(text.labelLarge),
        labelMedium: flat(text.labelMedium),
        labelSmall: flat(text.labelSmall),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        centerTitle: false,
        toolbarHeight: headerHeight,
        actionsPadding: const EdgeInsets.only(right: 8),
      ),
      badgeTheme: BadgeThemeData(textColor: scheme.onPrimary),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant.withValues(alpha: 0.5),
        space: 1,
      ),
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
        selectedColor: scheme.onSurface,
        selectedTileColor: scheme.surfaceContainer,
      ),
      popupMenuTheme: PopupMenuThemeData(
        elevation: 0,
        color: scheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerLow,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }
}

/// The bubbles of what others wrote.
extension ReceivedColor on ColorScheme {
  Color get received => switch (brightness) {
    Brightness.light => const Color(0xFFE1E0EC),
    Brightness.dark => const Color(0xFF2A2A3E),
  };
}

/// For a field without a label: its fill alone, until it has the focus.
final quietFieldBorder = OutlineInputBorder(
  borderRadius: BorderRadius.circular(12),
  borderSide: BorderSide.none,
);

/// Which key a piece of interface is about.
enum KeyAxis {
  identity,
  data;

  Color color(ColorScheme scheme) => switch (this) {
    identity => scheme.primary,
    data => scheme.tertiary,
  };
}

/// A small lozenge in the color of its key.
class KeyMark extends StatelessWidget {
  final KeyAxis axis;
  final double size;

  const KeyMark(this.axis, {super.key, this.size = 10});

  @override
  Widget build(BuildContext context) => Transform.rotate(
    angle: 0.785398,
    child: Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: axis.color(Theme.of(context).colorScheme),
        borderRadius: BorderRadius.circular(size / 5),
      ),
    ),
  );
}
