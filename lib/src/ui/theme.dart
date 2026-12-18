import 'package:material_ui/material_ui.dart';

/// Iolite shows violet-blue along one axis and honey along another. The app
/// uses the same pair: violet (primary) for what the identity does, honey
/// (tertiary) for what the data keys do.
abstract final class IoliteTheme {
  static const _violet = Color(0xFF474B9C);
  static const _honey = Color(0xFF8F6A14);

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
    return base.copyWith(
      scaffoldBackgroundColor: scheme.surface,
      textTheme: base.textTheme.copyWith(
        headlineMedium: base.textTheme.headlineMedium?.copyWith(
          fontWeight: FontWeight.w600,
          letterSpacing: -0.6,
        ),
        titleLarge: base.textTheme.titleLarge?.copyWith(
          fontWeight: FontWeight.w600,
          letterSpacing: -0.3,
        ),
        titleMedium: base.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w600,
        ),
        bodyLarge: base.textTheme.bodyLarge?.copyWith(
          fontSize: 15,
          height: 1.45,
        ),
        bodyMedium: base.textTheme.bodyMedium?.copyWith(height: 1.45),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        centerTitle: false,
        actionsPadding: const EdgeInsets.only(right: 12),
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant.withValues(alpha: 0.5),
        space: 1,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerLow,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
      ),
    );
  }
}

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
