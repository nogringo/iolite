import 'dart:async';

import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_nip05/dostr_nip05.dart';
import 'package:dostr_nip11/dostr_nip11.dart';
import 'package:dostr_nip46/dostr_nip46.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart'
    show
        AppLifecycleListener,
        AppLifecycleState,
        WidgetsBinding,
        basicLocaleListResolution;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../l10n/app_localizations.dart';
import 'allowlist.dart';
import 'browser_page.dart';
import 'calls/call_alerts.dart';
import 'calls/call_relays.dart';
import 'calls/call_sounds.dart';
import 'calls/calls.dart';
import 'calls/hidden_address.dart';
import 'calls/system_calls.dart';
import 'calls/webrtc_link.dart';
import 'chat/chat_service.dart';
import 'chat/chat_store.dart';
import 'chat/file_servers.dart';
import 'chat/message_relays.dart';
import 'chat/models.dart' show kReportKind;
import 'chat/relay_watch.dart';
import 'chat/wrap_keys.dart';
import 'config.dart';
import 'data_keys/data_key_list.dart';
import 'data_keys/data_relay_lists.dart';
import 'data_keys/data_signers.dart';
import 'delays.dart';
import 'deletions.dart';
import 'event_cache.dart';
import 'file_server_repair.dart';
import 'identity_creation.dart';
import 'kept_pictures.dart';
import 'kept_profiles.dart';
import 'language.dart';
import 'link_previews.dart';
import 'links.dart';
import 'message_relay_checks.dart';
import 'named_profiles.dart';
import 'people_search.dart';
import 'platform.dart';
import 'private_relays.dart';
import 'profile_editor.dart';
import 'profiles.dart';
import 'push/apple_push.dart';
import 'push/background_run.dart';
import 'push/browser_push.dart';
import 'push/live_connection.dart';
import 'push/message_notifications.dart';
import 'push/notification_shelf.dart';
import 'push/push_delivery.dart';
import 'push/push_device.dart';
import 'push/push_server.dart';
import 'push/push_subscriptions.dart';
import 'relay_list_editor.dart';
import 'relay_repair.dart';
import 'self_list.dart';
import 'server_list_editor.dart';
import 'shares.dart';
import 'signers/saved_identities.dart';
import 'signers/signer_codec.dart';
import 'storage/local_decryption_cache.dart';
import 'storage/asked_files.dart';
import 'storage/local_publish_queue_store.dart';
import 'storage/local_store.dart';
import 'storage/open_local_store.dart';
import 'updates.dart';
import 'vanish.dart';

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

  /// Where people receive the files sent to them (kind 11708).
  final OutboxFetcher inboxServers;
  final Blossom blossom;
  final Profiles profiles;
  final Nip05Resolver nip05;

  /// Null when this build has no relay that searches.
  final PeopleSearch? peopleSearch;

  /// What the relays say of themselves.
  final RelayInfoRepository relayInfo;
  final Bunkers bunkers;
  final FlutterSecureStorage secureStorage;
  final PublishQueue queue;
  final WrapKeys wrapKeys;
  final GiftWrap giftWrap;
  final Language language;
  final HiddenAddress hiddenAddress;

  /// Null when this build reads none.
  final Allowlist? allowlist;

  /// Null where a store updates iolite.
  final Updates? updates;

  /// The relay lists found since the app started.
  final MemoryEventCache lists;

  final _bunkerAuthUrls = StreamController<String>.broadcast();

  final NostrLinks links;

  final shares = Shares();

  /// Null on the web, where few sites let another page read theirs.
  late final LinkPreviews? linkPreviews = kIsWeb
      ? null
      : LinkPreviews(http.Client());

  /// The session of the logged identity, null when logged out.
  final session = ValueNotifier<Session?>(null);

  /// The session of another identity, for the time of a push.
  Session? _quiet;

  bool _isStranger(String pubkey) => [
    session.value?.chat,
    _quiet?.chat,
  ].nonNulls.any((chat) => chat.isStranger(pubkey));

  /// What wakes this device for new messages, null where iolite cannot.
  PushSubscriptions? push;
  MessageNotifications? _notifications;

  /// On iOS and macOS, what the notification service extension reads.
  NotificationBook? _book;
  Future<void>? _pushCheck;

  /// The conversation the user asked for by a notification, until a screen
  /// opens it.
  final toOpen = ValueNotifier<NotificationTarget?>(null);

  final EventVerifier _verifier;

  late final Calls calls = Calls(
    withChat: withChat,
    openLink: WebRtcLink.open,
    findRelays: callRelays.of,
    hasNoWayBack: (chat) async {
      final session = this.session.value;
      return identical(session?.chat, chat) &&
          await session!.messageRelayChecks.refuseCalls(chat.identityRelays);
    },
    hidesAddress: () => hiddenAddress.value,
    signerFactory: signerFactory,
    verifier: _verifier,
    onRing: (chat, call) => _callAlerts.ring(chat, call),
    onGone: (chat, id, {missedFrom}) =>
        _callAlerts.withdraw(chat, id, missedFrom: missedFrom),
  );

  late final callRelays = CallRelays(http.Client());

  /// The calls out of iolite, null where only its window shows them.
  final systemCalls = SystemCalls.isSupported ? SystemCalls() : null;

  late final _callAlerts = CallAlerts(
    calls: calls,
    profiles: profiles,
    l10n: _l10n,
    sounds: CallSounds(),
    system: systemCalls,
    notifications: () => _notifications,
    isInFront: () => systemCalls != null ? _isInFront : _hasFocus,
    onAnswer: answer,
    onRing: _takeRinging,
  );

  /// Whether iolite has its keys while the device is locked.
  var _ringsWhileLocked = false;

  /// Ends the wait of [_takeRinging].
  Completer<void>? _ringing;

  late final _saved = SavedIdentities(storage: secureStorage, codec: codec);
  NostrSigner? _restored;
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
    required this.inboxServers,
    required this.blossom,
    required this.profiles,
    required this.nip05,
    required this.peopleSearch,
    required this.relayInfo,
    required this.bunkers,
    required this.secureStorage,
    required this.queue,
    required this.wrapKeys,
    required this.giftWrap,
    required this.language,
    required this.hiddenAddress,
    required this.links,
    required this.allowlist,
    required this.updates,
    required this.lists,
    required this._verifier,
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
      cache: cache,
      checks: checks,
    );
    // Its own keychain service, or it would share its entries with every app
    // that uses the default one, and on the web with every page of the same
    // origin, as on GitHub Pages. The data protection keychain needs an
    // entitlement ad-hoc signing can't grant.
    const secureStorage = FlutterSecureStorage(
      mOptions: MacOsOptions(
        // the bundle identifier, which a debug build has of its own
        accountName: kDebugMode
            ? 'com.nogringo.iolite.dev'
            : 'com.nogringo.iolite',
        usesDataProtectionKeychain: false,
      ),
      // a call may come while the device is locked
      iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
      webOptions: WebOptions(dbName: 'iolite', publicKey: 'iolite'),
    );

    final settings = await openLocalStore('iolite_settings');
    final language = await Language.load(settings);
    final hiddenAddress = await HiddenAddress.load(settings);
    final links = await NostrLinks.load(settings);

    final kept = await KeptProfiles.open(
      await openLocalStore('iolite_profiles'),
    );
    final pictures = await KeptPictures.open(http.Client());
    unawaited(
      pictures?.sweep({
        for (final event in kept.events)
          ?Profile.fromContent(event.content).picture,
      }),
    );

    late final Services services;
    final queueStore = await openLocalStore('iolite_queue');
    final queue = PublishQueue.withDostr(
      relayManager,
      store: LocalPublishQueueStore(queueStore),
      relayListFn: withMessageRelayFallback(
        fetcherUrlListFn(
          nip65: nip65,
          dmRelays: dmRelays,
          blossomServers: blossomServers,
        ),
      ),
      authPolicyOf: (event, account) => services._authPolicyOf(event, account),
    );
    final wrapKeys = WrapKeys(
      store: queueStore,
      queue: queue,
      relayManager: relayManager,
      signerFactory: signerFactory,
    );
    await wrapKeys.open();

    services = Services._(
      relayManager: relayManager,
      reqs: reqs,
      publishes: publishes,
      signerFactory: signerFactory,
      nip65: nip65,
      dmRelays: dmRelays,
      blossomServers: blossomServers,
      inboxServers: OutboxFetcher(
        reqs: reqs,
        kind: kInboxServersKind,
        nip65Fetcher: nip65,
        cache: cache,
        checks: checks,
        name: 'inbox-servers',
      ),
      blossom: Blossom(
        getUserServerList: (pubkey) async {
          final lookup = await blossomServers.lookup(pubkey);
          return lookup is EventFound ? blossomServersOf(lookup.event) : null;
        },
      ),
      profiles: Profiles(
        MetadataFetcher(reqs: reqs, nip65Fetcher: nip65),
        indexed: MetadataFetcher(reqs: reqs),
        isStranger: (pubkey) => services._isStranger(pubkey),
        kept: kept,
        pictures: pictures,
      ),
      nip05: Nip05Resolver(),
      peopleSearch: searchRelay == ''
          ? null
          : PeopleSearch(reqs: reqs, relay: RelayUrl.parse(searchRelay)),
      relayInfo: CachedRelayInfoRepository(
        HttpRelayInfoRepository(http.Client()),
        maxAge: const Duration(hours: 1),
      ),
      bunkers: Bunkers(
        relayReqs: reqs,
        relayPublishes: publishes,
        signerFactory: signerFactory,
      ),
      secureStorage: secureStorage,
      queue: queue,
      wrapKeys: wrapKeys,
      giftWrap: GiftWrap(
        signer: () => services.session.value?.identity,
        eventVerifier: verifier,
        signerFactory: signerFactory,
      ),
      language: language,
      hiddenAddress: hiddenAddress,
      links: links,
      allowlist: allowlistSource == ''
          ? null
          : Allowlist(
              store: settings,
              client: http.Client(),
              source: Uri.parse(allowlistSource),
            ),
      updates: await Updates.open(settings),
      lists: cache,
      verifier: verifier,
    );
    services._ringsWhileLocked = await services.systemCalls?.mayRing() ?? false;
    services._restored = await services._saved.restore();
    // hears at once what the user did with a call, and signs for it
    services._callAlerts.update();
    if (pushServer != '' && UnifiedPushDevice.isSupported) {
      await services._openPush(verifier, UnifiedPushDevice());
    } else if (pushServer != '' && ApplePush.isSupported) {
      final apple = ApplePush(mayRing: services._holdsKey);
      await services._openPush(verifier, apple, shelf: apple);
      await services._openBook(apple);
    } else if (pushServer != '' && kIsWeb && BrowserPushDevice.isSupported) {
      await services._openPush(
        verifier,
        BrowserPushDevice(),
        shelf: BrowserShelf(services._l10n),
      );
    } else if (DesktopShelf.isSupported) {
      await services._openNotifications(DesktopShelf(services._l10n));
    }
    await services.systemCalls?.open();
    return services;
  }

  bool _holdsKey(String pubkey) =>
      _ringsWhileLocked &&
      SignerCodec.privateKeyOf(_saved.signerOf(pubkey)) != null;

  AppLocalizations _l10n() => lookupAppLocalizations(
    language.value ??
        basicLocaleListResolution(
          WidgetsBinding.instance.platformDispatcher.locales,
          AppLocalizations.supportedLocales,
        ),
  );

  /// Null where the system shows none, such as a Linux without a
  /// notification server.
  Future<MessageNotifications?> _openNotifications([
    NotificationShelf? shelf,
  ]) async {
    final notifications = MessageNotifications(
      profiles: profiles,
      l10n: _l10n,
      hasSeveralIdentities: () => identities.length > 1,
      onOpened: _openTarget,
      shelf: shelf,
    );
    try {
      await notifications.open();
    } catch (_) {
      // what fails here is the system's, which a plugin reports as it likes
      return null;
    }
    return _notifications = notifications;
  }

  /// Opens what a push needs: it may have started the app, without a screen.
  Future<void> _openPush(
    EventVerifier verifier,
    PushDevice device, {
    NotificationShelf? shelf,
  }) async {
    final notifications = await _openNotifications(shelf);
    if (notifications == null) return;
    final delivery = PushDelivery(
      withChat: withChat,
      notifications: notifications,
      verifier: verifier,
      reqs: reqs,
      onCall: calls.receive,
      isShown: (pubkey) => _isInFront && session.value?.pubkey == pubkey,
    );
    final store = await openLocalStore('iolite_push');
    push = PushSubscriptions(
      store: store,
      device: device,
      server: PushServer(pushServer),
      relayManager: relayManager,
      reqs: reqs,
      publishes: publishes,
      dmRelays: dmRelays,
      signerNow: _signerNow,
      onPush: delivery.receive,
      connection: BackgroundRun.isSupported
          ? _liveConnection(store, delivery)
          : null,
    );
    await push!.open();
  }

  LiveConnection _liveConnection(LocalStore store, PushDelivery delivery) {
    final connection = LiveConnection(
      store: store,
      background: BackgroundRun(_l10n)..listen(_onNetwork),
      relayManager: relayManager,
      reqs: reqs,
      signerOf: _saved.signerOf,
      onPush: delivery.receive,
    );
    language.addListener(connection.wake);
    return connection;
  }

  Future<void> _openBook(ApplePush apple) async {
    final push = this.push;
    if (push == null) return;
    final book = _book = NotificationBook(
      apple: apple,
      l10n: _l10n,
      profiles: profiles,
      hasSeveralIdentities: () => identities.length > 1,
      wanted: () => push.pubkeys,
      privateKeyOf: (pubkey) =>
          SignerCodec.privateKeyOf(_saved.signerOf(pubkey)),
    );
    await book.open();
    push.addListener(book.sync);
    language.addListener(book.sync);
    book.sync();
  }

  /// Tells the extension whose messages the user has before their eyes.
  void _tellShown() {
    if (_notifications?.shelf case final ApplePush apple) {
      unawaited(apple.showing(_hasFocus ? session.value?.pubkey : null));
    }
  }

  static bool get _isInFront =>
      switch (WidgetsBinding.instance.lifecycleState) {
        AppLifecycleState.resumed || AppLifecycleState.inactive => true,
        _ => false,
      };

  /// Whether the window has the focus. A computer leaves it inactive while
  /// another window has it, where a phone does so only for a moment.
  static bool get _hasFocus =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  /// The signer of [pubkey], unless it would ask a user who is not there.
  NostrSigner? _signerNow(String pubkey) {
    final current = session.value;
    if (_isInFront && current?.pubkey == pubkey) return current!.account;
    final signer = _saved.signerOf(pubkey);
    return SignerCodec.privateKeyOf(signer) == null ? null : signer;
  }

  Future<void> _openTarget(NotificationTarget target) async {
    await switchTo(target.pubkey);
    if (session.value?.pubkey == target.pubkey) toOpen.value = target;
  }

  /// Opens the session of the last launch. The app has a screen.
  void show() {
    queue.start();
    final signer = _restored;
    _restored = null;
    if (signer != null && session.value == null) unawaited(_show(signer));
    AppLifecycleListener(
      onResume: wake,
      onStateChange: (_) {
        _tellShown();
        _callAlerts.update();
      },
    );
    links.listen();
    shares.listen();
    unawaited(_notifications?.openLaunching());
    if (_callAlerts.answered case final call?) unawaited(switchTo(call.me));
    unawaited(_keepPushUp());
    unawaited(allowlist?.keepUp());
    unawaited(updates?.keepUp());
  }

  /// Runs [action] with the chat of [pubkey]: the one of the session, or one
  /// opened for that time on what this device keeps. False when there is none.
  Future<bool> withChat(
    String pubkey,
    Future<void> Function(ChatService chat) action,
  ) async {
    final current = session.value;
    if (current?.pubkey == pubkey) {
      await _sessionChange.catchError((_) {});
      if (!identical(current, session.value)) return withChat(pubkey, action);
      final chat = current!.chat;
      if (chat == null) return false;
      await chat.opened;
      await action(chat);
      return true;
    }
    final signer = _saved.signerOf(pubkey);
    if (signer == null) return false;
    var isOpen = false;
    final before = _sessionChange;
    await (_sessionChange = () async {
      try {
        await before;
      } catch (_) {}
      final quiet = _quiet = Session(this, signer);
      try {
        final chat = await quiet.openQuietly();
        if (chat == null) return;
        isOpen = true;
        await action(chat);
      } finally {
        _quiet = null;
        await quiet.close();
        await signer.dispose();
      }
    }());
    return isOpen;
  }

  /// Repairs what wakes this device, for the identities that can sign now.
  Future<void> _keepPushUp() => _pushCheck ??= _checkPush().whenComplete(() {
    _pushCheck = null;
  });

  Future<void> _checkPush() async {
    final push = this.push;
    if (push == null) return;
    for (final pubkey in push.pubkeys.toList()) {
      final signer = _signerNow(pubkey);
      if (signer == null) continue;
      try {
        await push.keepUp(signer);
      } on PushException {
        // the home screen says it
      }
    }
  }

  /// Takes the call [note] the system rings for. A push of iOS only reaches the
  /// extension, so the relays say what follows: whether the other gives up, or
  /// the user settles it on another device.
  Future<bool> _takeRinging(CallNote note, Nip01Event? wrap) async {
    unawaited(relayManager.reconnectClosedConnections());
    final isTaken = Completer<bool>();
    Future<void> follow(ChatService chat) async {
      final ringing = _ringing = Completer();
      isTaken.complete(await calls.take(chat, note.id, wrap));
      if (identical(chat, session.value?.chat)) return;
      await Future.any([ringing.future, calls.settled(note.id)]);
      final current = session.value?.chat;
      current == null ? calls.unfollow() : calls.follow(current);
    }

    unawaited(
      withChat(note.me, follow).whenComplete(() {
        if (!isTaken.isCompleted) isTaken.complete(false);
      }),
    );
    return isTaken.future;
  }

  /// Answers [call], as the identity it is for.
  Future<void> answer(Call call, {bool withCamera = true}) async {
    await switchTo(call.me);
    await calls.accept(call, withCamera: withCamera);
  }

  /// Ends the call of the identity that leaves.
  Future<void> _endCall() async {
    final call = calls.current;
    if (call != null && call.me == session.value?.pubkey) {
      await calls.hangUp(call);
    }
  }

  /// Follows the chat of the session: the calls to it ring, what was read needs no notification, and
  /// other message relays have to be asked to wake this device. Without push for
  /// the identity, what comes while the window does not have the focus is
  /// notified here.
  Future<void> _followChat(Session current, ChatService chat) async {
    await chat.opened;
    if (!identical(current, session.value)) return;
    calls.follow(chat);
    final (push, notifications) = (this.push, _notifications);
    if (notifications == null) return;
    final arrivals = Arrivals(chat);
    switch (notifications.shelf) {
      case final DesktopShelf shelf:
        unawaited(shelf.askToNotify());
      case final ApplePush apple:
        unawaited(apple.askToNotify());
    }
    _tellShown();
    var relays = chat.identityRelays;
    void onChanged() {
      final arrived = arrivals.take();
      if (push?.isOn(chat.me) != true && !_hasFocus) {
        for (final conversation in arrived) {
          unawaited(notifications.show(chat, conversation, alerts: true));
        }
      }
      unawaited(notifications.clearRead(chat));
      _book?.follow(chat);
      if (push == null || listEquals(relays, chat.identityRelays)) return;
      relays = chat.identityRelays;
      push
          .keepUp(current.account, now: true)
          .catchError((_) {}, test: (error) => error is PushException);
    }

    chat.addListener(onChanged);
    await notifications.recall();
    onChanged();
    await notifications.clearUnopened(current.pubkey);
  }

  /// The app is in front again: the system may have cut its sockets, and the
  /// network may be back.
  void wake() {
    unawaited(queue.retryNow());
    _reconnect();
    unawaited(_notifications?.openLaunching());
    unawaited(_clearSeen());
    unawaited(allowlist?.keepUp());
    unawaited(updates?.keepUp());
  }

  /// The network is back, maybe while iolite has neither screen nor session.
  void _onNetwork() {
    if (session.value != null) unawaited(queue.retryNow());
    _reconnect();
  }

  void _reconnect() {
    unawaited(relayManager.reconnectClosedConnections());
    session.value?.wake();
    calls.wake();
    push?.connection?.wake();
    unawaited(_keepPushUp());
  }

  /// Takes away what the system showed for the session while iolite was away,
  /// and is read or before the user's eyes now.
  Future<void> _clearSeen() async {
    final notifications = _notifications;
    final current = session.value;
    if (notifications == null || current == null) return;
    await notifications.recall();
    if (current.chat case final chat?) {
      await chat.opened;
      await notifications.clearRead(chat);
    }
    await notifications.clearUnopened(current.pubkey);
  }

  /// Logs [signer] in as the identity, next to the ones this device already
  /// keeps, and keeps it for the next launch, along with [dataKeys].
  Future<void> login(
    NostrSigner signer, {
    List<NostrSigner> dataKeys = const [],
  }) async {
    await _endCall();
    await _saved.add(signer);
    await _show(signer, dataKeys: dataKeys);
  }

  /// Moves to another identity this device keeps. The one before stays
  /// logged in.
  Future<void> switchTo(String pubkey) async {
    if (pubkey == session.value?.pubkey) return;
    await _endCall();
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
      messageRelays: defaultMessageRelays.map(RelayUrl.parse).toList(),
      blossomServers: defaultBlossomServers,
      inboxServers: [defaultInboxServer],
      indexers: defaultIndexerRelays,
    );
    await _saved.add(signer);
    for (final (:event, :relays) in lists) {
      // the fetchers of these lists share it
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
    await _forgetPush(current.pubkey);
    await _show(await _saved.remove(current.pubkey), endBunkerSession: true);
  }

  /// Logs out, and deletes all this device keeps of the logged identity: its
  /// data keys, its messages, and what still waits to be sent. The profiles
  /// leave too: they do not say which identity they were read for.
  Future<void> eraseAccount() async {
    final current = session.value;
    if (current == null) return;
    await _forgetPush(current.pubkey);
    final next = await _saved.remove(current.pubkey);
    await Future.wait([
      _show(next, endBunkerSession: true, erases: true),
      profiles.forget(),
    ]);
  }

  Future<void> _forgetPush(String pubkey) async {
    await _endCall();
    await push?.forget(pubkey);
    await _notifications?.clear(pubkey);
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
    // the chat of a call that rings would hold this one back
    if (_ringing case final ringing? when !ringing.isCompleted) {
      ringing.complete();
    }
    calls.unfollow();
    final next = session.value = signer == null
        ? null
        : Session(this, signer, onChat: _followChat);
    if (next != null) {
      unawaited(BrowserPage.keepStorage(mayAskUser: isNew));
    }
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

  /// An event may authenticate as the key that signed it, and as no other. A
  /// gift wrap has a random one, so the relay of its recipient does not learn
  /// who wrote to them, unless the user lets it know.
  AuthPolicy? _authPolicyOf(Nip01Event event, String? account) {
    final current = session.value;
    final ofWrap = wrapKeys.authPolicyOf(event.id, account, current?.identity);
    if (ofWrap != null) return ofWrap;
    final signer =
        current?.dataSigners?.signerOf(event.pubkey) ??
        (event.pubkey == current?.pubkey ? current?.identity : null);
    return signer == null ? null : AuthPolicy.allow(signer);
  }
}

