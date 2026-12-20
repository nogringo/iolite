import 'dart:async';

import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_nip05/dostr_nip05.dart';
import 'package:dostr_nip46/dostr_nip46.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'chat/chat_service.dart';
import 'chat/chat_store.dart';
import 'config.dart';
import 'data_keys/data_key_list.dart';
import 'data_keys/data_signers.dart';
import 'event_cache.dart';
import 'identity_creation.dart';
import 'language.dart';
import 'links.dart';
import 'message_relay_checks.dart';
import 'platform.dart';
import 'private_relays.dart';
import 'profile_editor.dart';
import 'profiles.dart';
import 'relay_list_editor.dart';
import 'self_list.dart';
import 'signers/saved_identities.dart';
import 'signers/signer_codec.dart';
import 'storage/local_decryption_cache.dart';
import 'storage/local_publish_queue_store.dart';
import 'storage/local_store.dart';
import 'storage/open_local_store.dart';
import 'vanish.dart';

const clientMetadata = Nip46ClientMetadata(name: appName);

/// What lives as long as the app: relays, the publish queue, the identities
/// this device keeps and the session of the one that is logged in.
class Services {
  final RelayManager relayManager;
  final RelayReqs reqs;
  final RelayPublishes publishes;
  final LocalSignerFactory signerFactory;
  final Nip65Fetcher nip65;
  final DmRelaysFetcher dmRelays;
  final BlossomServersFetcher blossomServers;
  final Blossom blossom;
  final Profiles profiles;
  final Nip05Resolver nip05;
  final Bunkers bunkers;
  final FlutterSecureStorage secureStorage;
  final PublishQueue queue;
  final GiftWrap giftWrap;
  final Language language;

  /// The relay lists found since the app started.
  final MemoryEventCache lists;

  final _bunkerAuthUrls = StreamController<String>.broadcast();

  final links = NostrLinks();

  /// The session of the logged identity, null when logged out.
  final session = ValueNotifier<Session?>(null);

  late final _saved = SavedIdentities(storage: secureStorage, codec: codec);
  Future<void> _sessionChange = Future.value();

  /// The identities this device keeps, in the order they were added.
  List<String> get identities => _saved.pubkeys;

