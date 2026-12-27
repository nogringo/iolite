import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../calls/call_signals.dart' show kCallWrapKind;
import '../chat/models.dart' show expirationOf, hexOf;
import '../storage/local_store.dart';
import 'live_connection.dart';
import 'push_device.dart';
import 'push_payload.dart';
import 'push_registration.dart';
import 'push_server.dart';

enum PushProblem {
  /// The user does not let the app show notifications.
  notAllowed,

  /// No app of this device delivers pushes.
  noDistributor,

  /// That app gave no endpoint.
  distributorFailed,

  serverFailed,

  /// The push server has the endpoint, and nothing came through it.
  nothingCame,

  /// No message relay calls a push server (NIP-9a).
  noRelay,
  relaysSilent,
  relaysRefused,
  notSigned,
}

class PushException implements Exception {
  final PushProblem problem;

  /// What the server, the relays or the signer said, in English.
  final String detail;

  const PushException(this.problem, [this.detail = '']);

  @override
  String toString() => 'PushException: ${problem.name} $detail'.trim();
}

/// Has the message relays of the identities wake this device, see
/// docs/services.md.
class PushSubscriptions extends ChangeNotifier {
  final LocalStore store;
  final PushDevice device;
  final PushServer server;
  final RelayManager relayManager;
  final RelayReqs reqs;
  final RelayPublishes publishes;
  final DmRelaysFetcher dmRelays;

  /// Takes the place of the pushes where nothing delivers them. Null where
  /// iolite cannot run once closed.
  final LiveConnection? connection;

  /// Asks the relays what they can do (NIP-11).
  final http.Client client;

  /// Null when the signer of the identity would have to ask a user who is not
  /// there.
  final NostrSigner? Function(String pubkey) signerNow;

  /// Gets what came for an identity of this device.
  final void Function(String pubkey, PushPayload payload) onPush;

  /// How long the endpoint and the callback may take to come.
  final Duration patience;

  static const _lifetime = Duration(days: 90);
  static const _renewedBefore = Duration(days: 30);
  static const _checkedEvery = Duration(days: 1);
  static const _timeout = Duration(seconds: 15);

  final _registrations = <String, PushRegistration>{};
  final _declined = <String>{};
  final _settling = <String, Future<void>>{};

  /// What [_advance] waits for, by instance.
  final _endpoints = <String, Completer<void>>{};
  final _callbacks = <String, Completer<void>>{};
  final _random = Random.secure();

  PushSubscriptions({
    required this.store,
    required this.device,
    required this.server,
    required this.relayManager,
    required this.reqs,
    required this.publishes,
    required this.dmRelays,
    required this.signerNow,
    required this.onPush,
    this.connection,
    http.Client? client,
    this.patience = const Duration(seconds: 25),
  }) : client = client ?? http.Client();

  Future<void> open() async {
    for (final saved in (await store.readAll(Tables.push)).values) {
      // null for those of [connection]
      final registration = PushRegistration.tryDecode(saved);
      if (registration == null) continue;
      _registrations[registration.pubkey] = registration;
    }
    _declined.addAll((await store.readAll(Tables.state)).keys);
    await device.listen(_onEvent);
    await connection?.open();
  }

  /// The identities that asked for notifications on this device.
  Iterable<String> get pubkeys => {
    ..._registrations.keys,
    ...?connection?.pubkeys,
  };

  /// Whether the user asked for the notifications of [pubkey], working or not.
  bool isWanted(String pubkey) =>
      _registrations.containsKey(pubkey) || isConnected(pubkey);

  bool isOn(String pubkey) =>
      (_registrations[pubkey]?.isOn ?? false) || isConnected(pubkey);

  /// Whether iolite listens to the message relays of [pubkey] by itself.
  bool isConnected(String pubkey) => connection?.has(pubkey) ?? false;

  /// Whether [turnOn] would have iolite do so.
  Future<bool> wouldConnect() async =>
      connection != null && !await device.hasDistributor();

  /// Whether the relays are being asked to wake this device for [pubkey].
  bool isSettling(String pubkey) => _settling.containsKey(pubkey);

  /// Whether the user was offered the notifications of [pubkey] and said no.
  bool isDeclined(String pubkey) => _declined.contains(pubkey);

  Future<void> decline(String pubkey) async {
    _declined.add(pubkey);
    notifyListeners();
    await store.write(Tables.state, {pubkey: ''});
  }