enum SessionStatus {
  loading,

  /// The identity has no data key of the `dm` scope yet.
  needsDataKey,

  /// This device has a data key of the identity, and no relay list says where
  /// it keeps its data.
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

  /// Under [_backupDueKey], for an identity the user brought.
  static const _dataKeyOnly = 'data_key';
  static const _nameDeclinedKey = 'name_declined';

  /// The signer the user logged in with.
  final NostrSigner account;

  SessionStatus status = SessionStatus.loading;

  /// Why the status is [SessionStatus.unknown].
  SelfListUnknown<DataKeyList>? problem;

  /// Why the data relays are not known, null when they are or while they are
  /// looked up. What the data keys sign waits on this device.
  SelfListUnknown<List<RelayUrl>>? relaysProblem;

  /// The data relays that iolite does not offer and that only the private list
  /// of the identity names, encrypted. The relay list of a data key would show
  /// their addresses to all, so the user is asked first. The data goes there
  /// meanwhile.
  List<RelayUrl> relaysToConfirm = const [];

  LocalStore? _store;

  /// [account] with what it decrypted kept on this device.
  NostrSigner? identity;
  DataSigners? dataSigners;
  SelfList<DataKeyList>? _lists;
  DataRelayLists? _relayLists;

  /// The private relays of the identity (NIP-37), where iolite kept the data
  /// before the data keys had relay lists.
  SelfList<List<RelayUrl>>? _privateRelays;
  ChatService? chat;