  Services._({
    required this.relayManager,
    required this.reqs,
    required this.publishes,
    required this.signerFactory,
    required this.nip65,
    required this.dmRelays,
    required this.blossomServers,
    required this.blossom,
    required this.profiles,
    required this.nip05,
    required this.bunkers,
    required this.secureStorage,
    required this.queue,
    required this.giftWrap,
    required this.language,
    required this.lists,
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
    // With both, a list this device published is read from the cache at
    // once, and never replaced by an older one a relay still gives.
    final cache = MemoryEventCache();
    final checks = MemoryLookupCheckStore();
    final nip65 = Nip65Fetcher(reqs: reqs, cache: cache, checks: checks);
    final dmRelays = DmRelaysFetcher(
      reqs: reqs,
      nip65Fetcher: nip65,
      cache: cache,
      checks: checks,
    );
    final blossomServers = BlossomServersFetcher(
      reqs: reqs,
      nip65Fetcher: nip65,
    );
    // Its own keychain service, or it would share its entries with every app
    // that uses the default one. The data protection keychain needs an
    // entitlement ad-hoc signing can't grant.
    const secureStorage = FlutterSecureStorage(
      mOptions: MacOsOptions(
        accountName: 'com.nogringo.iolite',
        usesDataProtectionKeychain: false,
      ),
    );

    final language = await Language.load(
      await openLocalStore('iolite_settings'),
    );

    late final Services services;
    final queue = PublishQueue.withDostr(
      relayManager,
      store: LocalPublishQueueStore(await openLocalStore('iolite_queue')),
      relayListFn: fetcherUrlListFn(
        nip65: nip65,
        dmRelays: dmRelays,
        blossomServers: blossomServers,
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
      blossomServers: blossomServers,
      blossom: Blossom(
        getUserServerList: (pubkey) async {
          final lookup = await blossomServers.lookup(pubkey);
          return lookup is EventFound ? blossomServersOf(lookup.event) : null;
        },
      ),
      profiles: Profiles(MetadataFetcher(reqs: reqs, nip65Fetcher: nip65)),
      nip05: Nip05Resolver(),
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
      language: language,
      lists: cache,
    );
    await services._restore();
    AppLifecycleListener(onResume: services.wake);
    services.links.listen();
    return services;
  }

  /// The app is in front again: the system may have cut its sockets, and the
  /// network may be back.
  void wake() {
    unawaited(relayManager.reconnectClosedConnections());
    unawaited(queue.retryNow());
    session.value?.wake();
  }

  Future<void> _restore() async {
    final signer = await _saved.restore();
    if (signer != null) unawaited(_show(signer));
  }

  /// Logs [signer] in as the identity, next to the ones this device already
  /// keeps, and keeps it for the next launch, along with [dataKeys].
  Future<void> login(
    NostrSigner signer, {
    List<NostrSigner> dataKeys = const [],
  }) async {
    await _saved.add(signer);
    await _show(signer, dataKeys: dataKeys);
  }

  /// Moves to another identity this device keeps. The one before stays
  /// logged in.
  Future<void> switchTo(String pubkey) async {
    if (pubkey == session.value?.pubkey) return;
    final signer = await _saved.select(pubkey);
    if (signer != null) await _show(signer);
  }

  /// Makes an identity and a data key, two keys with nothing in common, and
  /// logs the identity in. Waits for no relay: the queue publishes the lists.
  Future<void> createIdentity() async {
    final signer = signerFactory.createWithNewKeyPair();
    final lists = await newIdentityLists(
      signer: signer,
      relays: fallbackRelays.map(RelayUrl.parse).toList(),
      indexers: defaultIndexerRelays,
    );
    await _saved.add(signer);
    for (final (:event, :relays) in lists) {
      // the fetchers of both lists share it
      await nip65.cache?.save(event);
      await queue.publish(
        event,
        relaySet: UrlSet.explicit(relays),
        account: signer.publicKey,
      );
    }
    await _show(
      signer,
      dataKeys: [signerFactory.createWithNewKeyPair()],
      isNew: true,
    );
  }

  /// Forgets the logged identity on this device, tells a bunker that the
  /// session ends, and moves to another identity when one is kept. The data
  /// keys of the identity and its local data stay, for its next login.
  Future<void> logout() async {
    final current = session.value;
    if (current == null) return;
    await _show(await _saved.remove(current.pubkey), endBunkerSession: true);
  }

  /// Logs out, and deletes all this device keeps of the logged identity: its
  /// data keys, its messages, and what still waits to be sent.
  Future<void> eraseAccount() async {
    final current = session.value;
    if (current == null) return;
    await _show(
      await _saved.remove(current.pubkey),
      endBunkerSession: true,
      erases: true,
    );
  }

  /// Shows the session of [signer] at once, and opens it when the one before
  /// is closed, and erased with [erases]. Sessions change one after the other,
  /// so two never hold the same local database.
  Future<void> _show(
    NostrSigner? signer, {
    List<NostrSigner> dataKeys = const [],
    bool isNew = false,
    bool endBunkerSession = false,
    bool erases = false,
  }) {
    final previous = session.value;
    final next = session.value = signer == null ? null : Session(this, signer);
    final before = _sessionChange;
    return _sessionChange = () async {
      // a change that failed must not hold back the next ones
      try {
        await before;
      } catch (_) {}
      final left = [?previous?.account];
      try {
        left.addAll(await previous?.close(erases: erases) ?? const []);
      } finally {
        await next?.open(dataKeys: dataKeys, isNew: isNew);
        for (final signer in left) {
          if (endBunkerSession && signer is Nip46Signer) await signer.logout();
          await signer.dispose();
        }
      }
    }();
  }

  /// An event may authenticate as the key that signed it. A gift wrap has a
  /// random one and stays anonymous, so the relay of its recipient does not
  /// learn who wrote to them.
  AuthPolicy? _authPolicyOf(Nip01Event event) {
    final current = session.value;
    if (current == null) return null;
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

  /// The identity has a data key, and no private relays to keep its data.
  needsDataRelays,

  /// No relay answered, or the identity did not decrypt its list.
  unknown,
  ready,
}

/// One logged identity: its local database, its data keys and its chat.
class Session extends ChangeNotifier {
  final Services services;
  final String pubkey;

  static const _backupDueKey = 'backup_due';

  /// The signer the user logged in with.
  final NostrSigner account;

  SessionStatus status = SessionStatus.loading;

  /// Why the status is [SessionStatus.unknown].
  SelfListUnknown<DataKeyList>? problem;

  /// Why the private relays of the identity are not known, null when they are
  /// or while they are looked up. What the data keys sign waits on this
  /// device.
  SelfListUnknown<PrivateRelays>? relaysProblem;

  LocalStore? _store;

  /// [account] with what it decrypted kept on this device.
  NostrSigner? identity;
  DataSigners? dataSigners;
  SelfList<DataKeyList>? _lists;
  SelfList<PrivateRelays>? _privateRelaysList;
  ChatService? chat;
  ProfileEditor? profile;
  RelayListEditor? relayList;
  late final messageRelayChecks = MessageRelayChecks(
    relayManager: services.relayManager,
    reqs: services.reqs,
    publishes: services.publishes,
    signerFactory: services.signerFactory,
    identity: pubkey,
    onSendToIdentity: (eventId) async => chat?.ignore(eventId),
  );
  DataKeyList _list = const DataKeyList();

  /// The private relays of the identity (NIP-37), null until they are known.
  PrivateRelays? _privateRelays;
  bool _closed = false;

  /// Whether iolite made the identity, and the user did not say yet that they
  /// saved its keys: this device may be the only place that has them.
  bool get backupDue => _backupDue;
  var _backupDue = false;

  /// Opens the local database of the identity.
  final Future<LocalStore> Function(String name) openStore;

  /// Deletes that database once closed.
  final Future<void> Function(String name) deleteStore;

  Session(
    this.services,
    this.account, {
    this.openStore = openLocalStore,
    this.deleteStore = deleteLocalStore,
  }) : pubkey = account.publicKey;

  String get _storeName => 'iolite_$pubkey';

  DataKeyList get list => _list;

  /// Keeps [dataKeys] on this device. With [isNew], the identity has no list
  /// yet: they become its data keys, on the recommended relays.
  Future<void> open({
    List<NostrSigner> dataKeys = const [],
    bool isNew = false,
  }) async {
    final store = _store = await openStore(_storeName);
    final cache = LocalDecryptionCache(store);
    final identity = this.identity = CachedNostrSigner(account, cache: cache);
    final metadata = MetadataFetcher(
      reqs: services.reqs,
      nip65Fetcher: services.nip65,
      maxAge: Duration.zero,
    );
    profile = ProfileEditor(
      identity: identity,
      fetcher: metadata,
      queue: services.queue,
      blossom: services.blossom,
      blossomServers: services.blossomServers,
      profiles: services.profiles,
    );
    final signers = dataSigners = DataSigners(
      storage: services.secureStorage,
      identityPubkey: pubkey,
      codec: services.codec,
      cache: cache,
    );
    await signers.restore();
    for (final key in dataKeys) {
      await signers.add(key);
    }
    final lists = _lists = SelfList(
      store: store,
      table: Tables.dataKeyList,
      identity: identity,
      queue: services.queue,
      fetcher: SelfList.fetcherOf(
        kDataKeyListKind,
        reqs: services.reqs,
        nip65Fetcher: services.nip65,
      ),
      parse: DataKeyList.fromJsonString,
      write: (list) => list.toJsonString(),
    );
    final privateRelays = _privateRelaysList = SelfList(
      store: store,
      table: Tables.privateRelays,
      identity: identity,
      queue: services.queue,
      fetcher: SelfList.fetcherOf(
        kPrivateRelaysKind,
        reqs: services.reqs,
        nip65Fetcher: services.nip65,
      ),
      parse: PrivateRelays.fromJsonString,
      write: (list) => list.toJsonString(),
    );
    relayList = RelayListEditor(
      identity: identity,
      fetcher: Nip65Fetcher(
        reqs: services.reqs,
        cache: services.nip65.cache,
        maxAge: Duration.zero,
      ),
      queue: services.queue,
      hosted: [
        metadata,
        services.dmRelays,
        services.blossomServers,
        lists.fetcher,
        privateRelays.fetcher,
      ],
    );

    if (isNew) {
      await store.write(Tables.dataKeyList, {_backupDueKey: ''});
      await privateRelays.publish(
        PrivateRelays(recommendedDataRelays.map(RelayUrl.parse).toList()),
      );
      await lists.publish(
        DataKeyList(
          keys: [
            for (final key in dataKeys)
              DataKey(pubkey: key.publicKey, scope: kDmScope),
          ],
        ),
      );
    }
    _backupDue = await store.read(Tables.dataKeyList, _backupDueKey) != null;
    _privateRelays = await privateRelays.cached();
    final cached = await lists.cached();
    if (cached != null) await _apply(cached);
    unawaited(refresh());
  }

  /// The user has their own copy of the keys.
  Future<void> backupSaved() async {
    if (!_backupDue) return;
    _backupDue = false;
    notifyListeners();
    await _store!.delete(Tables.dataKeyList, [_backupDueKey]);
  }

  /// Tries again what the relays did not answer. Nothing that would ask the
  /// signer once more.
  void wake() {
    chat?.reconnect();
    if ((problem ?? relaysProblem)?.problem == SelfListProblem.relaysNotRead) {
      unawaited(refresh());
    }
  }

  /// Reads the data keys and the private relays again from the relays.
  Future<void> refresh() async {
    final lists = _lists;
    if (lists == null || _closed) return;
    if (status != SessionStatus.ready) _set(SessionStatus.loading);
    final state = await lists.refresh();
    if (_closed) return;
    switch (state) {
      case SelfListFound(:final list):
        await _apply(list);
      case SelfListMissing():
        _set(SessionStatus.needsDataKey);
      case SelfListUnknown():
        _set(SessionStatus.unknown, problem: state);
    }
    // after the list, for a signer that asks the user
    await refreshDataRelays();
  }

  Future<void> refreshDataRelays() async {
    final state = await _privateRelaysList!.refresh();
    if (_closed) return;
    relaysProblem = null;
    switch (state) {
      case SelfListFound(:final list):
        _privateRelays = list;
      case SelfListMissing():
        _privateRelays = const PrivateRelays([]);
      case SelfListUnknown():
        relaysProblem = state;
    }
    _useDataRelays();
  }

  /// Announces [relays] as the private relays of the identity, and moves the
  /// data there. One identity encryption and one signature.
  ///
  /// Throws a [RelayListNotReadException] when what the list says is unknown:
  /// rewriting it then would erase it.
  Future<void> setDataRelays(List<RelayUrl> relays) async {
    await refreshDataRelays();
    final current = _privateRelays;
    if (current == null) {
      throw RelayListNotReadException(relaysProblem?.detail ?? '');
    }
    final next = current.withRelays(relays);
    await _privateRelaysList!.publish(next);
    _privateRelays = next;
    _useDataRelays();
  }

  void _useDataRelays() {
    final current = chat;
    if (current == null || _closed) return;
    current.setDataRelays(_privateRelays?.relays ?? const []);
    _set(_statusWithKeys);
  }

  /// The status once the identity has a data key. Nothing waits for private
  /// relays that could not be read.
  SessionStatus get _statusWithKeys => switch (_privateRelays) {
    PrivateRelays(relays: []) => SessionStatus.needsDataRelays,
    null when relaysProblem == null => SessionStatus.loading,
    _ => SessionStatus.ready,
  };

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
        relayManager: services.relayManager,
        reqs: services.reqs,
        publishes: services.publishes,
        signerFactory: services.signerFactory,
        queue: services.queue,
        dmRelaysFetcher: services.dmRelays,
        blossom: services.blossom,
        blossomServers: services.blossomServers,
        followsFetcher: OutboxFetcher(
          reqs: services.reqs,
          kind: kFollowListKind,
          nip65Fetcher: services.nip65,
        ),
        store: ChatStore(_store!),
        list: list,
        dataRelays: _privateRelays?.relays ?? const [],
      );
      unawaited(started.start());
    }
    _set(_statusWithKeys);
  }

