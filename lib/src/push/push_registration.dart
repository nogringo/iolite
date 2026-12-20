import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';

import 'push_device.dart';

/// NIP-9a: asks relays to call a server when an event arrives.
const kPushSubscriptionKind = 30390;

/// What wakes this device for one identity, as far as it got: an endpoint of
/// the device, the callback the push server gave for it, then the subscription
/// that gives the callback to the relays.
class PushRegistration {
  final String pubkey;

  /// Names it on this device. Random, so that two identities have nothing in
  /// common for the push server.
  String instance;

  /// The `d` tag of [subscription].
  final String d;

  String vapid;
  PushEndpoint? endpoint;
  String? callback;

  /// The kind 30390 of the identity.
  Nip01Event? subscription;

  /// The relays that have [subscription].
  Set<RelayUrl> relays;

  /// When the server and the relays were last asked whether all of it stands,
  /// in seconds.
  int checkedAt;

  PushRegistration({
    required this.pubkey,
    required this.instance,
    required this.d,
    required this.vapid,
    this.endpoint,
    this.callback,
    this.subscription,
    this.relays = const {},
    this.checkedAt = 0,
  });

  /// Whether a message wakes the device.
  bool get isOn => relays.isNotEmpty && holds(subscription);

  /// Whether [event] gives the relays the current callback.
  bool holds(Nip01Event? event) =>
      callback != null && event?.getFirstTag('callback') == callback;

  static PushRegistration? tryDecode(String saved) {
    if (jsonDecode(saved)
        case {
              'pubkey': final String pubkey,
              'instance': final String instance,
              'd': final String d,
              'vapid': final String vapid,
              'relays': final List relays,
              'checkedAt': final int checkedAt,
            } &&
            final json) {
      return PushRegistration(
        pubkey: pubkey,
        instance: instance,
        d: d,
        vapid: vapid,
        endpoint: switch (json['endpoint']) {
          {
            'url': final String url,
            'p256dh': final String p256dh,
            'auth': final String auth,
          } =>
            (url: url, p256dh: p256dh, auth: auth),
          _ => null,
        },
        callback: json['callback'] as String?,
        subscription: Nip01Event.tryFromJson(json['subscription']),
        relays: {
          for (final relay in relays) ?RelayUrl.tryParse(relay as String),
        },
        checkedAt: checkedAt,
      );
    }
    return null;
  }

  String encode() => jsonEncode({
    'pubkey': pubkey,
    'instance': instance,
    'd': d,
    'vapid': vapid,
    'endpoint': switch (endpoint) {
      (:final url, :final p256dh, :final auth) => {
        'url': url,
        'p256dh': p256dh,
        'auth': auth,
      },
      null => null,
    },
    'callback': callback,
    'subscription': subscription?.toJson(),
    'relays': relays.toList(),
    'checkedAt': checkedAt,
  });
}