  /// Those of [services], under the names the identity gave people.
  Profiles get profiles => switch (chat) {
    final chat? => NamedProfiles(services.profiles, chat.nameGivenTo, chat),
    null => services.profiles,
  };
  ProfileEditor? profile;
  RelayListEditor? relayList;

  /// Where the identity receives files.
  ServerListEditor? inboxServers;

  /// Where the identity puts the files it sends by link.
  ServerListEditor? blossomServers;
  late final messageRelayChecks = MessageRelayChecks(
    relayManager: services.relayManager,
    reqs: services.reqs,
    publishes: services.publishes,
    signerFactory: services.signerFactory,
    identity: pubkey,
    onSendToIdentity: (eventId) async => chat?.ignore(eventId),
  );
  late final relayRepair = RelayRepair(this);
  late final fileServerRepair = FileServerRepair(this);
  DataKeyList _list = const DataKeyList();

  /// Hears of the versions of the list of the data keys that another device
  /// publishes.
  RelayWatch? _listWatch;
  Future<void> _hearing = Future.value();

  /// Where the data keys keep their data, null until it is known.
  List<RelayUrl>? _dataRelays;
  Future<void> _readingDataRelays = Future.value();
  bool _closed = false;

  /// Whether iolite made the identity or a data key, and the user did not say
  /// yet that they saved its keys: this device may be the only place that has
  /// them.
  bool get backupDue => _backupDue != null;