  /// Announces a new active `dm` key in the list and keeps its signer here.
  /// One identity encryption and one signature.
  Future<void> addDataKey(NostrSigner signer, {BunkerPointer? bunker}) async {
    await dataSigners!.add(signer);
    await _publish(
      _list.withKey(
        DataKey(pubkey: signer.publicKey, scope: kDmScope),
        bunker: bunker,
      ),
    );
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

    final relays = service.dataRelays;
    if (relays.isNotEmpty) {
      final (:event, signer: _, relays: _) = await signVanishRequest(
        oldSigner,
        relays,
      );
      await services.queue.publish(
        event,
        relaySet: UrlSet.explicit(relays),
        account: pubkey,
      );
    }
    await _publish(_list.withoutKey(oldPubkey, kDmScope));
    await dataSigners!.remove(oldPubkey);
  }

  /// The requests to vanish (NIP-62) of the identity, first, and of the data
  /// keys of this device. Each key has its own: one that named two keys would
  /// tell the relays that they go together.
  Future<List<VanishRequest>> signVanishRequests() async {
    final (nip65, dmRelays) = await (
      services.nip65.lookup(pubkey),
      services.dmRelays.lookup(pubkey),
    ).wait;
    final dataRelays = _privateRelays?.relays ?? const <RelayUrl>[];
    return [
      await signVanishRequest(
        account,
        {
          if (nip65 is EventFound) ...allRelaysOf(nip65.event),
          if (dmRelays is EventFound) ...dmRelaysOf(dmRelays.event),
          ...defaultIndexerRelays,
          ...fallbackRelays.map(RelayUrl.parse),
        }.toList(),
        everywhere: true,
      ),
      if (dataRelays.isNotEmpty)
        for (final signer in [...?dataSigners?.all])
          await signVanishRequest(signer, dataRelays),
    ];
  }

