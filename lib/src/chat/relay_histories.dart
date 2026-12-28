import 'dart:async';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip59/dostr_nip59.dart';

import '../data_keys/data_events.dart';
import 'chat_store.dart';
import 'relay_history.dart';
import 'relay_silences.dart';
import 'relay_watch.dart';

/// What the relays hold for the user: the gift wraps of the identity where it
/// receives them, and what each data key keeps on the data relays. It tells
/// which relays serve it, which refuse, and when they gave all they have.
class RelayHistories {
  final RelayManager relayManager;
  final RelayReqs reqs;
  final ChatStore store;
  final NostrSigner identity;
  final RelaySilences silences;

  /// Where the gift wraps of the identity are read.
  final List<RelayUrl> Function() wrapRelays;

  /// Those of them where others send the identity its messages.
  final List<RelayUrl> Function() messageRelays;
  final List<RelayUrl> Function() dataRelays;

  /// The data keys whose events are read, when [signerOf] reaches them.
  final Iterable<String> Function() dataPubkeys;
  final NostrSigner? Function(String dataPubkey) signerOf;

  /// Whether other devices reach a relay too, see [_onTried].
  final bool Function(RelayUrl relay) isPublic;

  /// See [RelayHistory.onEvent].
  final Future<void> Function(Nip01Event event) onEvent;

  /// The relays of the identity gave the gift wraps they hold.
  final void Function() onMessagesRead;

  /// The data relays gave what they hold, for the first time since
  /// [subscribe] when [isFirst].
  final void Function({required bool isFirst}) onDataRead;
  final void Function() onChanged;

  /// Has the session wait for what is on its way to the store.
  final Future<void> Function(Future<void> write) writing;
  final bool Function() isClosing;

  final _histories = <RelayHistory>[];

  /// What a relay said when it ended the subscription of a data key.
  final _unread = <RelayUrl, String>{};

  /// What a relay said when it ended the subscription of the identity.
  final _unreadMessages = <RelayUrl, String>{};

  /// The relays that gave the identity the messages they have.
  final _serving = <RelayUrl>{};

  /// Whether the data relays gave what they hold: the copies other devices
  /// made of what the identity opened.
  var _dataRead = false;

  /// Completes once they did.
  var _dataReading = Completer<void>();

  /// The data keys whose relays did not give it yet.
  final _dataUnread = <String>{};

  RelayHistories({
    required this.relayManager,
    required this.reqs,
    required this.store,
    required this.identity,
    required this.silences,
    required this.wrapRelays,
    required this.messageRelays,
    required this.dataRelays,
    required this.dataPubkeys,
    required this.signerOf,
    required this.isPublic,
    required this.onEvent,
    required this.onMessagesRead,
    required this.onDataRead,
    required this.onChanged,
    required this.writing,
    required this.isClosing,
  });

  /// False until [subscribe] found a relay to read.
  bool get isOpen => _histories.isNotEmpty;

  bool get isDataRead => _dataRead;

  /// Completes once the data relays gave what they hold.
  Future<void> get dataRead => _dataReading.future;

  /// Whether [relay] gave the identity the messages it has.
  bool serves(RelayUrl relay) => _serving.contains(relay);

  /// What [relay] said when it ended the subscription of the identity.
  String? messageRefusalOf(RelayUrl relay) => _unreadMessages[relay];

  /// What [relay] said when it ended the subscription of a data key.
  String? dataRefusalOf(RelayUrl relay) => _unread[relay];

  /// Reads the relays as they are now, from where each one was left.
  void subscribe() {
    for (final history in _histories) {
      unawaited(history.close());
    }
    _histories.clear();
    _unread.clear();
    _unreadMessages.clear();
    _serving.clear();
    _dataUnread.clear();
    _dataRead = false;
    if (_dataReading.isCompleted) _dataReading = Completer();
    if (isClosing()) return;

    final me = identity.publicKey;
    final wrapRelays = this.wrapRelays();
    if (wrapRelays.isNotEmpty) {
      _listen(
        lane: me,
        relays: wrapRelays,
        filter: Filter(kinds: [GiftWrap.kGiftWrapEventKind], pTags: [me]),
        auth: AuthPolicy.allow(identity),
        onOutcomes: _onMessageOutcomes,
        onRead: onMessagesRead,
      );
    }
    final dataRelays = this.dataRelays();
    if (dataRelays.isEmpty) return;
    for (final pubkey in dataPubkeys()) {
      final signer = signerOf(pubkey);
      if (signer == null) continue;
      _dataUnread.add(pubkey);
      _listen(
        lane: pubkey,
        relays: dataRelays,
        filter: Filter(
          kinds: [kDataRecordKind, kDataStateKind],
          authors: [pubkey],
        ),
        auth: AuthPolicy.allow(signer),
        onOutcomes: _onDataOutcomes,
        onRead: () => _onDataRead(pubkey),
      );
    }
  }

  void _listen({
    required String lane,
    required List<RelayUrl> relays,
    required Filter filter,
    required AuthPolicy auth,
    required void Function(RelayOutcomes outcomes) onOutcomes,
    void Function()? onRead,
  }) => _histories.add(
    RelayHistory(
      relayManager: relayManager,
      reqs: reqs,
      store: store,
      lane: lane,
      relays: relays,
      filter: filter,
      auth: auth,
      onEvent: onEvent,
      onOutcomes: onOutcomes,
      onTried: _onTried,
      onRead: onRead,
    )..open(),
  );

  void _onDataRead(String pubkey) {
    final isFirst = _dataUnread.remove(pubkey);
    if (_dataUnread.isNotEmpty) return;
    if (isFirst) {
      _dataRead = true;
      if (!_dataReading.isCompleted) _dataReading.complete();
    }
    onDataRead(isFirst: isFirst);
  }

  void _onDataOutcomes(RelayOutcomes outcomes) {
    for (final MapEntry(key: relay, value: outcome) in outcomes.entries) {
      if (outcome.status != RelayRequestStatus.closed) continue;
      _unread[relay] = outcome.message ?? '';
      onChanged();
    }
  }

  void _onMessageOutcomes(RelayOutcomes outcomes) {
    final messageRelays = this.messageRelays();
    for (final MapEntry(key: relay, value: outcome) in outcomes.entries) {
      if (!messageRelays.contains(relay)) continue;
      switch (outcome.status) {
        case RelayRequestStatus.eose:
          if (_serving.add(relay)) onChanged();
        case RelayRequestStatus.closed:
          _serving.remove(relay);
          _unreadMessages[relay] = outcome.message ?? '';
          onChanged();
        default:
          break;
      }
    }
  }

  /// A relay of a private network is not gone: it may answer another device
  /// of the user. Nor does it tell that this one is online.
  void _onTried(RelayUrl relay, bool answers) {
    if (!isPublic(relay)) return;
    if (answers) {
      unawaited(writing(silences.noteAnswer(relay)));
      return;
    }
    final isOnline = relayManager.connectivities.values.any(
      (other) =>
          other.isConnected &&
          other.key.url != relay &&
          isPublic(other.key.url),
    );
    if (isOnline) unawaited(writing(silences.noteFailure(relay)));
  }

  /// Tries again now the relays that are out of reach.
  void retryNow() {
    for (final history in _histories) {
      history.retryNow();
    }
  }

  Future<void> close() async {
    await Future.wait(_histories.map((history) => history.close()));
    _histories.clear();
  }
}
