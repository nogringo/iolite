import 'dart:async';
import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_nip46/dostr_nip46.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'chat/chat_service.dart';
import 'chat/chat_store.dart';
import 'config.dart';
import 'data_keys/data_key_list.dart';
import 'data_keys/data_key_list_repository.dart';
import 'data_keys/data_signers.dart';
import 'identity_creation.dart';
import 'platform.dart';
import 'profiles.dart';
import 'signers/signer_codec.dart';
import 'storage/local_decryption_cache.dart';
import 'storage/local_publish_queue_store.dart';
import 'storage/local_store.dart';
import 'storage/open_local_store.dart';

const clientMetadata = Nip46ClientMetadata(name: appName);

/// What lives as long as the app: relays, the publish queue, and the session
/// of the identity that is logged in.
class Services {
  static const _identityKey = 'iolite_identity';

  final RelayManager relayManager;
  final RelayReqs reqs;
  final RelayPublishes publishes;
  final LocalSignerFactory signerFactory;
  final Nip65Fetcher nip65;
  final DmRelaysFetcher dmRelays;
  final Profiles profiles;
  final Bunkers bunkers;
  final FlutterSecureStorage secureStorage;
  final PublishQueue queue;
  final GiftWrap giftWrap;

  final _bunkerAuthUrls = StreamController<String>.broadcast();

  /// The session of the logged identity, null when logged out.
  final session = ValueNotifier<Session?>(null);

  Services._({
    required this.relayManager,
    required this.reqs,
    required this.publishes,
    required this.signerFactory,
    required this.nip65,
    required this.dmRelays,
    required this.profiles,
    required this.bunkers,
    required this.secureStorage,
    required this.queue,
    required this.giftWrap,
  });

  /// The https urls where a bunker asks the user to approve a request.
  Stream<String> get bunkerAuthUrls => _bunkerAuthUrls.stream;

  void addBunkerAuthUrl(String url) => _bunkerAuthUrls.add(url);

  late final codec = SignerCodec(
    relayReqs: reqs,
    relayPublishes: publishes,
    signerFactory: signerFactory,
    bunkerAuthCallback: addBunkerAuthUrl,
  );

  static Future<Services> create() async {
    final relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    final verifier = platformEventVerifier();
    final signerFactory = platformSignerFactory();
    final reqs = RelayReqs(relayManager: relayManager, eventVerifier: verifier);
    final publishes = RelayPublishes(relayManager: relayManager);
    final nip65 = Nip65Fetcher(reqs: reqs);
    final dmRelays = DmRelaysFetcher(reqs: reqs, nip65Fetcher: nip65);
    // Its own keychain service, or it would share its entries with every app
    // that uses the default one. The data protection keychain needs an
    // entitlement ad-hoc signing can't grant.
    const secureStorage = FlutterSecureStorage(
      mOptions: MacOsOptions(
        accountName: 'com.nogringo.iolite',
        usesDataProtectionKeychain: false,
      ),
    );

    late final Services services;
    final queue = PublishQueue.withDostr(
      relayManager,
      store: LocalPublishQueueStore(await openLocalStore('iolite_queue')),
      relayListFn: fetcherUrlListFn(
        nip65: nip65,
        dmRelays: dmRelays,
        blossomServers: BlossomServersFetcher(reqs: reqs, nip65Fetcher: nip65),
      ),
      authPolicyOf: (event, _) => services._authPolicyOf(event),
    )..start();

    services = Services._(
      relayManager: relayManager,
      reqs: reqs,
      publishes: publishes,
      signerFactory: signerFactory,
      nip65: nip65,
      dmRelays: dmRelays,
      profiles: Profiles(MetadataFetcher(reqs: reqs, nip65Fetcher: nip65)),
      bunkers: Bunkers(
        relayReqs: reqs,
        relayPublishes: publishes,
        signerFactory: signerFactory,
      ),
      secureStorage: secureStorage,
      queue: queue,
      giftWrap: GiftWrap(
        signer: () => services.session.value?.identity,
        eventVerifier: verifier,
        signerFactory: signerFactory,
      ),
    );
    await services._restore();
    return services;
  }

  Future<void> _restore() async {
    final saved = await secureStorage.read(key: _identityKey);
    if (saved == null) return;
    final signer = codec.decode(jsonDecode(saved));
    if (signer != null) _open(signer);
  }