  /// Whether the identity itself is among those keys, and not only a data key.
  bool get identityBackupDue =>
      backupDue && _backupDue != _dataKeyOnly && _holdsIdentityKey;
  String? _backupDue;

  bool get _holdsIdentityKey => SignerCodec.privateKeyOf(account) != null;

  /// Whether the user was offered a name and said no.
  bool get nameDeclined => _nameDeclined;
  var _nameDeclined = false;

  /// While no data key was found, the relays that may hold a list of them and
  /// did not answer. The list of a new data key would replace theirs.
  List<RelayUrl> silentRelays = const [];

  /// While [setUp] or [setUpDataKey] runs.
  var _isSettingUp = false;

  /// Opens the local database of the identity.
  final Future<LocalStore> Function(String name) openStore;

  /// Deletes that database once closed.
  final Future<void> Function(String name) deleteStore;

  /// Hears of [chat] once it starts.
  final void Function(Session session, ChatService chat)? onChat;

  final Delays delays;

  /// Where what the identity publishes is looked for, besides its own relays.
  final List<RelayUrl> indexers;

  /// What is used when the identity has no relay list to go by.
  final List<RelayUrl> fallbacks;

  /// Where the relay lists of the data keys are looked for.
  final List<RelayUrl> dataKeyHomes;

  /// Those a data key may name without asking the user.
  final List<RelayUrl> offeredDataRelays;

  Session(
    this.services,
    this.account, {
    this.onChat,
    this.openStore = openLocalStore,
    this.deleteStore = deleteLocalStore,
    this.delays = const Delays(),
    List<RelayUrl>? indexers,
    List<RelayUrl>? fallbacks,
    List<RelayUrl>? dataKeyHomes,
    List<RelayUrl>? offeredDataRelays,
  }) : pubkey = account.publicKey,
       indexers = indexers ?? defaultIndexerRelays,
       fallbacks = fallbacks ?? fallbackRelays.map(RelayUrl.parse).toList(),
       dataKeyHomes =
           dataKeyHomes ?? dataKeyHomeRelays.map(RelayUrl.parse).toList(),
       offeredDataRelays =
           offeredDataRelays ??
           [
             ...recommendedDataRelays,
             ...otherDataRelays,
           ].map(RelayUrl.parse).toList();

