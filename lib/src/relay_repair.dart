import 'dart:math';

import 'package:dostr_core/dostr_core.dart';

import 'chat/chat_service.dart';
import 'config.dart';
import 'message_relay_checks.dart';
import 'services.dart';
import 'signers/signer_codec.dart';

/// The relays to put in the place of one that refuses the user: the first
/// ones, then the others when too few are left without them.
typedef RelayOffer = ({List<String> recommended, List<String> others});

class NoRelayWorksException implements Exception {
  const NoRelayWorksException();

  @override
  String toString() => 'None of the relays to offer works';
}

/// Takes the relays that refuse the user, lose their data or are gone off their
/// lists and puts others in their place, for whoever does not know what a relay
/// is.
class RelayRepair {
  final Session session;
  final RelayOffer forMessages;
  final RelayOffer forData;

  /// Those taken off since iolite started: they would fail again.
  final _takenOff = <RelayUrl>{};

  /// With as many, a list needs none of the other relays of an offer, which
  /// hear nothing from this device until then.
  static const _enough = 2;

  RelayRepair(
    this.session, {
    this.forMessages = (
      recommended: defaultMessageRelays,
      others: otherMessageRelays,
    ),
    this.forData = (
      recommended: recommendedDataRelays,
      others: otherDataRelays,
    ),
  });

  ChatService get _chat => session.chat!;

  /// Whether a data relay does its job. Otherwise the only copy of some
  /// messages may be on those that do not, and the user decides.
  bool get canRepairData => !_chat.dataRelays.every(
    {
      ..._chat.dataRelayRefusals.keys,
      ..._chat.forgetfulDataRelays,
      ..._chat.goneDataRelays,
    }.contains,
  );

  /// One identity signature, or none when it is enough to ask again.
  Future<void> repairMessages() async {
    final failing = {
      ..._refusingForGood(_chat.messageRelayRefusals, [session.account]),
      ..._chat.goneMessageRelays,
    };
    if (failing.isEmpty) return _chat.retryMessageRelays();
    await _chat.publishDmRelays(
      await _replace(
        failing,
        among: _chat.identityRelays,
        apartFrom: _chat.dataRelays,
        offer: forMessages,
        works: (relay) async =>
            (await session.messageRelayChecks.check(relay)).verdict ==
            MessageRelayVerdict.protects,
      ),
    );
  }

  /// One identity encryption and one signature, or none when it is enough to
  /// ask again.
  Future<void> repairData() async {
    final failing = {
      ..._refusingForGood(_chat.dataRelayRefusals, _chat.writableKeys),
      ..._chat.forgetfulDataRelays,
      ..._chat.goneDataRelays,
    };
    if (failing.isEmpty) return _chat.retryDataRelays();
    await session.setDataRelays(
      await _replace(
        failing,
        among: _chat.dataRelays,
        apartFrom: _chat.identityRelays,
        offer: forData,
        works: (relay) async =>
            (await session.services.relayManager.connectRelay(relay)).connected,
      ),
    );
  }

  /// Those of [refusals] that no new try would change. A relay that did not
  /// learn who asks may do its job: [signers] on another device may not have
  /// answered.
  static Set<RelayUrl> _refusingForGood(
    Map<RelayUrl, String> refusals,
    List<NostrSigner> signers,
  ) {
    final areHere = signers.every(
      (signer) => SignerCodec.privateKeyOf(signer) != null,
    );
    return {
      for (final MapEntry(key: relay, value: reason) in refusals.entries)
        if (!reason.startsWith('rate-limited:') &&
            !reason.startsWith('error:') &&
            (areHere ||
                reason.isNotEmpty && !reason.startsWith('auth-required')))
          relay,
    };
  }

  Future<List<RelayUrl>> _replace(
    Set<RelayUrl> failing, {
    required List<RelayUrl> among,
    required List<RelayUrl> apartFrom,
    required RelayOffer offer,
    required Future<bool> Function(RelayUrl relay) works,
  }) async {
    _takenOff.addAll(failing);
    final relays = [
      for (final relay in among)
        if (!failing.contains(relay)) relay,
    ];
    final excluded = {...among, ...apartFrom, ..._takenOff};
    Future<void> add(List<String> offered, {required int upTo}) async {
      for (final relay in offered.map(RelayUrl.parse)) {
        if (relays.length >= upTo) return;
        if (!excluded.contains(relay) && await works(relay)) relays.add(relay);
      }
    }

    await add(offer.recommended, upTo: among.length);
    await add(offer.others, upTo: min(among.length, _enough));
    if (relays.isEmpty) throw const NoRelayWorksException();
    return relays;
  }
}
