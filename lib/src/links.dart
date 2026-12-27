import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'browser_page.dart';
import 'config.dart';
import 'profiles.dart';
import 'storage/local_store.dart';

/// The web page where anyone can write to [pubkey], with or without an account.
/// The server of the page is not told what follows the #.
String invitationOf(String pubkey) => '$appUrl/#${Npub(pubkey).encode()}';

/// Who [uri] invites to write to, null when it is no [invitationOf] someone.
String? inviterIn(Uri uri) => _isOfApp(uri) ? pubkeyIn(uri.fragment) : null;

bool _isOfApp(Uri uri) => uri.host == Uri.parse(appUrl).host;

/// The link to a person the system last gave iolite, kept until a screen can
/// open it: a `nostr:` one (NIP-21), an [invitationOf] someone, or on the web
/// what follows the # in the address of the page.
class NostrLinks extends ValueNotifier<String?> with WidgetsBindingObserver {
  NostrLinks([this._store, this._opened]) : super(null);

  static Future<NostrLinks> load(LocalStore store) async =>
      NostrLinks(store, await store.read(Tables.state, _openedKey));

  static const _openedKey = 'opened_launch_link';
  static final _person = RegExp('^/?(?:npub|nprofile)1');

  final LocalStore? _store;

  /// The invitation iolite was added to the home screen with, once it was
  /// opened.
  final String? _opened;
  String? _launch;

  /// Listens where iolite is registered for these links. On the web, it has to
  /// come before the app, which would look for a screen of that name.
  void listen() {
    if (kIsWeb) {
      final binding = WidgetsBinding.instance..addObserver(this);
      launchedWith(binding.platformDispatcher.defaultRouteName);
      // the navigator writes its own route there in the first frame
      binding.addPostFrameCallback((_) {
        _showInAddressBar();
        addListener(_showInAddressBar);
      });
      return;
    }
    switch (defaultTargetPlatform) {
      case TargetPlatform.android || TargetPlatform.iOS || TargetPlatform.macOS:
        AppLinks().stringLinkStream
            .where(isForPerson)
            .listen((link) => value = link, onError: (_) {});
      default:
    }
  }

  /// Not the link of the share extension of iOS (see Shares), nor the page
  /// alone, which Android gives iolite too.
  @visibleForTesting
  static bool isForPerson(String link) {
    final uri = Uri.tryParse(link);
    if (uri == null) return false;
    return uri.isScheme('nostr') ||
        _isOfApp(uri) && _person.hasMatch(uri.fragment);
  }

  String? take() {
    final link = value;
    value = null;
    if (link != null && link == _launch && BrowserPage.current.isOnHomeScreen) {
      unawaited(_store?.write(Tables.state, {_openedKey: link}));
    }
    return link;
  }

  @visibleForTesting
  void launchedWith(String route) {
    if (route == _opened) return;
    _launch = route;
    _takeRoute(route);
  }

  /// The address of the page changed while iolite is open.
  @override
  Future<bool> didPushRouteInformation(RouteInformation information) async {
    _takeRoute('${information.uri}');
    return true;
  }

  void _takeRoute(String route) {
    if (_person.hasMatch(route)) value = route;
  }

  /// Keeps the link there until it is opened, for a page that is reloaded, or
  /// opened again in another browser.
  void _showInAddressBar() => SystemNavigator.routeInformationUpdated(
    uri: Uri.parse(value ?? '/'),
    replace: true,
  );
}