  String get _storeName => 'iolite_$pubkey';

  DataKeyList get list => _list;

  late final _events = EventFetcher(
    reqs: services.reqs,
    urlLists: fetcherUrlListWatchFn(
      nip65: services.nip65,
      dmRelays: services.dmRelays,
    ),
    name: 'self-lists',
  );

  Future<LocalStore> _openStore() async {
    final store = _store = await openStore(_storeName);
    final cache = LocalDecryptionCache(store);
    final identity = this.identity = CachedNostrSigner(account, cache: cache);
    final signers = dataSigners = DataSigners(
      storage: services.secureStorage,
      identityPubkey: pubkey,
      codec: services.codec,
      cache: cache,
    );
    await signers.restore();
    _lists = SelfList(
      store: store,
      table: Tables.dataKeyList,
      identity: identity,
      queue: services.queue,
      fetcher: SelfList.fetcherOf(
        kDataKeyListKind,
        reqs: services.reqs,
        nip65Fetcher: services.nip65,
        relays: [...indexers, ...fallbacks],
      ),
      events: _events,
      fallbacks: fallbacks,
      parse: DataKeyList.fromJsonString,
      write: (list) => list.toJsonString(),
    );
    return store;
  }

  /// Opens the chat on what this device keeps, for the time of a push: no
  /// relay is asked. Null when the data keys of the identity are not known.
  Future<ChatService?> openQuietly() async {
    await _openStore();
    final list = await _lists!.cached();
    if (list == null || list.keysOf(kDmScope).isEmpty) return null;
    final opened = chat = _chatWith(list);
    await opened.openQuietly();
    return opened;
  }

  ChatService _chatWith(DataKeyList list) => ChatService(
    identity: identity!,
    dataSigners: dataSigners!,
    giftWrap: services.giftWrap,
    relayManager: services.relayManager,
    reqs: services.reqs,
    publishes: services.publishes,
    signerFactory: services.signerFactory,
    queue: services.queue,
    wrapKeys: services.wrapKeys,
    dmRelaysFetcher: services.dmRelays,
    blossom: services.blossom,
    blossomServers: services.blossomServers,
    inboxServersFetcher: services.inboxServers,
    followsFetcher: OutboxFetcher(
      reqs: services.reqs,
      kind: kFollowListKind,
      nip65Fetcher: services.nip65,
      relays: indexers,
    ),
    store: ChatStore(_store!),
    list: list,
    dataRelays: _dataRelays ?? const [],
    delays: delays,
    schedulerIndexers: indexers,
    fallbacks: fallbacks,
  );

  /// Keeps [dataKeys] on this device. With [isNew], the identity has no list
  /// yet: they become its data keys, on the recommended relays.
  Future<void> open({
    List<NostrSigner> dataKeys = const [],
    bool isNew = false,
  }) async {
    final store = await _openStore();
    final identity = this.identity!;
    final signers = dataSigners!;
    final lists = _lists!;
    final metadata = MetadataFetcher(
      reqs: services.reqs,
      nip65Fetcher: services.nip65,
      relays: indexers,
      maxAge: Duration.zero,
    );
    profile = ProfileEditor(
      identity: identity,
      fetcher: metadata,
      queue: services.queue,
      blossom: services.blossom,
      blossomServers: services.blossomServers,
      profiles: services.profiles,
      asked: AskedFiles(store),
      indexers: indexers,
    );
    for (final key in dataKeys) {
      await signers.add(key);
    }
    final relayLists = _relayLists = DataRelayLists(
      store: store,
      relayManager: services.relayManager,
      reqs: services.reqs,
      queue: services.queue,
      account: pubkey,
      homes: dataKeyHomes,
      signerOf: signers.signerOf,
      onChanged: _useDataRelays,
    );
    await relayLists.open();
    final privateRelays = _privateRelays = SelfList(
      store: store,
      table: Tables.privateRelays,
      identity: identity,
      queue: services.queue,
      fetcher: SelfList.fetcherOf(
        kPrivateRelaysKind,
        reqs: services.reqs,
        nip65Fetcher: services.nip65,
        relays: [...indexers, ...fallbacks],
      ),
      events: _events,
      fallbacks: fallbacks,
      parse: privateRelaysIn,
    );
    relayList = RelayListEditor(
      identity: identity,
      fetcher: Nip65Fetcher(
        reqs: services.reqs,
        relays: indexers,
        cache: services.nip65.cache,
        maxAge: Duration.zero,
      ),
      queue: services.queue,
      hosted: [
        metadata,
        services.dmRelays,
        services.blossomServers,
        services.inboxServers,
        lists.fetcher,
        privateRelays.fetcher,
      ],
      indexers: indexers,
      onSaved: (list) async {
        await chat?.useRelayList(list);
        unawaited(_watchLists());
      },
    );
    inboxServers = ServerListEditor(
      identity: identity,
      fetcher: OutboxFetcher(
        reqs: services.reqs,
        kind: kInboxServersKind,
        nip65Fetcher: services.nip65,
        relays: indexers,
        cache: services.inboxServers.cache,
        maxAge: Duration.zero,
      ),
      queue: services.queue,
      indexers: indexers,
    );
    blossomServers = ServerListEditor(
      identity: identity,
      fetcher: BlossomServersFetcher(
        reqs: services.reqs,
        nip65Fetcher: services.nip65,
        relays: indexers,
        cache: services.blossomServers.cache,
        maxAge: Duration.zero,
      ),
      queue: services.queue,
      indexers: indexers,
      onSaved: (list) => chat?.useFileServers(list),
    );

    if (isNew) {
      await _setBackupDue('');
      for (final key in dataKeys) {
        await relayLists.write(key, _recommended);
      }
      await lists.publish(
        DataKeyList(
          keys: [
            for (final key in dataKeys)
              DataKey(pubkey: key.publicKey, scope: kDmScope),
          ],
        ),
      );
      await relayLists.send();
    }
    _backupDue = await store.read(Tables.dataKeyList, _backupDueKey);
    _nameDeclined =
        await store.read(Tables.dataKeyList, _nameDeclinedKey) != null;
    if (await privateRelays.cached() case final former?
        when former.isNotEmpty) {
      _dataRelays = former;
    }
    final cached = await lists.cached();
    if (cached != null) await _apply(cached);
    // after what they say now, or both would ask the identity
    unawaited(refresh().then((_) => _watchLists()));
  }

  /// Follows the list of the data keys where the identity publishes it.
  Future<void> _watchLists() async {
    if (_closed) return;
    final relays = switch (await services.nip65.lookup(pubkey)) {
      EventFound(:final event) when writeRelaysOf(event).isNotEmpty =>
        writeRelaysOf(event),
      _ => fallbacks,
    };
    final before = _listWatch;
    if (_closed || before != null && listEquals(before.relays, relays)) return;
    _listWatch = RelayWatch(
      relayManager: services.relayManager,
      reqs: services.reqs,
      relays: relays,
      filter: Filter(kinds: [kDataKeyListKind], authors: [pubkey]),
      auth: const AuthPolicy.never(),
      onEvent: (event) => _hearing = _hearing.then((_) => _hearOf(event)),
    )..open();
    await before?.close();
  }