  /// Has the message relays of [signer], an identity, wake this device. One
  /// signature, or none when iolite listens to them by itself. Throws a
  /// [PushException], and leaves nothing behind then, save for
  /// [PushProblem.nothingCame]: the rest follows what comes later.
  Future<void> turnOn(NostrSigner signer) async {
    final pubkey = signer.publicKey;
    if (await wouldConnect()) return _connect(pubkey);
    // the tap would be too far behind once the relays answered
    if (device.isBrowser && !await device.mayNotify(asks: true)) {
      throw const PushException(PushProblem.notAllowed);
    }
    // first: without one, the rest would be for nothing
    await _pushRelaysOf(await _messageRelaysOf(pubkey));
    if (!await device.mayNotify(asks: true)) {
      throw const PushException(PushProblem.notAllowed);
    }
    if (!await device.pickDistributor()) {
      throw const PushException(PushProblem.noDistributor);
    }
    final isNew = !_registrations.containsKey(pubkey);
    final registration = _registrations[pubkey] ??= PushRegistration(
      pubkey: pubkey,
      instance: _randomName(),
      d: _randomName(),
      vapid: '',
    );
    try {
      await _settle(registration, signer);
    } on PushException catch (e) {
      // Android may not let the distributor run until the user opens it
      if (isNew && e.problem != PushProblem.nothingCame) {
        await _unregister(pubkey);
      }
      rethrow;
    }
    await _forgetDeclined(pubkey);
  }

  Future<void> _connect(String pubkey) async {
    final relays = await _listenedRelaysOf(pubkey);
    if (!await device.mayNotify(asks: true)) {
      throw const PushException(PushProblem.notAllowed);
    }
    // of a distributor that is gone
    await _unregister(pubkey);
    await connection!.listen(pubkey, relays);
    await _forgetDeclined(pubkey);
    notifyListeners();
  }

  Future<Set<RelayUrl>> _listenedRelaysOf(String pubkey) async {
    final relays = dmRelaysOf(await _messageRelaysOf(pubkey)).toSet();
    if (relays.isEmpty) throw const PushException(PushProblem.noRelay);
    return relays;
  }

  Future<void> _forgetDeclined(String pubkey) async {
    _declined.remove(pubkey);
    await store.delete(Tables.state, [pubkey]);
  }

  /// Costs no signature: the push server answers the relays that the device is
  /// gone, and they delete the subscription. Save on iOS and macOS, where Apple
  /// keeps taking pushes for a token long after the app gave it back: the
  /// relays are then asked to delete it, when the identity can sign.
  Future<void> turnOff(String pubkey) async {
    if (isConnected(pubkey)) {
      await connection!.remove(pubkey);
      notifyListeners();
    }
    await _unregister(pubkey);
  }

  Future<void> _unregister(String pubkey) async {
    final registration = _registrations.remove(pubkey);
    if (registration == null) return;
    await store.delete(Tables.push, [pubkey]);
    await device.unregister(registration.instance);
    notifyListeners();
    if (registration.endpoint is ApnsEndpoint) await _withdraw(registration);
  }

  /// NIP-09, to the relays that have the subscription.
  Future<void> _withdraw(PushRegistration registration) async {
    final pubkey = registration.pubkey;
    final subscription = registration.subscription;
    final signer = signerNow(pubkey);
    if (subscription == null || signer == null) return;
    try {
      final deletion = await signer.sign(
        Nip01Event(
          pubkey: pubkey,
          kind: 5,
          tags: [
            ['a', '$kPushSubscriptionKind:$pubkey:${registration.d}'],
            ['e', subscription.id],
            ['k', '$kPushSubscriptionKind'],
          ],
          content: '',
        ),
      );
      await publishes
          .publish(
            deletion,
            relays: registration.relays.toList(),
            auth: AuthPolicy.allow(signer),
            timeout: _timeout,
          )
          .done;
    } on Exception {
      // a relay that keeps it calls for an identity the extension ignores
    }
  }

  /// Forgets all there is of [pubkey] here.
  Future<void> forget(String pubkey) async {
    await turnOff(pubkey);
    await _forgetDeclined(pubkey);
  }

