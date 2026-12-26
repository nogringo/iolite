import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/ui/l10n.dart';

void main() {
  // Chinese goes by its script there
  final languages = {
    for (final locale in AppLocalizations.supportedLocales)
      locale.languageCode == 'zh' ? 'zh-Hans' : locale.toLanguageTag(),
  };

  Map<String, Map<String, String>> read(String path) {
    final catalog = jsonDecode(File(path).readAsStringSync()) as Map;
    return {
      for (final MapEntry(:key, :value) in (catalog['strings'] as Map).entries)
        key as String: {
          for (final MapEntry(:key, :value)
              in (value['localizations'] as Map).entries)
            key as String: value['stringUnit']['value'] as String,
        },
    };
  }

  for (final path in [
    'ios/Runner/InfoPlist.xcstrings',
    'macos/Runner/InfoPlist.xcstrings',
    'apple/Runner/Localizable.xcstrings',
  ]) {
    test('$path speaks every language of iolite', () {
      for (final MapEntry(:key, :value) in read(path).entries) {
        expect(value.keys.toSet(), languages, reason: key);
      }
    });
  }

  for (final system in ['ios', 'macos']) {
    test('$system translates every reason its Info.plist gives', () {
      final plist = File('$system/Runner/Info.plist').readAsStringSync();
      final reasons = RegExp(
        r'<key>(NS\w+UsageDescription)</key>\s*<string>([^<]*)</string>',
      ).allMatches(plist);
      expect(reasons, isNotEmpty);
      expect(
        {
          for (final MapEntry(:key, :value) in read(
            '$system/Runner/InfoPlist.xcstrings',
          ).entries)
            key: value['en'],
        },
        {for (final reason in reasons) reason[1]: reason[2]},
      );
    });
  }
}