  Future<void> _hearOf(Nip01Event event) async {
    if (_closed) return;
    try {
      final state = await _lists!.take(event);
      // one it does not read changes nothing to what goes on
      if (state case SelfListFound(:final list) when !_closed) {
        await _apply(list);
        await _findDataRelays();
      }
    } catch (_) {
      // the session closed meanwhile, or the next launch reads it
    }
  }

  Future<void> _setBackupDue(String what) async {
    await _store!.write(Tables.dataKeyList, {_backupDueKey: what});
    _backupDue = what;
  }

  /// The user has their own copy of the keys.
  Future<void> backupSaved() async {
    if (!backupDue) return;
    _backupDue = null;
    notifyListeners();
    await _store!.delete(Tables.dataKeyList, [_backupDueKey]);
  }

  Future<void> declineName() async {
    _nameDeclined = true;
    notifyListeners();
    await _store?.write(Tables.dataKeyList, {_nameDeclinedKey: ''});
  }

  /// Tries again what the relays did not answer. Nothing that would ask the
  /// signer once more.
  void wake() {
    chat?.reconnect();
    _listWatch?.retryNow();
    _relayLists?.retryNow();
    if ((problem ?? relaysProblem)?.problem == SelfListProblem.relaysNotRead) {
      unawaited(refresh());
    }
  }

  /// Reads the data keys and their relay lists again from the relays.
  Future<void> refresh() async {
    final lists = _lists;
    if (lists == null || _closed) return;
    if (status != SessionStatus.ready) _set(SessionStatus.loading);
    final isKnown = await lists.cached() != null;
    final (state, silent) = await (
      lists.refresh(),
      isKnown ? Future.value(const <RelayUrl>[]) : lists.silentRelays(),
    ).wait;
    if (_closed) return;
    silentRelays = state is SelfListMissing ? silent : const [];
    switch (state) {
      case SelfListFound(:final list) when list.keysOf(kDmScope).isNotEmpty:
        await _apply(list);
      case SelfListFound() || SelfListMissing():
        return _lackDataKey();
      case SelfListUnknown():
        _set(SessionStatus.unknown, problem: state);
    }
    // after the list, for a signer that asks the user
    await refreshDataRelays();
  }

  /// iolite sets itself up when there is no signer to ask and no list to
  /// replace. Otherwise the user is asked first, and until then the signer is
  /// asked for nothing.
  Future<void> _lackDataKey() async {
    if (_holdsIdentityKey && silentRelays.isEmpty) {
      try {
        return await setUp();
      } catch (_) {
        // the user is shown the button that tries again
      }
    }
    _set(SessionStatus.needsDataKey);
  }

  /// Asks where the data keys keep their data, and gives a relay list to those
  /// of this device that have none.
  Future<void> refreshDataRelays() async {
    await _readDataRelays();
  }

  /// The same when a data key has no relay list that this device knows.
  Future<void> _findDataRelays() async {
    final keys = _list.trustedPubkeysOf(kDmScope);
    if (keys.any((key) => _relayLists!.relaysOf(key) == null)) {
      await refreshDataRelays();
    }
  }

  /// One at a time, or a data key would sign two lists. Gives why the list of a
  /// data key of this device was not read.
  Future<SelfListUnknown<List<RelayUrl>>?> _readDataRelays() {
    final reading = _readingDataRelays.then((_) => _askForDataRelays());
    _readingDataRelays = reading.then((_) {}, onError: (_) {});
    return reading;
  }

  Future<SelfListUnknown<List<RelayUrl>>?> _askForDataRelays() async {
    final lists = _relayLists;
    final keys = _list.trustedPubkeysOf(kDmScope).toList();
    if (lists == null || _closed || keys.isEmpty) return null;
    final states = Map.fromIterables(
      keys,
      await Future.wait(keys.map(lists.refresh)),
    );
    if (_closed) return null;
    final unread = [
      for (final MapEntry(key: pubkey, value: state) in states.entries)
        if (dataSigners!.has(pubkey) || !_reachesDataKey)
          if (state case final SelfListUnknown<List<RelayUrl>> state) state,
    ].firstOrNull;
    final unlisted = [
      for (final MapEntry(key: pubkey, value: state) in states.entries)
        if (state is SelfListMissing) ?dataSigners!.signerOf(pubkey),
    ];
    var problem = unread;
    if (unlisted.isNotEmpty) {
      switch (await _relaysOfTheOthers()) {
        case SelfListFound(list: final relays) when relays.isNotEmpty:
          if (_maySay(relays)) {
            await _listRelays(relays, unlisted);
          } else {
            _dataRelays = relays;
          }
        case final SelfListUnknown<List<RelayUrl>> state:
          problem ??= state;
        default:
          break;
      }
      if (_closed) return null;
    }
    final isKnown =
        _listedRelays != null || (_dataRelays ?? const []).isNotEmpty;
    relaysProblem = isKnown ? null : problem;
    if (!isKnown) _dataRelays = problem == null ? const [] : null;
    _useDataRelays();
    return unread;
  }

  /// Where a data key without a relay list keeps its data: where the others do,
  /// on the private relays of the identity, as iolite did before, or where it
  /// went until now.
  Future<SelfListState<List<RelayUrl>>> _relaysOfTheOthers() async {
    if (_listedRelays case final relays? when relays.isNotEmpty) {
      return SelfListFound(relays);
    }
    final former = await _privateRelays!.refresh();
    return switch ((former, _dataRelays)) {
      (SelfListFound(list: [_, ...]) || SelfListUnknown(), _) => former,
      (_, final relays?) when relays.isNotEmpty => SelfListFound(relays),
      _ => former,
    };
  }

  /// Whether a data key may name [relays] now. Otherwise the user is asked.
  bool _maySay(List<RelayUrl> relays) {
    final known = {...offeredDataRelays, ..._relayLists!.named};
    relaysToConfirm = [
      for (final relay in relays)
        if (!known.contains(relay)) relay,
    ];
    return relaysToConfirm.isEmpty;
  }

  /// Has [dataKeys] keep their data on [relays], and say so. The relays are
  /// used even when a signer refuses: it is asked again at the next launch.
  Future<void> _listRelays(
    List<RelayUrl> relays,
    List<NostrSigner> dataKeys,
  ) async {
    _dataRelays = relays;
    try {
      for (final key in dataKeys) {
        await _relayLists!.write(key, relays);
      }
    } on SignerRequestException {
      // this device knows them
    }
    await _relayLists!.send();
  }

  bool get _reachesDataKey =>
      _list.trustedPubkeysOf(kDmScope).any(dataSigners!.has);