  /// Repairs what no longer stands for [signer], an identity. Looks for it once
  /// a day, or at once with [now]. One signature when the message relays or the
  /// endpoint changed, and every two months.
  Future<void> keepUp(NostrSigner signer, {bool now = false}) async {
    if (isConnected(signer.publicKey)) {
      final relays = await _listenedRelaysOf(signer.publicKey);
      if (isConnected(signer.publicKey)) {
        await connection!.listen(signer.publicKey, relays);
      }
    }
    if (_settling[signer.publicKey] case final ongoing?) {
      if (!now) return;
      await ongoing.catchError((Object _) {});
    }
    final registration = _registrations[signer.publicKey];
    if (registration == null) return;
    if (await device.distributor() == null) {
      return _unregister(registration.pubkey);
    }
    if (registration.vapid.isNotEmpty) {
      // UnifiedPush asks for it at each launch
      await device.register(registration.instance, vapid: registration.vapid);
    }
    final isDue = _now() - registration.checkedAt >= _checkedEvery.inSeconds;
    final subscription = registration.subscription;
    if (!isDue &&
        !now &&
        registration.holds(subscription) &&
        _filterIn(subscription!) == _filterFor(registration.pubkey)) {
      return;
    }
    if (registration.callback case final callback? when isDue) {
      if (await server.knows(callback) == false) registration.callback = null;
      registration.relays = await _holding(registration, signer);
      await _save(registration);
    }
    await _settle(registration, signer);
  }

  Future<void> _onEvent(PushDeviceEvent event) async {
    final registration = _registrations.values.firstWhereOrNull(
      (registration) => registration.instance == event.instance,
    );
    if (registration == null) {
      // of an identity that left while the distributor was out of reach
      if (event is! EndpointGone) await device.unregister(event.instance);
      return;
    }
    switch (event) {
      case EndpointGiven(:final endpoint):
        final isNew = endpoint != registration.endpoint;
        if (isNew) {
          registration
            ..endpoint = endpoint
            ..callback = null;
          await _save(registration);
        }
        _endpoints.remove(event.instance)?.complete();
        if (!isNew) return;
        _goOn(registration);
        notifyListeners();
      case EndpointRefused(:final reason):
        _endpoints
            .remove(event.instance)
            ?.completeError(
              PushException(PushProblem.distributorFailed, reason),
            );
      case EndpointGone():
        await _unregister(registration.pubkey);
      case PushReceived(:final content):
        switch (PushPayload.tryParse(content)) {
          case PushedCallback(:final url):
            if (registration.callback != null || !server.gave(url)) return;
            registration.callback = url;
            await _save(registration);
            _callbacks.remove(event.instance)?.complete();
            _goOn(registration);
          case final payload?:
            onPush(registration.pubkey, payload);
          case null:
        }
    }
  }

  /// Goes on with what came while nothing waited for it.
  void _goOn(PushRegistration registration) {
    if (_settling.containsKey(registration.pubkey)) return;
    final signer = signerNow(registration.pubkey);
    if (signer == null) return;
    _settle(
      registration,
      signer,
    ).catchError((Object _) {}, test: (error) => error is PushException);
  }

  Future<void> _settle(PushRegistration registration, NostrSigner signer) {
    final pubkey = registration.pubkey;
    final ongoing = _settling[pubkey];
    if (ongoing != null) return ongoing;
    final settled = _settling[pubkey] = _advance(registration, signer)
        .whenComplete(() {
          _settling.remove(pubkey);
          notifyListeners();
        });
    notifyListeners();
    return settled;
  }

  /// Each step is kept, so one that fails is where the next time starts.
  Future<void> _advance(
    PushRegistration registration,
    NostrSigner signer,
  ) async {
    do {
      String? left;
      if (registration.callback == null) {
        left = await _matchServer(registration);
      }
      if (registration.endpoint == null) await _getEndpoint(registration);
      // last, or the distributor would be forgotten with its only instance
      if (left != null) await device.unregister(left);
      if (registration.callback == null) await _getCallback(registration);
      await _subscribe(registration, signer);
      // another endpoint may have come meanwhile
    } while (registration.callback == null);
    await connection?.remove(registration.pubkey);
  }

  /// An endpoint is tied to the key of the push server. When that one changed,
  /// [registration] takes another instance, and the one it leaves is given.
  Future<String?> _matchServer(PushRegistration registration) async {
    final String vapid;
    try {
      vapid = await server.vapidKey();
    } on http.ClientException catch (e) {
      throw PushException(PushProblem.serverFailed, e.message);
    }
    if (vapid == registration.vapid) return null;
    final left = registration.vapid.isEmpty ? null : registration.instance;
    registration
      ..vapid = vapid
      ..endpoint = null;
    if (left != null) registration.instance = _randomName();
    await _save(registration);
    return left;
  }

