import 'dart:js_interop';

import 'package:web/web.dart' as web;

bool get isInstalled =>
    web.window.matchMedia('(display-mode: standalone)').matches;

/// Safari, and every browser of an iPhone.
bool get isWebKit => web.window.navigator.vendor.startsWith('Apple');

void reload() => web.window.location.reload();

/// Asks the browser not to erase what iolite keeps when room is short. Firefox
/// then asks the user, which takes [mayAskUser]. The others decide by
/// themselves, and may change their mind as iolite is used.
Future<void> keepStorage({required bool mayAskUser}) async {
  final isFirefox = web.window.navigator.vendor.isEmpty;
  if (isFirefox && !mayAskUser) return;
  try {
    await web.window.navigator.storage.persist().toDart;
  } catch (_) {
    // not there without TLS, and iolite works without it
  }
}