  /// Sends [requests]. How many relays accepted the one of the identity: when
  /// none did, the data keys ask nothing and the account goes on.
  Future<int> vanish(List<VanishRequest> requests) async {
    Future<int> send(VanishRequest request) => sendVanishRequest(
      request,
      relayManager: services.relayManager,
      publishes: services.publishes,
      queue: services.queue,
    );

    // what a data key signs after its request would stay on the relays
    chat?.setDataRelays(const []);
    final accepted = await send(requests.first);
    if (accepted == 0) {
      _useDataRelays();
      return 0;
    }
    await chat?.scheduled.withdrawAll();
    await Future.wait(requests.skip(1).map(send));
    services.lists.forget(pubkey);
    return accepted;
  }

  Future<void> _publish(DataKeyList list) async {
    await _lists!.publish(list);
    await _apply(list);
  }

  void _set(SessionStatus next, {SelfListUnknown<DataKeyList>? problem}) {
    if (_closed) return;
    status = next;
    this.problem = problem;
    notifyListeners();
  }

  /// With [erases], also deletes all this device keeps of the identity. The
  /// signers of its data keys are then left for the caller to end.
  Future<List<NostrSigner>> close({bool erases = false}) async {
    _closed = true;
    await chat?.close();
    final left = erases ? dataSigners?.release() : null;
    await dataSigners?.dispose();
    await _store?.close();
    dispose();
    if (erases) {
      await services.secureStorage.delete(key: DataSigners.keyOf(pubkey));
      await services.queue.clearLocalAccountData(account: pubkey);
      await deleteStore(_storeName);
    }
    return left ?? const [];
  }
}
