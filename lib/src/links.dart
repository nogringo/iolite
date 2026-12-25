import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';

/// The `nostr:` link (NIP-21) the system last gave iolite, kept until a screen
/// can open it.
class NostrLinks extends ValueNotifier<String?> {
  NostrLinks() : super(null);

  /// Listens where iolite is registered for these links.
  void listen() {
    if (kIsWeb) return;
    switch (defaultTargetPlatform) {
      case TargetPlatform.android || TargetPlatform.iOS || TargetPlatform.macOS:
        AppLinks().stringLinkStream
            // the share extension of iOS has a link of its own, see Shares
            .where((link) => link.toLowerCase().startsWith('nostr:'))
            .listen((link) => value = link, onError: (_) {});
      default:
    }
  }

  String? take() {
    final link = value;
    value = null;
    return link;
  }
}