  /// Logs [signer] in as the identity, and keeps it for the next launch.
  Future<void> login(NostrSigner signer) async {
    final saved = codec.encode(signer);
    if (saved == null) {
      throw ArgumentError('This kind of signer cannot be kept');
    }
    await logout();
    await secureStorage.write(key: _identityKey, value: jsonEncode(saved));
    _open(signer);
  }

  /// Creates an identity whose key iolite holds, announces it on [relays]
  /// and logs it in. Nothing is kept when no relay takes it, see
  /// [publishNewIdentity].
  Future<void> createIdentity({
    required String privateKey,
    required String name,
    required List<String> relays,
  }) async {
    final signer = signerFactory.create(privateKey);
    final List<PublishedEvent> published;
    try {
      published = await publishNewIdentity(
        signer: signer,
        name: name,
        relays: relays,
        publishes: publishes,
        indexers: defaultIndexerRelays,
      );
    } catch (_) {
      await signer.dispose();
      rethrow;
    }
    // for the relays that did not answer in time
    for (final (:event, :relays) in published) {
      await queue.publish(
        event,
        relaySet: UrlSet.explicit(relays),
        account: signer.publicKey,
      );
    }
    await login(signer);
  }

  /// Forgets the identity on this device, and tells a bunker that the
  /// session ends. The data keys of the identity and its local data stay,
  /// for its next login.
  Future<void> logout() async {
    final previous = session.value;
    if (previous == null) return;
    session.value = null;
    await secureStorage.delete(key: _identityKey);
    await previous.close();
    final signer = previous.account;
    if (signer is Nip46Signer) await signer.logout();
    await signer.dispose();
  }

  void _open(NostrSigner signer) {
    final opened = session.value = Session(this, signer);
    unawaited(opened.open());
  }

  /// A wrap for a data key and a deletion by one may authenticate as that
  /// key: it is the recipient. A wrap for someone else stays anonymous, so
  /// their relay does not learn who wrote to them.
  AuthPolicy? _authPolicyOf(Nip01Event event) {
    final current = session.value;
    if (current == null) return null;
    if (event.kind == GiftWrap.kGiftWrapEventKind) {
      final recipient = event.tags
          .where((tag) => tag.length > 1 && tag[0] == 'p')
          .map((tag) => tag[1])
          .firstOrNull;
      final signer = recipient == null
          ? null
          : current.dataSigners?.signerOf(recipient);
      return signer == null ? null : AuthPolicy.allow(signer);
    }
    final signer =
        current.dataSigners?.signerOf(event.pubkey) ??
        (event.pubkey == current.pubkey ? current.identity : null);
    return signer == null ? null : AuthPolicy.allow(signer);
  }
}

enum SessionStatus {
  loading,

  /// The identity has no data key of the `dm` scope yet.
  needsDataKey,

  /// No relay answered, or the identity did not decrypt its list.
  unknown,
  ready,
}

/// One logged identity: its local database, its data keys and its chat.
class Session extends ChangeNotifier {
  final Services services;
  final String pubkey;

  /// The signer the user logged in with.
  final NostrSigner account;

  SessionStatus status = SessionStatus.loading;
  String? problem;

  LocalStore? _store;

  /// [account] with what it decrypted kept on this device.
  NostrSigner? identity;
  DataSigners? dataSigners;
  DataKeyListRepository? _lists;
  ChatService? chat;
  DataKeyList _list = const DataKeyList();
  bool _closed = false;

  Session(this.services, this.account) : pubkey = account.publicKey;

  DataKeyList get list => _list;

  Future<void> open() async {
    final store = _store = await openLocalStore('iolite_$pubkey');
    final cache = LocalDecryptionCache(store);
    final identity = this.identity = CachedNostrSigner(account, cache: cache);
    final signers = dataSigners = DataSigners(
      storage: services.secureStorage,
      identityPubkey: pubkey,
      codec: services.codec,
      cache: cache,
    );
    await signers.restore();
    final lists = _lists = DataKeyListRepository(
      store: store,
      identity: identity,
      queue: services.queue,
      reqs: services.reqs,
      nip65Fetcher: services.nip65,
    );

    final cached = await lists.cached();
    if (cached != null) await _apply(cached);
    await refresh();
  }