  /// What the relay lists of the data keys name together, null while none is
  /// known. Once this device reaches a data key, the others do not count: the
  /// user could not change their lists here.
  List<RelayUrl>? get _listedRelays {
    final keys = _list.trustedPubkeysOf(kDmScope);
    final lists = [
      for (final key in _reachesDataKey ? keys.where(dataSigners!.has) : keys)
        ?_relayLists!.relaysOf(key),
    ];
    return lists.isEmpty ? null : {for (final list in lists) ...list}.toList();
  }

  static final _recommended = List<RelayUrl>.unmodifiable(
    recommendedDataRelays.map(RelayUrl.parse),
  );

  /// Has the data keys of this device keep their data on [relays], and moves it
  /// there. One signature of each.
  ///
  /// Throws a [RelayListNotReadException] when what their lists say is unknown:
  /// new ones would replace them.
  Future<void> setDataRelays(List<RelayUrl> relays) async {
    await _readListsToChange();
    await _changeLists(relays);
  }

  /// Has the data keys of this device name the relays they already use, once
  /// the user agreed to show the addresses of [relaysToConfirm]. Throws as
  /// [setDataRelays] does.
  Future<void> confirmDataRelays() async {
    final agreed = relaysToConfirm;
    await _readListsToChange();
    // another device may have changed them meanwhile
    if (relaysToConfirm.isEmpty || !listEquals(relaysToConfirm, agreed)) return;
    await _changeLists(_dataRelays!);
  }

  Future<void> _readListsToChange() async {
    final unread = await _readDataRelays();
    if (unread != null) throw RelayListNotReadException(unread.detail);
  }

  Future<void> _changeLists(List<RelayUrl> relays) async {
    for (final key in _list.trustedPubkeysOf(kDmScope)) {
      if (dataSigners!.signerOf(key) case final signer?) {
        await _relayLists!.write(signer, relays);
      }
    }
    await _relayLists!.send();
    _useDataRelays();
  }

  void _takeListedRelays() {
    if (_listedRelays case final relays?) {
      _dataRelays = relays;
      relaysProblem = null;
      relaysToConfirm = const [];
    }
  }

  void _useDataRelays() {
    final current = chat;
    if (current == null || _closed || _list.keysOf(kDmScope).isEmpty) return;
    _takeListedRelays();
    current.setDataRelays(_dataRelays ?? const []);
    _set(_statusWithKeys);
  }

  /// The status once the identity has a data key. Nothing waits for data relays
  /// that could not be read.
  SessionStatus get _statusWithKeys => switch (_dataRelays) {
    [] when _reachesDataKey => SessionStatus.needsDataRelays,
    null when relaysProblem == null => SessionStatus.loading,
    _ => SessionStatus.ready,
  };

  Future<void> _apply(DataKeyList list) async {
    if (_closed) return;
    _list = list;
    if (list.keysOf(kDmScope).isEmpty) {
      _set(SessionStatus.needsDataKey);
      return;
    }
    _takeListedRelays();
    _relayLists!.follow(list.trustedPubkeysOf(kDmScope));
    final current = chat;
    if (current != null) {
      current.updateList(list);
      current.setDataRelays(_dataRelays ?? const []);
    } else {
      final started = chat = _chatWith(list);
      unawaited(started.start());
      onChat?.call(this, started);
      if (_holdsIdentityKey || _isSettingUp) {
        // who set iolite up was told which relays are silent
        unawaited(
          _receiveMessages(
            started,
            despiteSilence: _isSettingUp && silentRelays.isNotEmpty,
          ),
        );
      }
    }
    _set(_statusWithKeys);
  }

  /// Has others write to the identity on the recommended relays, when it never
  /// said where. One identity signature.
  Future<void> _receiveMessages(
    ChatService chat, {
    required bool despiteSilence,
  }) async {
    try {
      await chat.publishMissingDmRelays(
        defaultMessageRelays,
        despiteSilence: despiteSilence,
      );
    } on SignerRequestException {
      // the home screen offers it
    }
  }

  Future<void> _settingUp(Future<void> Function() action) async {
    _isSettingUp = true;
    try {
      await action();
    } finally {
      _isSettingUp = false;
    }
  }

  /// Gives the identity its data keys: those this device holds, which came
  /// with a backup, or a new one, which the user is asked later to save.
  Future<void> setUp() => _settingUp(() async {
    if (!await _readListBeforeSetUp()) return;
    if (_list.keysOf(kDmScope).isNotEmpty) {
      await _apply(_list);
      return refreshDataRelays();
    }
    final held = dataSigners!.all.toList();
    if (held.isNotEmpty) {
      for (final signer in held) {
        await _placeDataOf(signer);
      }
      return _publishKeys(
        [
          for (final signer in held)
            DataKey(pubkey: signer.publicKey, scope: kDmScope),
        ].fold(_list, (list, key) => list.withKey(key)),
      );
    }
    await addDataKey(
      services.signerFactory.createWithNewKeyPair(),
      isNew: true,
    );
    await _setBackupDue(_dataKeyOnly);
    notifyListeners();
  });

  /// Names [signer], which the user brought, as a data key of the identity.
  Future<void> setUpDataKey(NostrSigner signer, {BunkerPointer? bunker}) =>
      _settingUp(() async {
        if (!await _readListBeforeSetUp()) return signer.dispose();
        await addDataKey(signer, bunker: bunker);
      });

  /// Whether the list may be written. A relay may have come back since the
  /// last time, with keys to keep.
  Future<bool> _readListBeforeSetUp() async {
    final state = await _lists!.refresh();
    if (_closed) return false;
    switch (state) {
      case SelfListFound(:final list):
        _list = list;
      case SelfListMissing():
        break;
      case SelfListUnknown():
        _set(SessionStatus.unknown, problem: state);
        return false;
    }
    return true;
  }

  /// Has [signer], a data key the list is about to name, keep its data with the
  /// others, or on the recommended relays, unless its relay list says where it
  /// does. One that [isNew] has none to look for. It gets no list while the
  /// user has to confirm the relays.
  ///
  /// [_publishKeys] sends its relay list, once the identity named it.
  Future<void> _placeDataOf(NostrSigner signer, {bool isNew = false}) async {
    final lists = _relayLists!;
    var relays = _dataRelays ?? const <RelayUrl>[];
    if (!isNew) {
      var state = await lists.refresh(signer.publicKey);
      if (state is SelfListFound) return;
      if (state is SelfListMissing) state = await _relaysOfTheOthers();
      switch (state) {
        case SelfListFound(:final list):
          relays = list;
        case SelfListMissing():
          break;
        case SelfListUnknown():
          // asked again at the next launch
          if (relays.isEmpty) {
            _dataRelays = null;
            relaysProblem = state;
          }
          return;
      }
    }
    if (relays.isEmpty) relays = _recommended;
    if (_maySay(relays)) return lists.write(signer, relays);
    _dataRelays = relays;
    relaysProblem = null;
  }

