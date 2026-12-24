import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:collection/collection.dart';
import 'package:web/web.dart' as web;

import '../../l10n/app_localizations.dart';
import 'notification_shelf.dart';
import 'push_device.dart';

/// Each instance has a registration of its own, so that the push server
/// cannot tell two identities of a browser apart. See web/push_sw.js.
const _worker = 'push_sw.js';
const _scopes = 'push/';

/// What the worker shows while no page of iolite is in front.
const _pushed = 'iolite:pushed';

/// Where the page leaves the worker the texts it shows.
const _cache = 'iolite';
const _strings = 'push/strings.json';

web.ServiceWorkerContainer get _container => web.window.navigator.serviceWorker;

/// A message of the worker of [kind], null for any other.
JSObject? _fromWorker(web.Event event, String kind) {
  final data = (event as web.MessageEvent).data;
  if (data == null || !data.isA<JSObject>()) return null;
  final message = data as JSObject;
  final said = message['iolite'];
  return said.isA<JSString>() && (said as JSString).toDart == kind
      ? message
      : null;
}

String? _stringIn(JSObject message, String key) {
  final value = message[key];
  return value.isA<JSString>() ? (value as JSString).toDart : null;
}

Future<List<web.ServiceWorkerRegistration>> _pushRegistrations() async {
  final all = (await _container.getRegistrations().toDart).toDart;
  return [
    for (final registration in all)
      if (Uri.parse(registration.scope).path.contains('/$_scopes'))
        registration,
  ];
}

/// The browser, which delivers the pushes itself (Web Push).
class BrowserPushDevice implements PushDevice {
  void Function(PushDeviceEvent event)? _onEvent;

  static bool get isSupported =>
      web.window.navigator.has('serviceWorker') &&
      globalContext.has('PushManager') &&
      globalContext.has('Notification');

  @override
  bool get isBrowser => true;

  @override
  bool ringsFor(String pubkey) => false;

  @override
  Future<void> listen(void Function(PushDeviceEvent event) onEvent) async {
    _onEvent = onEvent;
    _container
      ..addEventListener(
        'message',
        (web.Event event) {
          final message = _fromWorker(event, 'push');
          if (message == null) return;
          final instance = _stringIn(message, 'instance');
          final data = _stringIn(message, 'data');
          if (instance == null || data == null) return;
          onEvent(PushReceived(instance, utf8.encode(data)));
        }.toJS,
      )
      // the messages of a worker wait until the page says it listens
      ..startMessages();
  }

  @override
  Future<bool> hasDistributor() async => true;

  @override
  Future<bool> pickDistributor() async => true;

  @override
  Future<String?> distributor() async =>
      web.Notification.permission == 'granted' ? 'browser' : null;

  @override
  Future<void> register(String instance, {required String vapid}) async {
    final PushDeviceEvent outcome;
    try {
      outcome = EndpointGiven(instance, await _subscribe(instance, vapid));
    } on Object catch (e) {
      return _onEvent?.call(EndpointRefused(instance, '$e'));
    }
    _onEvent?.call(outcome);
  }

