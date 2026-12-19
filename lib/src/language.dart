import 'package:flutter/widgets.dart';

import '../l10n/app_localizations.dart';
import 'storage/local_store.dart';

/// The language the user picked on this device, null to follow the system.
class Language extends ValueNotifier<Locale?> {
  static const _key = 'language';

  final LocalStore _store;

  Language._(this._store, super.value);

  static Future<Language> load(LocalStore store) async {
    final saved = await store.read(Tables.state, _key);
    return Language._(
      store,
      AppLocalizations.supportedLocales
          .where((locale) => locale.toLanguageTag() == saved)
          .firstOrNull,
    );
  }

  Future<void> pick(Locale? locale) {
    value = locale;
    return locale == null
        ? _store.delete(Tables.state, [_key])
        : _store.write(Tables.state, {_key: locale.toLanguageTag()});
  }
}
