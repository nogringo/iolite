import 'package:flutter/widgets.dart';
import 'package:iolite/src/language.dart';

/// Follows the system until a language is picked, and saves nothing.
class FakeLanguage extends ValueNotifier<Locale?> implements Language {
  FakeLanguage() : super(null);

  @override
  Future<void> pick(Locale? locale) async => value = locale;
}