  Future<void> _getEndpoint(PushRegistration registration) async {
    final given = _endpoints[registration.instance] = Completer<void>();
    await device.register(registration.instance, vapid: registration.vapid);
    await given.future.timeout(
      patience,
      onTimeout: () => throw const PushException(PushProblem.distributorFailed),
    );
  }

  Future<void> _getCallback(PushRegistration registration) async {
    final came = _callbacks[registration.instance] = Completer<void>();
    final endpoint = registration.endpoint!;
    final String? given;
    try {
      given = await server.subscribe(endpoint);
    } on http.ClientException catch (e) {
      throw PushException(PushProblem.serverFailed, e.message);
    }
    if (given != null && server.gave(given)) {
      _callbacks.remove(registration.instance);
      if (registration.endpoint != endpoint) return;
      registration.callback = given;
      await _save(registration);
      return;
    }
    await came.future.timeout(
      patience,
      onTimeout: () => throw const PushException(PushProblem.nothingCame),
    );
  }

  /// Gives the callback to each message relay that calls push servers.
  Future<void> _subscribe(
    PushRegistration registration,
    NostrSigner signer,
  ) async {
    final before = registration.subscription;
    final list = await _messageRelaysOf(registration.pubkey);
    final wanted = await _pushRelaysOf(list, before: before);
    final stands =
        before != null &&
        registration.holds(before) &&
        setEquals(_relaysIn(before), wanted) &&
        _filterIn(before) == _filterFor(registration.pubkey) &&
        (expirationOf(before) ?? 0) > _now() + _renewedBefore.inSeconds;
    if (stands && registration.relays.containsAll(wanted)) return;

    var refusals = const <String>[];
    if (stands) refusals = await _give(registration, list, wanted, signer);
    // a relay may not take back one it deleted
    if (!stands || registration.relays.isEmpty && refusals.isNotEmpty) {
      if (registration.callback == null) return;
      registration
        ..subscription = await _sign(registration, wanted, signer)
        ..relays = {};
      await _save(registration);
      refusals = await _give(registration, list, wanted, signer);
    }
    // not again before tomorrow, unless no relay said anything
    if (registration.relays.isNotEmpty || refusals.isNotEmpty) {
      registration.checkedAt = _now();
      await _save(registration);
    }
    if (registration.relays.isEmpty) {
      throw PushException(
        refusals.isEmpty ? PushProblem.relaysSilent : PushProblem.relaysRefused,
        refusals.join(', '),
      );
    }
  }

  String _filterFor(String pubkey) => jsonEncode(
    Filter(
      kinds: [
        GiftWrap.kGiftWrapEventKind,
        if (device.ringsFor(pubkey)) kCallWrapKind,
      ],
      pTags: [pubkey],
    ).toJson(),
  );

  static String? _filterIn(Nip01Event subscription) => [
    for (final tag in subscription.tags)
      if (tag case ['filter', final filter, ...]) filter,
  ].firstOrNull;

  Future<Nip01Event> _sign(
    PushRegistration registration,
    Set<RelayUrl> relays,
    NostrSigner signer,
  ) async {
    final now = _now();
    final pubkey = registration.pubkey;
    try {
      return await signer.sign(
        Nip01Event(
          pubkey: pubkey,
          kind: kPushSubscriptionKind,
          tags: [
            ['d', registration.d],
            for (final relay in relays) ['relay', relay],
            ['filter', _filterFor(pubkey)],
            ['include_event'],
            ['ignore_self'],
            ['callback', registration.callback!],
            ['expiration', '${now + _lifetime.inSeconds}'],
          ],
          content: '',
          // a relay keeps the newer of two versions
          createdAt: max(now, (registration.subscription?.createdAt ?? 0) + 1),
        ),
      );
    } on SignerRequestException catch (e) {
      throw PushException(PushProblem.notSigned, '$e');
    }
  }

