import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_localizations.dart';

/// Keeps iolite running on Android once it is closed (ConnectionService.kt).
class BackgroundRun {
  static const _channel = MethodChannel('iolite/connection');

  final AppLocalizations Function() l10n;

  var _awake = 0;

  BackgroundRun(this.l10n);

  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// [onNetwork] hears each time the device gets a network, while iolite is
  /// kept running.
  void listen(void Function() onNetwork) =>
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'network') onNetwork();
      });

  /// Also after a reboot, until [stop]. Android refuses when iolite is not
  /// before the eyes of the user: asking again later does it.
  Future<void> keep() {
    final l10n = this.l10n();
    return _invoke('keep', {
      'title': l10n.connectedToRelays,
      'channelName': l10n.connection,
    });
  }

  Future<void> stop() => _invoke('stop');

  /// The processor may stop between two messages, but not during [action].
  Future<void> whileAwake(Future<void> Function() action) async {
    if (_awake++ == 0) await _invoke('wake');
    try {
      await action();
    } finally {
      if (--_awake == 0) await _invoke('rest');
    }
  }

  static Future<void> _invoke(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on PlatformException catch (e) {
      debugPrint('Android does not keep iolite running: $e');
    }
  }
}
