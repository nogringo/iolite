import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'config.dart';
import 'release_package.dart';
import 'storage/local_store.dart';

/// A version of iolite that is out.
class Update {
  final String version;

  /// The package for this device, or the page that has them all. Null on the
  /// web, where the page only has to load again.
  final Uri? download;

  const Update(this.version, [this.download]);
}

/// Looks once a day for a version of iolite newer than the one that runs.
class Updates extends ChangeNotifier {
  static const _offKey = 'updates_off';
  static const _latestKey = 'updates_latest';
  static const _checkedAtKey = 'updates_checked_at';
  static const _dismissedKey = 'updates_dismissed';
  static const _maxAge = Duration(days: 1);
  static const _channel = MethodChannel('iolite/updates');

  /// The apps of Android that update what they installed.
  static const _stores = {
    'dev.zapstore.app',
    'dev.imranr.obtainium',
    'dev.imranr.obtainium.fdroid',
  };

  final LocalStore store;
  final http.Client client;

  /// Describes the latest version, as GitHub does a release or as the
  /// version.json of Flutter.
  final Uri source;

  /// The version that runs. On the web, the number of its deployment.
  final String running;

  /// How the name of the package for this device ends, null when none is.
  final String? package;
  final Duration timeout;
  final DateTime Function() _now;

  var _isOn = true;
  Update? _latest;
  String? _dismissed;
  DateTime? _checkedAt;
  Future<void>? _check;

  Updates._({
    required this.store,
    required this.client,
    required this.source,
    required this.running,
    required this.package,
    required this.timeout,
    required this._now,
  });

  /// Null where iolite has nothing to look for: a store updates it.
  static Future<Updates?> open(LocalStore store) async {
    final running = kIsWeb ? appBuildNumber : appBuildName;
    if (running == null) return null;
    if (!kIsWeb) {
      if (releaseSource == '') return null;
      if (defaultTargetPlatform == TargetPlatform.iOS) return null;
      if (defaultTargetPlatform == TargetPlatform.android &&
          _stores.contains(await _channel.invokeMethod<String>('installer'))) {
        return null;
      }
    }
    return load(
      store: store,
      client: http.Client(),
      source: kIsWeb
          ? Uri.base.resolve('version.json')
          : Uri.parse(releaseSource),
      running: running,
      package: releasePackage,
    );
  }

  static Future<Updates> load({
    required LocalStore store,
    required http.Client client,
    required Uri source,
    required String running,
    String? package,
    Duration timeout = const Duration(seconds: 30),
    DateTime Function() now = DateTime.now,
  }) async {
    final saved = await store.readMany(Tables.state, [
      _offKey,
      _latestKey,
      _checkedAtKey,
      _dismissedKey,
    ]);
    final checkedAt = int.tryParse(saved[_checkedAtKey] ?? '');
    return Updates._(
        store: store,
        client: client,
        source: source,
        running: running,
        package: package,
        timeout: timeout,
        now: now,
      )
      .._isOn = saved[_offKey] == null
      .._latest = _decode(saved[_latestKey])
      .._dismissed = saved[_dismissedKey]
      .._checkedAt = checkedAt == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(checkedAt);
  }

  /// Whether the user lets iolite look.
  bool get isOn => _isOn;

  /// The version to offer, null when there is none or the user dismissed it.
  Update? get offered => switch (_latest) {
    final latest?
        when _isOn &&
            latest.version != _dismissed &&
            _isNewer(latest.version) =>
      latest,
    _ => null,
  };

  Future<void> setOn(bool isOn) async {
    _isOn = isOn;
    notifyListeners();
    if (isOn) {
      await store.delete(Tables.state, [_offKey]);
      await keepUp();
    } else {
      await store.write(Tables.state, {_offKey: 'true'});
    }
  }

  /// Offers the next version only.
  Future<void> dismiss() async {
    final version = offered?.version;
    if (version == null) return;
    _dismissed = version;
    notifyListeners();
    await store.write(Tables.state, {_dismissedKey: version});
  }

  /// Looks again when the last answer is a day old.
  Future<void> keepUp() =>
      _check ??= _keepUp().whenComplete(() => _check = null);

  Future<void> _keepUp() async {
    if (!_isOn) return;
    final age = switch (_checkedAt) {
      final checkedAt? => _now().difference(checkedAt),
      null => null,
    };
    // a clock set back would otherwise keep the answer until it catches up
    if (age != null && !age.isNegative && age < _maxAge) return;
    try {
      final response = await client.get(source).timeout(timeout);
      if (response.statusCode != 200) return;
      final latest = _latestIn(jsonDecode(response.body));
      if (latest == null) return;
      final checkedAt = _now();
      _latest = latest;
      _checkedAt = checkedAt;
      notifyListeners();
      await store.write(Tables.state, {
        _latestKey: jsonEncode([latest.version, ?latest.download?.toString()]),
        _checkedAtKey: '${checkedAt.millisecondsSinceEpoch}',
      });
    } on Exception {
      // tried again when the app is next in front
    }
  }

  Update? _latestIn(Object? answer) => switch (answer) {
    {
      'tag_name': final String tag,
      'html_url': final String page,
      'assets': final List<dynamic> assets,
    } =>
      Update(
        tag.startsWith('v') ? tag.substring(1) : tag,
        Uri.parse(_packageIn(assets) ?? page),
      ),
    {'build_number': final String build} => Update(build),
    _ => null,
  };

  String? _packageIn(List<dynamic> assets) {
    final package = this.package;
    if (package == null) return null;
    for (final asset in assets) {
      if (asset
          case {
            'name': final String name,
            'browser_download_url': final String address,
          }
          when name.endsWith(package)) {
        return address;
      }
    }
    return null;
  }

  bool _isNewer(String version) {
    final (theirs, ours) = (_numbersOf(version), _numbersOf(running));
    if (theirs == null || ours == null) return false;
    for (final (i, number) in theirs.indexed) {
      final own = i < ours.length ? ours[i] : 0;
      if (number != own) return number > own;
    }
    return false;
  }

  /// Null when [version] is not only made of numbers and dots.
  static List<int>? _numbersOf(String version) {
    final numbers = version.split('.').map(int.tryParse).toList();
    return numbers.contains(null) ? null : numbers.nonNulls.toList();
  }

  static Update? _decode(String? saved) =>
      switch (saved == null ? null : jsonDecode(saved)) {
        [final String version] => Update(version),
        [final String version, final String download] => Update(
          version,
          Uri.parse(download),
        ),
        _ => null,
      };
}