  /// Sends the subscription to those of [wanted] that lack it. What those that
  /// refuse it said is given.
  Future<List<String>> _give(
    PushRegistration registration,
    Nip01Event list,
    Set<RelayUrl> wanted,
    NostrSigner signer,
  ) async {
    final refusals = <String>[];
    Future<void> giveTo(RelayUrl relay) async {
      Future<RelayPublishOutcome?> send(Nip01Event event) async =>
          (await publishes
              .publish(
                event,
                relays: [relay],
                auth: AuthPolicy.allow(signer),
                timeout: _timeout,
              )
              .done)[relay];

      // a relay that just failed would not be tried otherwise
      await relayManager.connectRelay(relay);
      // it may listen only to who has a list there (docs/services.md)
      await send(list);
      final outcome = await send(registration.subscription!);
      switch (outcome?.status) {
        case RelayPublishStatus.accepted:
          registration.relays = {...registration.relays, relay};
        case RelayPublishStatus.refused:
          refusals.add('$relay: ${outcome?.message}');
        default:
      }
    }

    await Future.wait(wanted.difference(registration.relays).map(giveTo));
    return refusals;
  }

  /// The relays of [registration] that still have it, or do not say.
  Future<Set<RelayUrl>> _holding(
    PushRegistration registration,
    NostrSigner signer,
  ) async {
    Future<bool> lacksIt(RelayUrl relay) async {
      final req = reqs.req(
        relays: {
          relay: [
            Filter(
              kinds: [kPushSubscriptionKind],
              authors: [registration.pubkey],
              dTags: [registration.d],
            ),
          ],
        },
        auth: AuthPolicy.allow(signer),
        timeout: _timeout,
      );
      await for (final received in req.events) {
        if (received.event.id == registration.subscription?.id) return false;
      }
      return (await req.done)[relay]?.status == RelayRequestStatus.eose;
    }

    final relays = registration.relays.toList();
    final lacking = await Future.wait(relays.map(lacksIt));
    return {
      for (final (index, relay) in relays.indexed)
        if (!lacking[index]) relay,
    };
  }

  /// The kind 10050 of [pubkey].
  Future<Nip01Event> _messageRelaysOf(String pubkey) async =>
      switch (await dmRelays.lookup(pubkey)) {
        EventFound(:final event) => event,
        EventNotFound() => throw const PushException(PushProblem.noRelay),
        EventUnavailable(:final reason) => throw PushException(
          PushProblem.relaysSilent,
          reason,
        ),
      };

  /// Those of [list] that call push servers. One that does not answer counts
  /// when the subscription [before] names it.
  Future<Set<RelayUrl>> _pushRelaysOf(
    Nip01Event list, {
    Nip01Event? before,
  }) async {
    final relays = dmRelaysOf(list);
    final answers = await Future.wait(relays.map(_callsPushServers));
    final named = before == null ? const <RelayUrl>{} : _relaysIn(before);
    final found = {
      for (final (index, relay) in relays.indexed)
        if (answers[index] ?? named.contains(relay)) relay,
    };
    if (found.isNotEmpty) return found;
    throw PushException(
      answers.contains(null) ? PushProblem.relaysSilent : PushProblem.noRelay,
    );
  }

  /// The message relays [pubkey] names, none without a list of them.
  Future<List<RelayUrl>> messageRelaysOf(String pubkey) async =>
      switch (await dmRelays.lookup(pubkey)) {
        EventFound(:final event) => dmRelaysOf(event),
        EventNotFound() => const [],
        EventUnavailable(:final reason) => throw PushException(
          PushProblem.relaysSilent,
          reason,
        ),
      };

  /// Whether [relay], among the message relays, would wake this device.
  Future<bool> canWake(RelayUrl relay) async =>
      await _callsPushServers(relay) ?? false;

  /// Null when [relay] does not say (NIP-11).
  Future<bool?> _callsPushServers(RelayUrl relay) async {
    try {
      final response = await client
          .get(
            Uri.parse(relay.replaceFirst('ws', 'http')),
            headers: {'Accept': 'application/nostr+json'},
          )
          .timeout(_timeout);
      if (response.statusCode ~/ 100 == 5) return null;
      return switch (jsonDecode(response.body)) {
        {'supported_nips': final List nips} => nips.contains('9a'),
        _ => false,
      };
    } on FormatException {
      return false;
    } on Exception {
      return null;
    }
  }

  static Set<RelayUrl> _relaysIn(Nip01Event subscription) => {
    for (final relay in subscription.getTags('relay'))
      ?RelayUrl.tryParse(relay),
  };

  Future<void> _save(PushRegistration registration) async {
    final pubkey = registration.pubkey;
    // it may have been turned off meanwhile
    if (!identical(_registrations[pubkey], registration)) return;
    await store.write(Tables.push, {pubkey: registration.encode()});
  }

  String _randomName() =>
      hexOf([for (var i = 0; i < 16; i++) _random.nextInt(256)]);

  static int _now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;
}