  Future<PushEndpoint> _subscribe(String instance, String vapid) async {
    final registration = await _container
        .register(
          _worker.toJS,
          web.RegistrationOptions(scope: '$_scopes$instance/'),
        )
        .toDart;
    // a worker subscribes once it is active
    for (var i = 0; registration.active == null; i++) {
      if (i == 100) throw TimeoutException('the worker did not start');
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final key = base64Url.decode(base64Url.normalize(vapid));
    final manager = registration.pushManager;
    var subscription = await manager.getSubscription().toDart;
    final given = subscription?.options.applicationServerKey?.toDart;
    if (given != null &&
        !const ListEquality<int>().equals(given.asUint8List(), key)) {
      await subscription!.unsubscribe().toDart;
      subscription = null;
    }
    subscription ??= await manager
        .subscribe(
          web.PushSubscriptionOptionsInit(
            userVisibleOnly: true,
            applicationServerKey: key.toJS,
          ),
        )
        .toDart;
    final json = subscription.toJSON();
    final p256dh = _stringIn(json.keys, 'p256dh');
    final auth = _stringIn(json.keys, 'auth');
    if (p256dh == null || auth == null) throw StateError('no Web Push keys');
    return WebPushEndpoint(url: json.endpoint, p256dh: p256dh, auth: auth);
  }

  @override
  Future<void> unregister(String instance) async {
    final registration = await _container
        .getRegistration('$_scopes$instance/')
        .toDart;
    if (registration == null) return;
    final subscription = await registration.pushManager
        .getSubscription()
        .toDart;
    await subscription?.unsubscribe().toDart;
    await registration.unregister().toDart;
  }

  @override
  Future<bool> mayNotify({bool asks = false}) async {
    if (web.Notification.permission == 'granted') return true;
    if (!asks || web.Notification.permission == 'denied') return false;
    return (await web.Notification.requestPermission().toDart).toDart ==
        'granted';
  }

  /// A page cannot open the settings of its browser.
  @override
  Future<void> openSettings() async {}
}

/// The notifications of a browser, which the worker of a push registration
/// shows: a page cannot show one that outlives it.
class BrowserShelf implements NotificationShelf {
  final AppLocalizations Function() l10n;

  BrowserShelf(this.l10n);

  @override
  Future<void> open(void Function(String? payload) onTap) async {
    final cache = await web.window.caches.open(_cache).toDart;
    await cache
        .put(
          _strings.toJS,
          web.Response(jsonEncode({'newMessage': l10n().newMessage}).toJS),
        )
        .toDart;
    _container.addEventListener(
      'message',
      (web.Event event) {
        final message = _fromWorker(event, 'open');
        if (message != null) onTap(_stringIn(message, 'payload'));
      }.toJS,
    );
  }

  /// The worker opens the app with what the tap gives in its address.
  @override
  Future<String?> launchPayload() async {
    final address = Uri.parse(web.window.location.href);
    final payload = address.queryParameters['notification'];
    if (payload == null) return null;
    final rest = {...address.queryParameters}..remove('notification');
    web.window.history.replaceState(
      null,
      '',
      address.replace(queryParameters: rest.isEmpty ? null : rest).toString(),
    );
    return payload;
  }

  @override
  Future<void> post(NotificationContent content) async {
    final registration = (await _pushRegistrations()).firstOrNull;
    if (registration == null) return;
    await _close(registration, _pushed);
    await registration
        .showNotification(
          content.title,
          web.NotificationOptions(
            body: singleLineOf(content) ?? '',
            tag: content.tag,
            icon: 'icons/Icon-192.png',
            renotify: content.alerts,
            silent: !content.alerts,
            timestamp: (content.at ?? DateTime.now()).millisecondsSinceEpoch,
            data: {'payload': content.payload}.jsify(),
          ),
        )
        .toDart;
  }

  @override
  Future<void> cancel(String tag) async {
    for (final registration in await _pushRegistrations()) {
      await _close(registration, tag);
      // what the worker showed stands for a message no page opened
      if (tag.endsWith(':unopened')) await _close(registration, _pushed);
    }
  }

  static Future<void> _close(
    web.ServiceWorkerRegistration registration,
    String tag,
  ) async {
    final shown = await registration
        .getNotifications(web.GetNotificationOptions(tag: tag))
        .toDart;
    for (final notification in shown.toDart) {
      notification.close();
    }
  }

  @override
  Future<Set<String>> shown() async => {
    for (final registration in await _pushRegistrations())
      for (final notification
          in (await registration.getNotifications().toDart).toDart)
        if (notification.tag != _pushed) notification.tag,
  };

  /// What the worker showed while no page had the focus. A muted
  /// conversation, a reaction or a message seen already post nothing that
  /// would take its place.
  @override
  Future<void> settle() async {
    for (final registration in await _pushRegistrations()) {
      await _close(registration, _pushed);
    }
  }
}