  /// Reads the list again from the relays.
  Future<void> refresh() async {
    final lists = _lists;
    if (lists == null || _closed) return;
    if (status != SessionStatus.ready) _set(SessionStatus.loading);
    final state = await lists.refresh();
    if (_closed) return;
    switch (state) {
      case DataKeyListFound(:final list):
        await _apply(list);
      case DataKeyListMissing():
        _set(SessionStatus.needsDataKey);
      case DataKeyListUnknown(:final reason):
        _set(SessionStatus.unknown, problem: reason);
    }
  }

  Future<void> _apply(DataKeyList list) async {
    _list = list;
    if (list.keysOf(kDmScope).isEmpty) {
      _set(SessionStatus.needsDataKey);
      return;
    }
    final current = chat;
    if (current != null) {
      current.updateList(list);
    } else {
      final started = chat = ChatService(
        identity: identity!,
        dataSigners: dataSigners!,
        giftWrap: services.giftWrap,
        reqs: services.reqs,
        queue: services.queue,
        dmRelaysFetcher: services.dmRelays,
        store: ChatStore(_store!),
        list: list,
      );
      unawaited(started.start());
    }
    _set(SessionStatus.ready);
  }

  /// Announces a new active `dm` key in the list and keeps its signer here.
  /// One identity encryption and one signature.
  Future<void> addDataKey(NostrSigner signer, {BunkerPointer? bunker}) async {
    await dataSigners!.add(signer);
    var list = _list.withKey(
      DataKey(pubkey: signer.publicKey, scope: kDmScope),
      bunker: bunker,
    );
    if (list.relays.isEmpty) list = list.withRelays(await _defaultDataRelays());
    await _publish(list);
  }

  /// Keeps the signer of a key the list already names, without touching the
  /// list. Throws an [ArgumentError] for a key the list does not name.
  Future<void> reachDataKey(NostrSigner signer) async {
    if (!_list.keysOf(kDmScope).any((key) => key.pubkey == signer.publicKey)) {
      throw ArgumentError('This key is not in your data key list');
    }
    await dataSigners!.add(signer);
    await _apply(_list);
  }

  Future<void> setDataRelays(List<String> relays) =>
      _publish(_list.withRelays(relays));

  /// Moves the data of [oldPubkey] to [newSigner], then has the old key ask
  /// the data relays to forget it (NIP-62).
  ///
  /// Whoever held the old key keeps what they already downloaded.
  Future<void> rotate(
    String oldPubkey,
    NostrSigner newSigner, {
    BunkerPointer? bunker,
  }) async {
    final oldSigner = dataSigners!.signerOf(oldPubkey);
    if (oldSigner == null) {
      throw StateError('The key to retire is not reachable on this device');
    }
    final old = _list
        .keysOf(kDmScope)
        .firstWhere((key) => key.pubkey == oldPubkey);
    await dataSigners!.add(newSigner);
    await _publish(
      _list
          .withKey(old.retiring())
          .withKey(
            DataKey(pubkey: newSigner.publicKey, scope: kDmScope),
            bunker: bunker,
          ),
    );
    final service = chat!;
    await service.copyTo(dataSigners!.signerOf(newSigner.publicKey)!);

    final vanish = await oldSigner.sign(
      Nip01Event(
        pubkey: oldPubkey,
        kind: 62,
        tags: [
          for (final relay in service.dataRelays) ['relay', relay],
        ],
        content: '',
      ),
    );
    await services.queue.publish(
      vanish,
      relaySet: UrlSet.explicit(service.dataRelays),
      account: pubkey,
    );
    await _publish(_list.withoutKey(oldPubkey, kDmScope));
    await dataSigners!.remove(oldPubkey);
  }

  Future<void> _publish(DataKeyList list) async {
    await _lists!.publish(list);
    await _apply(list);
  }

  Future<List<String>> _defaultDataRelays() async {
    final lookup = await services.dmRelays.lookup(pubkey);
    final List<String> relays = lookup is EventFound
        ? dmRelaysOf(lookup.event)
        : const [];
    return relays.isEmpty ? fallbackRelays : relays;
  }

  void _set(SessionStatus next, {String? problem}) {
    if (_closed) return;
    status = next;
    this.problem = problem;
    notifyListeners();
  }

  Future<void> close() async {
    _closed = true;
    await chat?.close();
    await dataSigners?.dispose();
    await _store?.close();
    dispose();
  }
}
