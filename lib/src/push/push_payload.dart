import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';

/// What the push server sends to a device, see
/// https://github.com/nogringo/nostr-push-server#using-it-from-an-app.
sealed class PushPayload {
  const PushPayload();

  /// Whether the user may know of what it brings already.
  bool get mayBeOld => false;

  static PushPayload? tryParse(List<int> content) {
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(content));
    } on FormatException {
      return null;
    }
    switch (json) {
      case {'callback': final String url}:
        return PushedCallback(url);
      case {'event': final event}:
        final parsed = Nip01Event.tryFromJson(event);
        return parsed == null ? null : PushedEvent(parsed);
      case {'id': final String id, 'relay': final String url}:
        final relay = RelayUrl.tryParse(url);
        final kind = json['kind'];
        return relay == null
            ? null
            : PushedId(id, relay, kind: kind is int ? kind : null);
      case {'sync': true}:
        return const PushedSync();
      default:
        return null;
    }
  }
}

/// The answer to a subscription: what a relay calls to wake this device.
final class PushedCallback extends PushPayload {
  final String url;
  const PushedCallback(this.url);
}

final class PushedEvent extends PushPayload {
  final Nip01Event event;

  @override
  final bool mayBeOld;

  const PushedEvent(this.event, {this.mayBeOld = false});
}

/// An event that did not fit, to ask [relay] for.
final class PushedId extends PushPayload {
  final String id;
  final RelayUrl relay;

  /// Null when the relay did not give the event to the push server.
  final int? kind;
  const PushedId(this.id, this.relay, {this.kind});
}

/// Events were held back: the relays have them.
final class PushedSync extends PushPayload {
  const PushedSync();

  @override
  bool get mayBeOld => true;
}