  /// Announces a new active `dm` key in the list and keeps its signer here.
  /// One identity encryption and one signature, and one signature of the key
  /// for its relay list.
  Future<void> addDataKey(
    NostrSigner signer, {
    BunkerPointer? bunker,
    bool isNew = false,
  }) async {
    final pubkey = signer.publicKey;
    final wasHeld = dataSigners!.has(pubkey);
    await dataSigners!.add(signer);
    try {
      await _placeDataOf(signer, isNew: isNew);
      await _publishKeys(
        _list.withKey(
          DataKey(pubkey: pubkey, scope: kDmScope),
          bunker: bunker,
        ),
      );
    } on SignerRequestException {
      // [setUp] would take it for a key of the user
      if (!wasHeld) {
        await _relayLists!.forget(pubkey);
        await dataSigners!.remove(pubkey);
      }
      rethrow;
    }
  }

  /// Keeps the signer of a key the list already names, without touching the
  /// list. Throws an [ArgumentError] for a key the list does not name.
  Future<void> reachDataKey(NostrSigner signer) async {
    if (!_list.keysOf(kDmScope).any((key) => key.pubkey == signer.publicKey)) {
      throw ArgumentError('This key is not in your data key list');
    }
    await dataSigners!.add(signer);
    await _apply(_list);
    await _findDataRelays();
  }

  /// Moves the data of [oldPubkey] to [newSigner], then has the old key ask
  /// the relays that have its data or its relay list to forget it (NIP-62), and
  /// to delete what this device knows of it when they do not follow such a
  /// request.
  ///
  /// Whoever held the old key keeps what they already downloaded.
  Future<void> rotate(
    String oldPubkey,
    NostrSigner newSigner, {
    BunkerPointer? bunker,
    bool isNew = false,
  }) async {
    final oldSigner = dataSigners!.signerOf(oldPubkey);
    if (oldSigner == null) {
      throw StateError('The key to retire is not reachable on this device');
    }
    final old = _list
        .keysOf(kDmScope)
        .firstWhere((key) => key.pubkey == oldPubkey);
    await dataSigners!.add(newSigner);
    await _placeDataOf(newSigner, isNew: isNew);
    await _publishKeys(
      _list
          .withKey(old.retiring())
          .withKey(
            DataKey(pubkey: newSigner.publicKey, scope: kDmScope),
            bunker: bunker,
          ),
    );
    final service = chat!;
    await service.copyTo(dataSigners!.signerOf(newSigner.publicKey)!);

    for (final request in await _vanishRequestsOf(oldSigner)) {
      for (final (event, relays) in [
        (request.event, request.relays),
        for (final deletion in request.deletions)
          (deletion, request.unaware.toList()),
      ]) {
        await services.queue.publish(
          event,
          relaySet: UrlSet.explicit(relays),
          account: pubkey,
        );
      }
    }
    await _publishKeys(_list.withoutKey(oldPubkey, kDmScope));
    await dataSigners!.remove(oldPubkey);
    await _relayLists!.forget(oldPubkey);
  }

  /// Those of a data key: one for the relays that have its data, and one for
  /// the others that have its relay list, which learn nothing of the data.
  Future<List<VanishRequest>> _vanishRequestsOf(NostrSigner dataKey) async {
    final pubkey = dataKey.publicKey;
    final dataRelays = _dataRelays ?? const <RelayUrl>[];
    final list = _relayLists!.targetsOfList(pubkey);
    final homes = [
      if (list.isNotEmpty)
        for (final home in dataKeyHomes)
          if (!dataRelays.contains(home)) home,
    ];
    return [
      for (final (relays, known) in [
        (dataRelays, [...list, ...?await chat?.outbox.targetsBy(pubkey)]),
        (homes, list),
      ])
        if (relays.isNotEmpty)
          await signVanishRequest(
            dataKey,
            relays,
            unaware: await relaysUnawareOfVanish(relays, services.relayInfo),
            known: known,
          ),
    ];
  }

  /// The requests to vanish (NIP-62) of the identity, first, and of the data
  /// keys of this device. Each key has its own: one that named two keys would
  /// tell the relays that they go together.
  Future<List<VanishRequest>> signVanishRequests() async {
    final (nip65, dmRelays) = await (
      services.nip65.lookup(pubkey),
      services.dmRelays.lookup(pubkey),
    ).wait;
    final relays = {
      if (nip65 is EventFound) ...allRelaysOf(nip65.event),
      if (dmRelays is EventFound) ...dmRelaysOf(dmRelays.event),
      ...indexers,
      ...fallbacks,
    }.toList();
    final unaware = await relaysUnawareOfVanish(relays, services.relayInfo);
    return [
      await signVanishRequest(
        account,
        relays,
        everywhere: true,
        unaware: unaware,
        known: unaware.isEmpty ? const [] : await _knownOnRelays(unaware),
      ),
      for (final signer in [...?dataSigners?.all])
        ...await _vanishRequestsOf(signer),
    ];
  }

  /// The profile and the lists of the identity.
  static const _replaceableKinds = [
    0,
    kFollowListKind,
    10002,
    10050,
    10063,
    kPrivateRelaysKind,
    kDataKeyListKind,
    kInboxServersKind,
  ];

  /// What iolite knows of that the identity can delete: its profile, its
  /// lists, its reports, and the gift wraps it received.
  Future<Set<DeletionTarget>> _knownOnRelays(Set<RelayUrl> relays) async {
    final filter = Filter(
      kinds: [..._replaceableKinds, kReportKind],
      authors: [pubkey],
    );
    final req = services.reqs.req(
      relays: {
        for (final relay in relays) relay: [filter],
      },
      timeout: delays.vanish,
    );
    return {
      // by address too: a relay that does not answer now is asked later
      for (final kind in _replaceableKinds) targetOfAddress(kind, pubkey),
      await for (final received in req.events) ...targetsOf(received.event),
      ...?await chat?.receivedWraps(),
    };
  }

  /// Sends [requests]. What became of the one of the identity, null when no
  /// relay accepted it: the data keys then ask nothing and the account goes
  /// on.
  Future<VanishResult?> vanish(List<VanishRequest> requests) async {
    final sender = VanishSender(
      relayManager: services.relayManager,
      publishes: services.publishes,
      queue: services.queue,
      timeout: delays.vanish,
    );

    // what a data key signs after its request would stay on the relays
    chat?.setDataRelays(const []);
    final result = await sender.send(requests.first, onlyIfAccepted: true);
    if (result == null) {
      _useDataRelays();
      return null;
    }
    await chat?.scheduled.withdrawAll();
    await Future.wait([
      ...requests.skip(1).map(sender.send),
      ?chat?.deleteOwnFiles(limit: delays.ownFiles),
    ]);
    services.lists.forget(pubkey);
    return result;
  }

  /// Names the data keys of [list], then publishes the relay lists they signed.
  Future<void> _publishKeys(DataKeyList list) async {
    await _lists!.publish(list);
    await _apply(list);
    await _relayLists!.send();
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
    await _listWatch?.close();
    await _relayLists?.close();
    await chat?.close();
    final left = erases ? dataSigners?.release() : null;
    await dataSigners?.dispose();
    await _store?.close();
    dispose();
    if (erases) {
      await services.secureStorage.delete(key: DataSigners.keyOf(pubkey));
      await services.queue.clearLocalAccountData(account: pubkey);
      await services.queue.clearLocalAccountData(
        account: WrapKeys.openAccountOf(pubkey),
      );
      await deleteStore(_storeName);
    }
    return left ?? const [];
  }
}
