import '../../l10n/app_localizations.dart';
import 'notification_shelf.dart';
import 'push_device.dart';

/// Only a browser delivers pushes this way.
abstract class BrowserPushDevice implements PushDevice {
  static bool get isSupported => false;

  factory BrowserPushDevice() => throw UnsupportedError('not a browser');
}

abstract class BrowserShelf implements NotificationShelf {
  factory BrowserShelf(AppLocalizations Function() l10n) =>
      throw UnsupportedError('not a browser');
}
