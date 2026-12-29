import 'package:flutter/foundation.dart';

import 'browser_none.dart'
    if (dart.library.js_interop) 'browser_web.dart'
    as browser;

/// How the browser holds the page of iolite. All is false out of a browser.
class BrowserPage {
  /// The one of this device, which a test replaces.
  static var current = BrowserPage(
    isInstalled: browser.isInstalled,
    isWebKit: browser.isWebKit,
  );

  /// Whether the user opened it from the home screen or the dock, as an app.
  final bool isInstalled;
  final bool isWebKit;

  const BrowserPage({this.isInstalled = false, this.isWebKit = false});

  /// Whether the browser erases what iolite keeps after seven days of use
  /// without a visit: https://webkit.org/tracking-prevention/
  bool get isErasedUnvisited => isWebKit && !isInstalled;

  /// Whether it is a tab of an iPhone or an iPad. Their home screen gives
  /// iolite notifications, and a storage that lasts.
  bool get belongsOnHomeScreen => isErasedUnvisited && _isIos;

  /// There, each launch opens the address iolite was added with.
  bool get isOnHomeScreen => isInstalled && _isIos;

  static Future<void> keepStorage({required bool mayAskUser}) =>
      browser.keepStorage(mayAskUser: mayAskUser);

  static void reload() => browser.reload();

  static bool get _isIos => defaultTargetPlatform == TargetPlatform.iOS;
}
