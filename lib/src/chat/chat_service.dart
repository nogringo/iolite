import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:collection/collection.dart'
    show IterableExtension, IterableIntegerExtension, ListExtensions, groupBy;
import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../blossom_uploads.dart';
import '../cashu_tokens.dart';
import '../config.dart';
import '../data_keys/data_deletions.dart';
import '../data_keys/data_events.dart';
import '../data_keys/data_key_list.dart';
import '../data_keys/data_outbox.dart';
import '../data_keys/data_relay_checks.dart';
import '../data_keys/data_signers.dart';
import '../delays.dart';
import '../deletions.dart';
import '../publish_refusals.dart';
import '../storage/local_file.dart';
import '../wrap_work.dart';
import 'cashu_checks.dart';
import 'chat_file_exception.dart';
import 'chat_store.dart';
import 'data_state.dart';
import 'deliveries.dart';
import 'file_cipher.dart';
import 'file_copies.dart';
import 'file_downloads.dart';
import 'file_servers.dart';
import 'file_transfer.dart';
import 'file_uploads.dart';
import 'identity_relays.dart';
import 'message_index.dart';
import 'message_relays.dart';
import 'models.dart';
import 'new_recipient_relays.dart';
import 'pending_file.dart';
import 'pending_files.dart';
import 'picked_schedulers.dart';
import 'recipient_relays.dart';
import 'relay_histories.dart';
import 'relay_silences.dart';
import 'scheduled.dart';
import 'scheduler_client.dart';
import 'scheduler_directory.dart';
import 'wrap_keys.dart';

export 'chat_file_exception.dart';

/// NIP-02: the people an identity follows.
const kFollowListKind = 3;

/// A rumor wrapped for each of its recipients, and copied under each data key.
typedef _Wrapped = ({
  Nip01Event rumor,
  List<(String recipient, KeyedWrap wrap)> wraps,
  List<Nip01Event> copies,
});

/// The message a gift wrap holds, and whether this device just got it.
typedef ReceivedMessage = ({ChatMessage message, bool isNew});

/// NIP-17 messages of one identity, with everything the user writes for
/// themselves kept under the data keys of the `dm` scope.
class ChatService extends ChangeNotifier {
  final NostrSigner identity;
  final DataSigners dataSigners;
  final GiftWrap giftWrap;
  final RelayManager relayManager;
  final RelayReqs reqs;
  final RelayPublishes publishes;
  final LocalSignerFactory signerFactory;
  final PublishQueue queue;
  final WrapKeys wrapKeys;
  final DmRelaysFetcher dmRelaysFetcher;
  final Blossom blossom;
  final BlossomServersFetcher blossomServers;

  /// Finds who the identity follows (kind 3), null where it does not matter.
  final ReplaceableFetcher? followsFetcher;

  /// Finds where people receive the files sent to them (kind 11708), null to
  /// send every file by link.
  final ReplaceableFetcher? inboxServersFetcher;

  /// Where a file goes when the identity lists no Blossom server, unless it is
  /// sent later: it keeps files four weeks. Null to go to
  /// [defaultFileServers] at once.
  final String? proposedFileServer;

  /// Where a file goes when the identity lists no Blossom server, and
  /// [proposedFileServer] does not take it.
  final List<String> defaultFileServers;

  /// Where the copy of a file goes when too few of the others take it.
  final List<String> spareFileServers;

  /// For the mints of Cashu, and for what dostr_blossom does not ask a file
  /// server. Null to make one, closed with this.
  final http.Client? httpClient;
  http.Client? _ownHttpClient;
  late final _client = httpClient ?? (_ownHttpClient = http.Client());
  late final _fileRequests = FileServerRequests(_client);
  late final _cashuChecks = CashuChecks(
    client: _client,
    store: store,
    onChanged: _changed,
    closed: _closeAsked.future,
  );
  final ChatStore store;

  /// Where the data keys keep what they sign: the relays that their own relay
  /// lists name (NIP-65).
  late final outbox = DataOutbox(
    store: store.store,
    queue: queue,
    account: me,
    keys: () => list.trustedPubkeysOf(kDmScope),
    onChanged: _changed,
    onTaken: _subscribe,
  );

  late final _dataRelayChecks = DataRelayChecks(
    reqs: reqs,
    store: store.store,
    outbox: outbox,
    signerOf: dataSigners.signerOf,
    every: delays.dataRelayCheck,
    onChanged: _changed,
  );

  late final _silences = RelaySilences(
    store: store,
    patience: delays.silentRelay,
    patienceForAll: delays.silentRelays,
    onChanged: _changed,
  );

  /// Whether other devices reach a relay too, see [RelayHistories].
  final bool Function(RelayUrl relay) isPublic;

  late final deliveries = Deliveries(
    store: store.store,
    queue: queue,
    account: me,
    patience: delays.delivery,
    onChanged: _changed,
    onUnanswered: () => _newRelays.look(),
  );

  late final NewRecipientRelays _newRelays = NewRecipientRelays(
    deliveries: deliveries,
    queue: queue,
    wrapKeys: wrapKeys,
    account: me,
    openTo: relaysOpenTo,
    find: (pubkeys) => _recipients.find(pubkeys, refresh: true),
    every: delays.newRelays,
    closed: _closeAsked.future,
    isClosing: () => _closing,
    writing: _writing,
  );

  late final _fileCopies = FileCopies(
    store: store,
    requests: _fileRequests,
    me: me,
    servers: _uploads.copyServers,
    openServers: _uploads.openServers,
    copies: () => {
      for (final header in _copiedHeaders()) header.id: _fileCopyOf(header.id)!,
    },
    uncopied: _uncopiedFiles,
    holds: holds,
    seal: _sealFile,
    upload: _uploads.uploadCopy,
    save: _saveCopy,
    every: delays.fileCheck,
    patience: delays.silentRelay,
  );
  Timer? _fileCopyTimer;

  /// Those under way, which [close] stops.
  final _transfers = FileTransfers();

  late final _uploads = FileUploads(
    store: store,
    blossom: blossom,
    blossomServers: blossomServers,
    signerFactory: signerFactory,
    inboxServersFetcher: inboxServersFetcher,
    me: me,
    proposedFileServer: proposedFileServer,
    defaultFileServers: defaultFileServers,
    spareFileServers: spareFileServers,
    writableKeys: () => writableKeys,
    dataKeysHere: () => _dataKeysHere,
    closed: _closeAsked.future,
    isStarted: () => _started,
    isClosing: () => _closing,
    isDisposed: () => _disposed,
    writing: _writing,
    onChanged: _changed,
  );

  late final _downloads = FileDownloads(
    store: store,
    blossom: blossom,
    blossomServers: blossomServers,
    requests: _fileRequests,
    signerFactory: signerFactory,
    identity: identity,
    transfers: _transfers,
    inboxServersOf: _uploads.inboxServersOf,
    fileKeyOf: (id) => _fileKeys[id],
    findCopy: _findFileCopy,
    hasCopy: (id) => _fileCopyOf(id) != null,
    holds: holds,
    isScheduled: (id) => scheduled.has(id),
    onKept: _copyFilesLater,
    writing: _writing,
    isClosing: () => _closing,
  );

  late final _pendingFiles = PendingFiles(
    store: store,
    uploads: _uploads,
    downloads: _downloads,
    transfers: _transfers,
    me: me,
    sendMessage: _sendMessage,
    canWrite: () => canWrite,
    onPending: conversationWith,
    onChanged: _changed,
    isClosing: () => _closing,
    isDisposed: () => _disposed,
  );

  /// Where the messages to send later are left, unless the user picked
  /// others.
  final Scheduler defaultScheduler;

  late final _schedulerClient = SchedulerClient(
    relayManager: relayManager,
    reqs: reqs,
    publishes: publishes,
    signerFactory: signerFactory,
    timeout: delays.scheduler,
    grace: delays.otherSchedulers,
  );

  late final schedulerDirectory = SchedulerDirectory(
    _schedulerClient,
    indexers: schedulerIndexers,
  );

  late final _pickedSchedulers = PickedSchedulers(
    state: _state,
    defaultScheduler: defaultScheduler,
    directory: schedulerDirectory,
    canWrite: () => canWrite,
    isClosing: () => _closing,
  );

  /// Where the schedulers are looked for, null for the usual relays.
  final List<RelayUrl>? schedulerIndexers;

  /// The longest the copy of what the identity opened waits for those of the
  /// other devices, see [_toCopy].
  final Duration copyWait;
  final Delays delays;

  /// Where a report goes when the identity has no relay list.
  final List<String> fallbacks;

  /// The proof of work of each gift wrap, in bits.
  final int wrapWork;

  late final scheduled = ScheduledMessages(
    store: store,
    queue: queue,
    client: _schedulerClient,
    account: me,
    onOut: (scheduled) => _writing(_keepOut(scheduled)),
    onArrived: (scheduled) async {
      // its copies are followed since it was scheduled
      if (scheduled.message.isNote) return;
      await deliveries.noteArrival(scheduled.id);
    },
    onWithdrawn: (scheduled) => _writing(_forgetWithdrawn(scheduled)),
    onChanged: _changed,
  );

  late final _recipients = RecipientRelays(
    reqs: reqs,
    fetcher: dmRelaysFetcher,
    me: me,
    isStranger: isStranger,
    onChanged: _changed,
  );

  DataKeyList list;
  var _started = false;
  Future<void> _opening = Future.value();
  var _closing = false;
  Future<void> _filling = Future.value();

  final _closeAsked = Completer<void>();

  late final _relays = IdentityRelays(
    identity: identity,
    store: store,
    reqs: reqs,
    queue: queue,
    fetcher: dmRelaysFetcher,
    closed: _closeAsked.future,
    isClosing: () => _closing,
    writing: _writing,
    onLookedUp: _onRelaysLookedUp,
  );

  late final _histories = RelayHistories(
    relayManager: relayManager,
    reqs: reqs,
    store: store,
    identity: identity,
    silences: _silences,
    wrapRelays: () => wrapRelays,
    messageRelays: () => identityRelays,
    dataRelays: () => dataRelays,
    dataPubkeys: () => list.trustedPubkeysOf(kDmScope),
    signerOf: dataSigners.signerOf,
    isPublic: isPublic,
    onEvent: _receive,
    onMessagesRead: _onMessagesRead,
    onDataRead: _onDataRead,
    onChanged: _changed,
    writing: _writing,
    isClosing: () => _closing,
  );

  /// Where the gift wraps of the identity are read and deleted.
  List<RelayUrl> get wrapRelays => _relays.wrapRelays;

  final _conversations = <String, Conversation>{};
  final _index = MessageIndex();

  /// Those that were read: the latest of each conversation, then what came
  /// before as the user goes back.
  final _messages = <String, ChatMessage>{};

  /// Those that messages of [_messages] quote from further back.
  final _quoted = <String, ChatMessage>{};

  /// Those quoted that did not come yet.
  final _awaited = <String>{};

  /// Those on their way to the store.
  final _unsaved = <String, ChatMessage>{};

  /// The conversations being read back, by id.
  final _readingBack = <String, Future<void>>{};

  /// The event that holds the copy of a sent message or reaction under each
  /// data key, by rumor id.
  final _copies = <String, Map<String, String>>{};

  /// When this device last sent something, in milliseconds: what it sends
  /// next comes later, also within the same millisecond.
  var _lastSentAt = 0;
  final _knownEvents = <String>{};

  /// Those being opened.
  final _receiving = <String, Future<void>>{};

  /// The rumor each opened gift wrap holds, by their ids.
  final _rumorIn = <String, String>{};

  /// What the identity opened that the data keys have yet to copy, as the
  /// content of the copy, by rumor id.
  final _uncopied = <String, Map<String, Object?>>{};
  Timer? _copyTimer;

  /// Those of the store that no signer opened yet, by id.
  final _unopened = <String>{};
  late final _deletions = DataDeletions(
    outbox: outbox,
    queue: queue,
    account: me,
    signerOf: dataSigners.signerOf,
    wait: delays.deletion,
    isClosed: () => _disposed,
  );

  late final _state = DataState(
    store: store,
    outbox: outbox,
    deletions: _deletions,
    keys: () => writableKeys,
    publish: _publishData,
    wait: delays.state,
    onSet: _onStateSet,
    onReplaced: _onStateReplaced,
    isClosed: () => _disposed,
  );
  StateEntry? _blockedEntry;
  Set<String> _blocked = const {};

  /// The private key that uploaded the file of a message the user sent, when
  /// it was made for that file, by rumor id.
  final _fileKeys = <String, String>{};

  Set<String> _follows = const {};
  StreamSubscription<Nip01Event>? _followsFound;

  /// The members of the conversations the user takes part in, null until it is
  /// asked for.
  Set<String>? _contacts;

  /// What is on its way to the store, which closes after [close].
  final _writes = <Future<void>>{};
  Timer? _expiryTimer;
  Timer? _unmuteTimer;
  Timer? _notifyTimer;
  bool _disposed = false;

  ChatService({
    required this.identity,
    required this.dataSigners,
    required this.giftWrap,
    required this.relayManager,
    required this.reqs,
    required this.publishes,
    required this.signerFactory,
    required this.queue,
    required this.wrapKeys,
    required this.dmRelaysFetcher,
    required this.blossom,
    required this.blossomServers,
    this.followsFetcher,
    this.inboxServersFetcher,
    String? proposedFileServer,
    this.defaultFileServers = defaultBlossomServers,
    this.spareFileServers = otherBlossomServers,
    this.httpClient,
    required this.store,
    required this.list,
    List<RelayUrl> dataRelays = const [],
    Scheduler? defaultScheduler,
    this.schedulerIndexers,
    this.copyWait = const Duration(minutes: 1),
    this.delays = const Delays(),
    this.isPublic = isPublicRelay,
    this.fallbacks = fallbackRelays,
    this.wrapWork = kWrapWork,
  }) : defaultScheduler = defaultScheduler ?? proposedScheduler,
       proposedFileServer =
           proposedFileServer ?? (fileServer == '' ? null : fileServer) {
    outbox.relays = dataRelays;
  }

  String get me => identity.publicKey;

  /// [identity], for what nothing on this device should keep.
  NostrSigner get uncachedIdentity => _uncached(identity);

  /// False once relays answered that the identity has no kind 10050, and iolite
  /// is not about to publish one.
  bool get hasDmRelays => _relays.hasList || _relays.isSettling;

  List<RelayUrl> get identityRelays => _relays.messageRelays;

  /// What each message relay that does not serve the identity said.
  Map<RelayUrl, String> get messageRelayRefusals => {
    for (final relay in identityRelays)
      relay: ?_histories.messageRefusalOf(relay),
  };

  /// The message relays that stopped answering for good.
  Set<RelayUrl> get goneMessageRelays => _silences.goneAmong(identityRelays);

  bool servesIdentity(RelayUrl relay) => _histories.serves(relay);

  /// Where the data is kept. Empty while it is not known: what the data keys
  /// sign then waits on this device.
  List<RelayUrl> get dataRelays => outbox.relays;

  /// What each data relay that refuses a data key said.
  Map<RelayUrl, String> get dataRelayRefusals => {
    for (final relay in dataRelays)
      relay: ?(outbox.refusalOf(relay) ?? _histories.dataRefusalOf(relay)),
  };

  /// The data relays that do not keep what they take.
  Set<RelayUrl> get forgetfulDataRelays => _dataRelayChecks.forgetful;

  /// The data relays that stopped answering for good.
  Set<RelayUrl> get goneDataRelays => _silences.goneAmong(dataRelays);

  /// What the mint of [token] said of it, null when it was not asked.
  CashuCheck? cashuCheckOf(CashuToken token) => _cashuChecks.of(token);

  /// Asks the mint of [token] whether it was claimed.
  Future<void> checkCashu(CashuToken token) =>
      _writing(_cashuChecks.check(token));

  /// The servers the identity lists that refuse the files it sends, since these
  /// are encrypted.
  Set<String> get refusingFileServers => _uploads.refusing;

  /// Whether [server] takes a file from this device. It is sent one.
  Future<bool> takesFiles(String server) => _uploads.takesFiles(server);

  /// Puts the files where [list] says, a kind 10063 that the identity just
  /// published or read.
  void useFileServers(Nip01Event? list) => _uploads.useServers(list);

  /// The active `dm` keys this device can sign with.
  List<NostrSigner> get writableKeys => [
    for (final key in list.activeKeysOf(kDmScope))
      ?dataSigners.signerOf(key.pubkey),
  ];

  /// The `dm` keys of the list this device cannot reach.
  List<DataKey> get unreachableKeys => [
    for (final key in list.keysOf(kDmScope))
      if (!dataSigners.has(key.pubkey)) key,
  ];

  bool get canWrite => writableKeys.isNotEmpty;

  /// Whether its session ends: nothing more goes out.
  bool get isClosing => _closing;

  /// The conversations with something to show, the latest first. Those where
  /// everyone else is blocked are left out. Some are from strangers, see
  /// [isRequest].
  List<Conversation> get conversations {
    final latest = <Conversation, int>{
      for (final conversation in _conversations.values)
        if (!everyoneBlocked(conversation))
          conversation:
              ?_lastHeaderOf(conversation)?.createdAt ??
              pendingFilesOf(conversation).lastOrNull?.createdAt ??
              nextIn(conversation)?.at,
    };
    return latest.keys.toList()
      ..sort((a, b) => latest[b]!.compareTo(latest[a]!));
  }

  /// Whether the user wrote in [conversation] or accepted it.
  bool isAccepted(Conversation conversation) =>
      _settingsOf(conversation.id)[kAccepted] == true ||
      conversation.senders.contains(me) ||
      pendingFilesOf(conversation).isNotEmpty ||
      nextIn(conversation) != null;

  /// Whether [conversation] comes from strangers: the user has no part in it,
  /// and neither follows nor talks to anyone who wrote there.
  bool isRequest(Conversation conversation) {
    final senders = conversation.senders.whereNot(isBlocked);
    if (senders.isEmpty || isAccepted(conversation)) return false;
    final contacts = _contactsNow;
    return !senders.any(
      (sender) => contacts.contains(sender) || _follows.contains(sender),
    );
  }

  Set<String> get _contactsNow => _contacts ??= {
    for (final conversation in _conversations.values)
      if (isAccepted(conversation)) ...conversation.othersThan(me),
  };

  /// Who the user follows, as their list says it: any client wrote there.
  Set<String> get follows => _follows;

  /// Those whose messages are no requests: who the user talks to or follows.
  Set<String> get known => {..._contactsNow, ..._follows};

  /// Whether [pubkey] came to the user, who neither talks to them nor follows
  /// them. Nobody the user looks up is one.
  bool isStranger(String pubkey) {
    if (pubkey == me ||
        _contactsNow.contains(pubkey) ||
        _follows.contains(pubkey)) {
      return false;
    }
    // nothing may be left of what a blocked account wrote in a past session
    return isBlocked(pubkey) ||
        _conversations.values.any(
          (conversation) =>
              conversation.wasWritten &&
              conversation.participants.contains(pubkey),
        );
  }

  /// Puts [conversation] with those the user takes part in.
  void accept(Conversation conversation) {
    _state.setSetting(settingsOf(conversation.id), {kAccepted: true});
    _copyFilesLater();
  }

  /// Accepts those of [conversations] where the last message of the user just
  /// left: they would look like those of strangers.
  void _keepAccepted(Iterable<Conversation> conversations) {
    if (!canWrite) return;
    conversations.whereNot(isAccepted).forEach(accept);
  }

  Conversation conversationWith(Set<String> others) {
    final participants = {me, ...others};
    final id = conversationIdOf(participants);
    return _conversations.putIfAbsent(id, () => Conversation(id, participants));
  }

  Conversation? conversationById(String? id) => _conversations[id];

  /// The conversation with [pubkey] and nobody else, when there is something
  /// in it, hidden or not.
  Conversation? heldWith(String pubkey) {
    final conversation = _conversations[conversationIdOf({me, pubkey})];
    if (conversation == null) return null;
    final isEmpty =
        conversation.headers.isEmpty &&
        pendingFilesOf(conversation).isEmpty &&
        nextIn(conversation) == null;
    return isEmpty ? null : conversation;
  }

  /// Up to where the user read [conversation], as [MessageHeader.order] gives
  /// it: up to its marker, or to what they saw before they last wrote, maybe
  /// from another client. With [marker] and [until], up to where they had at
  /// [until], when their marker was at [marker].
  int readAt(Conversation conversation, {int? marker, int? until}) {
    var at = marker ?? markerOf(conversation);
    for (final header in conversation.headers.reversed) {
      if (header.order <= at) break;
      if (header.sender != me) continue;
      if (until == null || header.time <= until) {
        at = max(at, _seenBefore(header));
      }
    }
    return at;
  }

  /// Up to where the sender of [header] had read. Other clients do not say it:
  /// all that goes before counts.
  int _seenBefore(MessageHeader header) {
    if (header.followsNothing) return 0;
    final after = header.after;
    if (after == null) return header.order;
    return _index[_index.heldIdOf(after)]?.order ??
        header.afterAt ??
        header.order;
  }

  /// The marker of [conversation], which any device of the user moves forward.
  int markerOf(Conversation conversation) =>
      readUpToIn(_state[readMarkerOf(conversation.id)]?.content);

  /// Where [message] goes in its conversation, see [MessageHeader.order].
  int orderOf(ChatMessage message) => _index[message.id]?.order ?? message.time;

  int unreadOf(Conversation conversation) =>
      receivedAfter(readAt(conversation), conversation).length;

  /// The first message of [conversation] that who had read it up to [readAt]
  /// had not, null when they had read all of it.
  MessageHeader? firstUnreadOf(
    Conversation conversation, {
    required int readAt,
  }) => receivedAfter(readAt, conversation).lastOrNull;

  /// The messages of the others whose [MessageHeader.order] is after [at], the
  /// latest first.
  Iterable<MessageHeader> receivedAfter(int at, Conversation conversation) =>
      conversation.headers.reversed
          .takeWhile((header) => header.order > at)
          .where((header) => header.sender != me && !isBlocked(header.sender));

  /// The accounts whose messages are hidden.
  Set<String> get blocked {
    final entry = _state[kBlockedState];
    if (!identical(entry, _blockedEntry)) {
      _blockedEntry = entry;
      _blocked = blockedOf(entry?.content);
    }
    return _blocked;
  }

  bool isBlocked(String pubkey) => blocked.contains(pubkey);

  /// The name the user gave [pubkey], which they alone see. Null without one.
  String? nameGivenTo(String pubkey) {
    final name = settingsIn(_state[personOf(pubkey)]?.content)[kGivenName];
    return name is String && name.isNotEmpty ? name : null;
  }

  /// What the user wrote down about [pubkey], which they alone see.
  String noteOn(String pubkey) =>
      switch (settingsIn(_state[personOf(pubkey)]?.content)[kPersonNote]) {
        final String note => note,
        _ => '',
      };

  /// The relays that the user lets know that they write to [pubkey].
  Set<RelayUrl> relaysOpenTo(String pubkey) =>
      relayUrlsIn(settingsIn(_state[personOf(pubkey)]?.content)[kOpenTo]);

  /// Those the user gave a name.
  List<String> get named => [
    for (final state in _state.names)
      if (pubkeyOfPerson(state) case final pubkey?
          when nameGivenTo(pubkey) != null)
        pubkey,
  ];

  bool everyoneBlocked(Conversation conversation) =>
      conversation.othersThan(me).every(isBlocked);

  /// The messages of [conversation] that were read, from accounts that are not
  /// blocked. [readOlder] gives more of them.
  List<ChatMessage> messagesOf(Conversation conversation) {
    final blocked = this.blocked;
    if (blocked.isEmpty) return conversation.messages;
    return [
      for (final message in conversation.messages)
        if (!blocked.contains(message.sender)) message,
    ];
  }

  ChatMessage? lastOf(Conversation conversation) =>
      _messages[_lastHeaderOf(conversation)?.id];

  MessageHeader? _lastHeaderOf(Conversation conversation) => conversation
      .headers
      .reversed
      .where((header) => !isBlocked(header.sender))
      .firstOrNull;

  /// Whether this device still has the message [id], read or not.
  bool holds(String id) => _index.holds(id);

  bool isRead(String id) => _messages.containsKey(id);

  bool get hasUnreadBack => _messages.length < _index.length;

  /// Who reacted to [message], by emoji, the first given first. Only a
  /// member of the conversation that is not blocked counts, once per emoji.
  Map<String, Set<String>> reactionsOf(ChatMessage message) {
    final reactions = _reactionsToAll(message);
    if (reactions.isEmpty) return const {};
    final blocked = this.blocked;
    final oldestFirst = reactions.toList()
      ..sort((a, b) {
        final byTime = timeOf(a.rumor).compareTo(timeOf(b.rumor));
        return byTime != 0 ? byTime : a.id.compareTo(b.id);
      });
    final byEmoji = <String, Set<String>>{};
    for (final reaction in oldestFirst) {
      final sender = reaction.sender;
      if (!message.participants.contains(sender)) continue;
      if (blocked.contains(sender)) continue;
      byEmoji.putIfAbsent(reaction.emoji, () => {}).add(sender);
    }
    return byEmoji;
  }

  /// NIP-30: the image a reaction to [message] that [reactionsOf] counts
  /// gives for [emoji], null when it is no custom emoji.
  Uri? imageOf(ChatMessage message, String emoji) {
    final blocked = this.blocked;
    return _reactionsToAll(message)
        .where(
          (reaction) =>
              reaction.emoji == emoji &&
              message.participants.contains(reaction.sender) &&
              !blocked.contains(reaction.sender),
        )
        .map((reaction) => reaction.image)
        .nonNulls
        .firstOrNull;
  }

  /// Those to [message] and to the versions it took the place of.
  List<Reaction> _reactionsToAll(ChatMessage message) =>
      _index.reactionsTo(message.id, message.sender);

  /// The message [message] answers or cites, when this device holds it.
  /// Anyone can name an id: one of another conversation does not count, and
  /// one of a blocked account stays hidden.
  ChatMessage? repliedTo(ChatMessage message) => _answeredBy(message)?.$2;

  /// The id [message] names the message it is shown with by, on this device
  /// or not.
  String? _quotedBy(ChatMessage message) =>
      _answeredBy(message)?.$1 ?? message.replyTo;

  /// The message [message] answers or cites, as it names it and as it is now.
  (String, ChatMessage)? _answeredBy(ChatMessage message) {
    for (final id in [?message.replyTo, ...message.cited]) {
      if (_shownIn(message.conversationId, id) case final answered?) {
        return (id, answered);
      }
    }
    return null;
  }

  /// The message [id] as it is now, when it is one of [conversationId] that
  /// was read and that its sender shows.
  ChatMessage? _shownIn(String conversationId, String id) {
    final held = _index.heldIdOf(id);
    final message = held == null ? null : _messages[held] ?? _quoted[held];
    return message == null ||
            message.conversationId != conversationId ||
            isBlocked(message.sender)
        ? null
        : message;
  }

  /// What [message] says, without the address of the message it is shown
  /// with.
  String textOf(ChatMessage message) =>
      message.contentWithout(_quotedBy(message));

  /// Whether [message] took the place of a version its author edited.
  bool isEdited(ChatMessage message) =>
      _index.versionsOf(message.id, message.sender).length > 1;

  bool isGroup(Conversation conversation) =>
      conversation.othersThan(me).length > 1;

  /// Those of [conversation] whom no relay takes messages for, see
  /// [lookUpMessageRelays]. Nothing is sent to them. Unknown until
  /// [findMessageRelays] ran, and while no relay answers.
  Set<String> unreachableIn(Conversation conversation) =>
      _recipients.unreachableAmong(conversation.othersThan(me));

  /// Those of [conversation] who have no kind 10050, and whose messages go to
  /// the relays of their kind 10002, where they may not look. Known when
  /// [unreachableIn] is.
  Set<String> unannouncedIn(Conversation conversation) =>
      _recipients.unannouncedAmong(conversation.othersThan(me));

  /// False when nobody would get a message sent to [conversation].
  bool canReach(Conversation conversation) =>
      _recipients.reachesAny(conversation.othersThan(me));

  /// Finds out where [pubkeys] receive messages, and which of them say it.
  /// With [refresh], the relays are asked again even if they just answered.
  Future<void> findMessageRelays(Set<String> pubkeys, {bool refresh = false}) =>
      _recipients.find(pubkeys, refresh: refresh);

  /// NIP-17: the newest `subject` names the conversation. Only a group has a
  /// name: between two people, the other could pass for someone else.
  String? subjectOf(Conversation conversation) =>
      _subjectIn(conversation, conversation.headers.length);

  /// The name [conversation] had before the messages that were read.
  String? subjectBefore(Conversation conversation) =>
      _subjectIn(conversation, conversation.readFrom);

  /// The name the first [count] messages of [conversation] gave it.
  String? _subjectIn(Conversation conversation, int count) {
    if (!isGroup(conversation)) return null;
    for (var at = count - 1; at >= 0; at--) {
      final MessageHeader(:sender, :subject) = conversation.headers[at];
      if (subject == null || isBlocked(sender)) continue;
      return subject.isEmpty ? null : subject;
    }
    return null;
  }

  String draft(String conversationId) =>
      _state[draftOf(conversationId)]?.content ?? '';

  /// The message the draft of [conversationId] answers.
  ChatMessage? draftReply(String conversationId) {
    final id = _state[draftReplyOf(conversationId)]?.content ?? '';
    return id.isEmpty ? null : _shownIn(conversationId, id);
  }

  Map<String, Object?> _settingsOf(String conversationId) =>
      settingsIn(_state[settingsOf(conversationId)]?.content);

  /// The seconds after which what the user sends to a conversation
  /// disappears, 0 when it stays.
  int disappearAfter(String conversationId) {
    final seconds = _settingsOf(conversationId)[kDisappearAfter];
    return seconds is int && seconds > 0 ? seconds : 0;
  }

  /// Whether [conversation] stays at the top of the list.
  bool isPinned(Conversation conversation) =>
      _settingsOf(conversation.id)[kPinned] == true;

  /// Whether the notifications of [conversationId] are silent now.
  bool isMuted(String conversationId) =>
      switch (_settingsOf(conversationId)[kMuted]) {
        true => true,
        final num until => until > _now(),
        _ => false,
      };

  /// When the notifications of [conversationId] ring again, in seconds. Null
  /// when they are not silent, or silent for good.
  int? mutedUntil(String conversationId) =>
      switch (_settingsOf(conversationId)[kMuted]) {
        final num until when until > _now() => until.toInt(),
        _ => null,
      };

  /// Whether [conversation] is out of the list: the user archived it, and no
  /// message came since, or it is muted and stays there whatever comes.
  bool isArchived(Conversation conversation) {
    final since = _settingsOf(conversation.id)[kArchived];
    if (since is! num) return false;
    if (isMuted(conversation.id)) return true;
    return (_lastHeaderOf(conversation)?.order ?? 0) <= since;
  }

  void setPinned(Conversation conversation, bool pinned) =>
      _setSettings(conversation.id, {kPinned: pinned ? true : null});

  /// Silences the notifications of [conversationId] for [duration], or for
  /// good when it is null.
  void mute(String conversationId, {Duration? duration}) => _setSettings(
    conversationId,
    {kMuted: duration == null ? true : _now() + duration.inSeconds},
  );

  void unmute(String conversationId) =>
      _setSettings(conversationId, {kMuted: null});

  /// Takes [conversation] out of the list, and out of the pinned ones, until
  /// a message comes. Puts it back when [archived] is false.
  void setArchived(Conversation conversation, bool archived) =>
      _setSettings(conversation.id, {
        kArchived: archived ? _lastHeaderOf(conversation)?.order ?? 0 : null,
        if (archived) kPinned: null,
      });

  /// Ends once the conversations are out of the store.
  Future<void> get opened => _opening;

  Future<void> start() async {
    await (_opening = _openStore());
    if (_closing) return;
    _scheduleExpiry();
    _started = true;
    _scheduleUnmute();
    scheduled.start();
    unawaited(_fillDataRelays());
    if (wrapRelays.isNotEmpty) _subscribe();
    unawaited(_relays.register());
    _changed();
    unawaited(_openLeftovers());
    unawaited(_sweepFiles());
    unawaited(_pendingFiles.sendWaiting());
    await _relays.lookUp();
  }

  Future<void> _sweepFiles() async {
    try {
      await store.sweepFiles(
        hasMessage: (id) => holds(id) || scheduled.has(id),
        isPending: _pendingFiles.has,
      );
    } on LocalFileException {
      // the next launch tries again
    }
  }

  /// Opens the store alone, for the time of a push: no relay is asked.
  Future<void> openQuietly() => _opening = _openStore();

  /// Opens [wrap], which a push brought. Null when it holds no message, or was
  /// not opened, see [isUnopened].
  Future<ReceivedMessage?> receive(Nip01Event wrap) async {
    final isNew = !_knownEvents.contains(wrap.id);
    await _receive(wrap);
    final message = _messages[_rumorIn[wrap.id]];
    return message == null ? null : (message: message, isNew: isNew);
  }

  /// Whether the signer did not open the gift wrap [id], which waits for the
  /// next launch.
  bool isUnopened(String id) => _unopened.contains(id);

  /// Takes out of the store what the chat keeps there.
  Future<void> _openStore() async {
    await outbox.open();
    await _dataRelayChecks.open();
    await _fileCopies.open();
    await _uploads.open();
    await _silences.open();
    await _cashuChecks.open();
    for (final MapEntry(key: eventId, value: rumorId)
        in (await store.knownEvents()).entries) {
      _knownEvents.add(eventId);
      if (rumorId.isNotEmpty) _rumorIn[eventId] = rumorId;
    }
    _follows = await store.follows();
    await _pendingFiles.open();
    if (_knownEvents.isEmpty) await store.markCacheClean();
    await _state.open();
    _copies.addAll(await store.copies());
    _fileKeys.addAll(await store.fileKeys());
    _uncopied.addAll(await store.uncopied());
    _index.addDeleted(await store.deletions());
    (await store.edits()).forEach((deletion, into) {
      final at = deletion.indexOf(':');
      _index.noteEdit(
        deletion.substring(0, at),
        deletion.substring(at + 1),
        into,
      );
    });
    for (final rumor in await store.reactions()) {
      final reaction = Reaction.tryFromRumor(rumor);
      if (reaction != null) _index.addReaction(reaction);
    }
    await _openMessages();
    final notes = conversationIdOf({me});
    final laterNotes = {
      for (final entry in await store.scheduled())
        if (entry.message.isNote) entry.id,
    };
    await deliveries.open(
      isKept: (id) => holds(id) || laterNotes.contains(id),
      isNote: (id) =>
          _index[id]?.conversationId == notes || laterNotes.contains(id),
      last: {
        for (final conversation in _conversations.values)
          ?conversation.headers.lastWhereOrNull((h) => h.sender == me)?.id,
        ...laterNotes,
      },
    );
    await scheduled.open();
    for (final entry in scheduled.waiting) {
      conversationWith({...entry.message.participants}..remove(me));
    }
    await _relays.open();
  }

  static const _pageSize = 50;

  /// How many messages are read at launch, over all the conversations.
  static const _readAtLaunch = 500;

  /// Takes the headers of every message out of the store, and reads the
  /// latest ones, with at least the one each conversation shows in the list.
  Future<void> _openMessages() async {
    final gone = <MessageHeader>[];
    final kept = <MessageHeader>[];
    for (final header in await store.headers()) {
      final isGone =
          _isPast(header.expiresAt) || _index.isGone(header.id, header.sender);
      (isGone ? gone : kept).add(header);
    }
    // those that came meanwhile are held already
    final stored = kept.whereNot((header) => holds(header.id)).toList()
      ..sort((a, b) => a.time.compareTo(b.time));
    stored.forEach(_index.hold);
    _index.place(stored, fresh: true);
    stored.sort((a, b) => b.compareTo(a));
    final conversations = groupBy(stored, (header) => header.conversationId);
    final latest = stored.take(_readAtLaunch).toSet();
    for (final headers in conversations.values) {
      for (final header in headers) {
        latest.add(header);
        if (!isBlocked(header.sender)) break;
      }
    }
    final read = await _bodiesOf(latest);
    if (_disposed) return;
    conversations.forEach((id, headers) {
      final message = headers.map((header) => read[header.id]).nonNulls;
      if (message.isEmpty) return headers.forEach(_index.unhold);
      final conversation = _conversations.putIfAbsent(
        id,
        () => Conversation(id, message.first.participants),
      );
      conversation.addHeaders(headers);
      _keepRead(conversation.readBack(read));
    });
    await _readQuotedBy(_messages.values.toList());
    await _readDraftReplies(_state.names);
    if (gone.isNotEmpty) await _clear(gone);
  }

  /// Takes out of the store what left while the app was closed.
  Future<void> _clear(List<MessageHeader> gone) async {
    final messages = await _bodiesOf(gone);
    if (_disposed) return;
    final accepted = {
      for (final message in messages.values)
        if (message.sender == me)
          conversationWith({...message.participants}..remove(me)),
    };
    final ids = [for (final header in gone) header.id];
    final reactions = <String>[];
    for (final header in gone) {
      _forgetCopies(header.id);
      if (_index.isEdited(header.id, header.sender)) continue;
      reactions.addAll(_forgetReactionsTo(header.id, header.sender));
    }
    await store.deleteMessages(ids);
    await store.deleteReactions(reactions);
    ids.forEach(_forgetFileCopy);
    unawaited(
      _deleteFiles(messages.values.whereNot((m) => _index.isRemoved(m.id))),
    );
    _keepAccepted(accepted);
  }

  /// The messages of [headers] by id, those that were not read yet from the
  /// store.
  Future<Map<String, ChatMessage>> _bodiesOf(
    Iterable<MessageHeader> headers,
  ) async {
    final found = <String, ChatMessage>{};
    final stored = <String, MessageHeader>{};
    for (final header in headers) {
      final id = header.id;
      final message = _messages[id] ?? _quoted[id] ?? _unsaved[id];
      message == null ? stored[id] = header : found[id] = message;
    }
    if (stored.isEmpty) return found;
    (await store.messagesOf(stored.keys)).forEach((id, rumor) {
      found[id] = ChatMessage.fromRumor(
        rumor,
        expiresAt: stored[id]!.expiresAt,
      );
    });
    return found;
  }

  /// Sorts the conversations [ids] again once messages moved there. The
  /// latest stay read: one that moved among them is read now.
  Future<void> _resort(Iterable<String> ids) async {
    for (final id in ids) {
      final conversation = _conversations[id];
      if (conversation == null) continue;
      final joining = [
        for (final id in conversation.unreadOnceSorted()) ?_index[id],
      ];
      final read = joining.isEmpty
          ? const <String, ChatMessage>{}
          : await _bodiesOf(joining);
      for (final message in conversation.resort(read)) {
        _messages.remove(message.id);
      }
      _keepRead(conversation.messages);
    }
    if (ids.isNotEmpty) _changed();
  }

  /// Places again those that follow [headers], which moved or left.
  Future<void> _moveFollowersOf(Iterable<MessageHeader> headers) => _resort(
    _index.place([
      for (final header in headers) ..._index.followersOf(header),
    ], fresh: false),
  );

  void _keepRead(Iterable<ChatMessage> messages) {
    for (final message in messages) {
      _messages[message.id] = message;
      _quoted.remove(message.id);
    }
  }

  /// Reads the messages that come right before those of [conversation] read so
  /// far.
  Future<void> readOlder(Conversation conversation, {int count = _pageSize}) {
    if (_disposed || conversation.isWhole) return Future.value();
    return _readingBack[conversation.id] ??=
        _writing(_readOlder(conversation, count)).whenComplete(() {
          _readingBack.remove(conversation.id);
        });
  }

  Future<void> _readOlder(Conversation conversation, int count) async {
    final to = conversation.readFrom;
    final headers = conversation.headers.sublist(max(0, to - count), to);
    final read = await _bodiesOf(headers);
    await _readQuotedBy(read.values);
    if (_disposed) return;
    final lost = headers.whereNot((header) => read.containsKey(header.id));
    if (lost.isNotEmpty) {
      final ids = [for (final header in lost) header.id];
      final (reactions: _, :removed) = _takeOut(ids);
      await store.deleteMessages(ids);
      await _moveFollowersOf(removed);
    }
    _keepRead(conversation.readBack(read));
    _changed();
  }

  /// Reads [conversation] back as far as the message [id].
  Future<void> readBackTo(Conversation conversation, String id) async {
    while (!_disposed &&
        !isRead(id) &&
        _index[id]?.conversationId == conversation.id) {
      await readOlder(conversation, count: 500);
      await _letDraw();
    }
  }

  /// The store may answer without ever giving the screen a turn.
  static Future<void> _letDraw() => Future.delayed(Duration.zero);

  /// Reads for each conversation the message the list shows, which those that
  /// left or were blocked may have hidden.
  Future<void> _readLasts() async {
    for (final conversation in _conversations.values.toList()) {
      final last = _lastHeaderOf(conversation);
      if (last != null) await readBackTo(conversation, last.id);
    }
  }

  /// Reads what [messages] quote from further back in their conversations.
  Future<void> _readQuotedBy(Iterable<ChatMessage> messages) => _readNamed([
    for (final message in messages)
      for (final id in [?message.replyTo, ...message.cited])
        (id, message.conversationId),
  ]);

  static final _draftReplyPrefix = draftReplyOf('');

  /// Reads what the drafts answer, for those of the [states] that say it.
  Future<void> _readDraftReplies(Iterable<String> states) => _readNamed([
    for (final name in states)
      if (name.startsWith(_draftReplyPrefix))
        if (_state[name]?.content case final id? when id.isNotEmpty)
          (id, name.substring(_draftReplyPrefix.length)),
  ]);

  /// Reads the messages [named], each by its id and in its conversation.
  Future<void> _readNamed(Iterable<(String, String)> named) async {
    final further = <MessageHeader>[];
    for (final (name, conversationId) in named) {
      final id = _index.heldIdOf(name) ?? name;
      if (isRead(id) || _quoted.containsKey(id)) continue;
      final header = _index[id];
      if (header == null) {
        _awaited.add(id);
      } else if (header.conversationId == conversationId) {
        further.add(header);
      }
    }
    if (further.isEmpty) return;
    (await _bodiesOf(further)).forEach((id, message) {
      if (holds(id) && !isRead(id)) _quoted[id] = message;
    });
  }

  /// The messages [where] picks, the latest first, a few at a time. Those that
  /// come from the store do not stay in memory.
  Stream<List<ChatMessage>> pagesOf({
    required bool Function(MessageHeader header) where,
  }) async* {
    final headers = _index.headers.where(where).toList()
      ..sort((a, b) => b.compareTo(a));
    for (final some in headers.slices(200)) {
      if (!identical(some.first, headers.first)) await _letDraw();
      if (_disposed) return;
      final read = await _bodiesOf(some);
      yield [
        for (final header in some)
          if (holds(header.id)) ?read[header.id],
      ];
    }
  }

  /// Reads the gift wraps on the relays of [event], a kind 10002 of the
  /// identity that was just published.
  Future<void> useRelayList(Nip01Event event) async {
    final isChanged = await _relays.useRelayList(event);
    if (!_started || _closing || !isChanged) return;
    _subscribe();
    _changed();
  }

  /// The relays said where the identity receives its messages, or none did:
  /// what else a launch asks them follows, such as who the identity follows.
  void _onRelaysLookedUp({required bool isChanged}) {
    if (!_histories.isOpen || isChanged) _subscribe();
    unawaited(_relays.register());
    _changed();
    unawaited(_followsFound?.cancel());
    _followsFound = followsFetcher?.watch(me).listen(_keepFollows);
    unawaited(_uploads.checkServers());
  }

  /// Tries again now what waits for the network, which may be back.
  void reconnect() {
    if (!_started || _closing) return;
    _histories.retryNow();
    scheduled.retryNow();
    _relays.retryNow();
    _newRelays.look();
    unawaited(_pendingFiles.sendWaiting());
  }

  void _keepFollows(Nip01Event followList) {
    _follows = {
      for (final tag in followList.tags)
        if (tag.length > 1 && tag[0] == 'p') tag[1],
    };
    unawaited(_writing(store.putFollows(_follows)));
    _changed();
  }

  /// Publishes the identity's kind 10050, the relays where others send it
  /// messages. One identity signature.
  Future<void> publishDmRelays(List<String> urls) async {
    await _relays.publish(urls);
    _subscribe();
    _changed();
  }

  /// The same when the identity has no kind 10050, see
  /// [IdentityRelays.publishMissing].
  Future<void> publishMissingDmRelays(
    List<String> urls, {
    bool despiteSilence = false,
  }) =>
      _followList(_relays.publishMissing(urls, despiteSilence: despiteSilence));

  /// The same for a user who asks to receive messages, see
  /// [IdentityRelays.publishIfNone].
  Future<void> receiveMessagesOn(List<String> urls) =>
      _followList(_relays.publishIfNone(urls));

  Future<void> _followList(Future<bool> isChanged) async {
    try {
      if (await isChanged && !_closing) {
        _subscribe();
        unawaited(_relays.register());
      }
    } finally {
      _changed();
    }
  }

  /// Keeps the data on [relays] from now on, and copies there what this
  /// device has of it.
  void setDataRelays(List<RelayUrl> relays) {
    if (listEquals(relays, dataRelays)) return;
    outbox.relays = relays;
    _changed();
    if (!_started) return;
    _subscribe();
    unawaited(_fillDataRelays());
    unawaited(_deletions.flush());
  }

  // one at a time, or two would write the same copies
  Future<void> _fillDataRelays() => _filling = _filling.then((_) async {
    var isWhole = true;
    if (!outbox.wasFilled) {
      // what iolite wrote before it kept the events of the data keys
      try {
        for (final key in writableKeys) {
          await copyTo(key);
        }
      } on SignerRequestException {
        // the signer may accept it at the next launch
        isWhole = false;
      }
    }
    await outbox.fill(isWhole: isWhole);
  });

  /// Asks again the data relays that refused a data key, or lost what they
  /// took.
  Future<void> retryDataRelays() async {
    await _dataRelayChecks.forgive();
    _subscribe();
    await outbox.retry();
  }

  /// Asks again the message relays that did not serve the identity.
  void retryMessageRelays() {
    _subscribe();
    _changed();
  }

  /// Never opens the event [eventId], so the identity is not asked to.
  Future<void> ignore(String eventId) async {
    if (_disposed) return;
    _knownEvents.add(eventId);
    await store.markKnown(eventId);
  }

  void updateList(DataKeyList list) {
    this.list = list;
    _subscribe();
    _changed();
  }

  void _subscribe() => _histories.subscribe();

  void _onMessagesRead() {
    unawaited(_writing(_cleanCache()));
    // the network is back, if it was gone
    _relays.lookUpIfWaiting();
    unawaited(_pendingFiles.sendWaiting());
  }

  void _onDataRead({required bool isFirst}) {
    unawaited(_dataRelayChecks.run());
    if (isFirst) _copyLater();
    _copyFilesLater();
  }

  /// Opens [event], unless it was already. One its signer does not open is
  /// kept for the next launch, since its relay is not asked for it again.
  Future<void> _receive(Nip01Event event) =>
      _receiving[event.id] ??= _take(event).whenComplete(() {
        _receiving.remove(event.id);
      });

  Future<void> _take(Nip01Event event) async {
    if (_disposed) return;
    // NIP-40: a relay may still serve what expired
    final isExpired = _isPast(expirationOf(event));
    if (isExpired) await _deleteExpired(event);
    if (!_knownEvents.add(event.id)) return _linkKnown(event);
    String? rumorId;
    if (!isExpired) {
      try {
        rumorId = await _open(event);
      } on SignerRequestException {
        return _keepUnopened(event);
      } on GiftWrapDecryptionException {
        return _keepUnopened(event);
      } on Exception {
        // malformed for good
      }
    }
    if (_disposed) return;
    if (rumorId != null) _rumorIn[event.id] = rumorId;
    await store.markKnown(event.id, rumorId: rumorId ?? '');
    if (_unopened.remove(event.id)) await store.deleteUnopened(event.id);
  }

  /// Has its data key delete [event], a copy that a relay without NIP-40 would
  /// keep for good. Asked once: a relay may ignore that too.
  ///
  /// Not before the day of its tag is over: the others know the second the
  /// message left, and would tell whose the data key is.
  Future<void> _deleteExpired(Nip01Event event) async {
    if (event.kind != kDataRecordKind) return;
    final deletion = deletionOf(event.id, event.pubkey);
    if (!_index.markDeleted(deletion)) return;
    _deletions.deleteEvent(event.pubkey, event.id);
    await store.markDeleted([deletion]);
  }

  /// The caches of the signers hold what they opened before [_uncached], and
  /// [_linkKnown] read in them what it could.
  Future<void> _cleanCache() async {
    if (await store.isCacheClean()) return;
    for (final signer in [identity, ...dataSigners.all]) {
      if (signer is CachedNostrSigner) await signer.clearCache();
    }
    await store.markCacheClean();
  }

  /// Gives the id of the rumor a gift wrap holds.
  Future<String?> _open(Nip01Event event) async {
    if (event.kind == GiftWrap.kGiftWrapEventKind) {
      return _openForIdentity(event);
    }
    final signer = dataSigners.signerOf(event.pubkey);
    if (signer != null) await _openForDataKey(event, signer);
    return null;
  }

  Future<void> _keepUnopened(Nip01Event event) async {
    _knownEvents.remove(event.id);
    if (_disposed || !_unopened.add(event.id)) return;
    await store.putUnopened(event);
  }

  Future<void> _openLeftovers() async {
    final events = await store.unopened();
    _unopened.addAll(events.map((event) => event.id));
    for (final event in events) {
      final isReachable =
          event.kind == GiftWrap.kGiftWrapEventKind ||
          dataSigners.has(event.pubkey);
      if (isReachable) unawaited(_receive(event));
    }
  }

  /// A gift wrap opened before iolite kept which rumor each one holds, which
  /// it takes to delete it: the cache of the identity may still tell.
  Future<void> _linkKnown(Nip01Event event) async {
    if (event.kind != GiftWrap.kGiftWrapEventKind) return;
    if (_rumorIn.containsKey(event.id)) return;
    final GiftWrapUnwrapResult? opened;
    try {
      opened = await giftWrap.fromCachedGiftWrap(
        giftWrap: event,
        customSigner: identity,
      );
    } on GiftWrapException {
      return;
    }
    if (_disposed || opened == null || !opened.isPubkeyMatch) return;
    _rumorIn[event.id] = opened.rumor.id;
    await store.markKnown(event.id, rumorId: opened.rumor.id);
  }

  /// What is opened goes to the store, and leaves it when it is deleted or
  /// expires: the cache of a signer would keep its text.
  static NostrSigner _uncached(NostrSigner signer) =>
      signer is CachedNostrSigner ? signer.signer : signer;

  /// A message someone sent to the identity. NIP-17: the rumor must have the
  /// pubkey that signed the seal.
  Future<String?> _openForIdentity(Nip01Event wrap) async {
    final opened = await giftWrap.fromGiftWrap(
      giftWrap: wrap,
      customSigner: _uncached(identity),
    );
    if (_disposed || !opened.isPubkeyMatch) return null;
    final rumor = opened.rumor;
    final expiresAt = _expirationOf(opened);
    await _writing(switch (rumor.kind) {
      kChatMessageKind ||
      kFileMessageKind => _keepMessage(rumor, expiresAt: expiresAt),
      kReactionKind => _keepReaction(rumor, expiresAt: expiresAt),
      kDeletionKind => _applyDeletion(rumor),
      _ => Future.value(),
    });
    if (!_disposed) await _writing(_toCopy(rumor, expiresAt));
    return rumor.id;
  }

  /// Has the data keys copy [rumor], which the identity opened, so that the
  /// next devices find it once the message relays forgot it. It waits for
  /// the copies of the other devices of the user, then a while more, so
  /// that two of them open at once rarely copy it both.
  Future<void> _toCopy(Nip01Event rumor, int? expiresAt) async {
    if (!_isCopied(rumor) || _copies[rumor.id] != null) return;
    final record = {
      'rumor': rumor.withoutSig().toJson(),
      'expiration': ?expiresAt,
    };
    _uncopied[rumor.id] = record;
    await store.putUncopied(rumor.id, record);
    _copyLater();
  }

  /// Those a new device needs: the messages, the reactions, and what takes
  /// some back.
  bool _isCopied(Nip01Event rumor) => switch (rumor.kind) {
    kChatMessageKind || kFileMessageKind => holds(rumor.id),
    kReactionKind => _index.hasReaction(rumor.id),
    kDeletionKind => true,
    _ => false,
  };

  void _copyLater() {
    if (!_histories.isDataRead ||
        _copyTimer != null ||
        _uncopied.isEmpty ||
        _closing) {
      return;
    }
    _copyTimer = Timer(_someWait(), () => _writing(_copyOpened()));
  }

  /// Up to [copyWait], another time on each device.
  Duration _someWait() {
    final most = copyWait.inMilliseconds;
    final least = most ~/ 12;
    return Duration(milliseconds: least + _random.nextInt(most - least + 1));
  }

  /// Has the files that this device opened or sent copied for the next ones,
  /// see [FileCopies]. Another device may do it first, as in [_toCopy].
  void _copyFilesLater() {
    if (!_histories.isDataRead || _fileCopyTimer != null || _closing) return;
    _fileCopyTimer = Timer(_someWait(), () {
      _fileCopyTimer = null;
      if (canWrite) unawaited(_writing(_fileCopies.run()));
    });
  }

  Future<void> _copyOpened() async {
    _copyTimer = null;
    final keys = writableKeys;
    // a device that reaches a data key later copies them
    if (keys.isEmpty) return;
    for (final MapEntry(key: id, value: record) in _uncopied.entries.toList()) {
      if (_disposed) return;
      final rumor = Nip01Event.tryFromJson(record['rumor']);
      final expiresAt = _expirationIn(record);
      if (rumor != null && _isCopied(rumor) && !_isPast(expiresAt)) {
        try {
          for (final key in keys) {
            if (_copies[id]?[key.publicKey] != null) continue;
            final copy = await _copy(rumor, key, expiresAt);
            if (_disposed) return;
            await _publishData(copy);
            if (rumor.kind != kDeletionKind && _isCopied(rumor)) {
              await _keepCopies(id, {key.publicKey: copy.id});
            }
          }
        } on SignerRequestException {
          // at the next launch
          return;
        }
      }
      _uncopied.remove(id);
      await store.deleteUncopied([id]);
    }
  }

  Future<void> _writing(Future<void> write) {
    _writes.add(write);
    return write.whenComplete(() => _writes.remove(write));
  }

  /// Something the user wrote for themselves, with the data key of [signer].
  Future<void> _openForDataKey(Nip01Event event, NostrSigner signer) async {
    final data = await openData(_uncached(signer), event);
    if (!_disposed) await _writing(_keepData(event, data, signer.publicKey));
  }

  Future<void> _keepData(
    Nip01Event event,
    Map<String, Object?>? data,
    String dataPubkey,
  ) async {
    switch ((event.kind, data)) {
      case (
        kDataStateKind,
        {'name': final String name, 'content': final String content},
      ):
        await outbox.keep(event);
        await _mergeState(
          name,
          content,
          createdAt: event.createdAt,
          d: event.dTag ?? '',
          dataPubkey: dataPubkey,
        );
      // what the user sent, or what the identity opened: a data key of the
      // user vouches for it
      case (kDataRecordKind, {'rumor': final json} && final record):
        final rumor = Nip01Event.tryFromJson(json);
        if (rumor == null || !rumor.hasValidId) return;
        final expiresAt = _expirationIn(record);
        if (_isPast(expiresAt)) return;
        await outbox.keep(event);
        final copies = _oneCopyOf(rumor.id, dataPubkey, event.id);
        switch (rumor.kind) {
          case kChatMessageKind || kFileMessageKind:
            await _keepMessage(rumor, expiresAt: expiresAt, copies: copies);
            await _keepFileKey(rumor, record);
          case kReactionKind:
            await _keepReaction(rumor, expiresAt: expiresAt, copies: copies);
          case kDeletionKind:
            await _applyDeletion(rumor);
        }
      case (
        kDataRecordKind,
        {'scheduled': final json, 'jobs': final List jobs} && final record,
      ):
        final rumor = Nip01Event.tryFromJson(json);
        if (rumor == null || !rumor.hasValidId || rumor.pubkey != me) return;
        final expiresAt = _expirationIn(record);
        if (!_isMessage(rumor) || _isPast(expiresAt)) return;
        await outbox.keep(event);
        await _keepScheduled(
          ScheduledMessage(
            ChatMessage.fromRumor(rumor, expiresAt: expiresAt),
            jobs: jobs.map(ScheduledJob.tryFromMap).nonNulls.toList(),
          ),
          {dataPubkey: event.id},
        );
        await _keepFileKey(rumor, record);
    }
  }

  /// [copyId] for the copy of the rumor [id] under [dataPubkey]. Two devices
  /// that opened a message at once may both have copied it: the copy with
  /// the lowest id stays, as on each of them.
  Map<String, String> _oneCopyOf(String id, String dataPubkey, String copyId) {
    final known = _copies[id]?[dataPubkey];
    if (known == null || known == copyId) return {dataPubkey: copyId};
    final (kept, extra) = known.compareTo(copyId) < 0
        ? (known, copyId)
        : (copyId, known);
    _deletions.deleteEvent(dataPubkey, extra);
    return {dataPubkey: kept};
  }

  /// The key made to upload the file of [rumor], which the user sent, when
  /// its copy [record] holds one.
  Future<void> _keepFileKey(
    Nip01Event rumor,
    Map<String, Object?> record,
  ) async {
    final fileKey = record['fileKey'];
    if (fileKey is! String || !_isPrivateKey.hasMatch(fileKey)) return;
    if (rumor.pubkey != me || _fileKeys[rumor.id] == fileKey) return;
    if (!holds(rumor.id) && !scheduled.has(rumor.id)) return;
    _fileKeys[rumor.id] = fileKey;
    await store.putFileKey(rumor.id, fileKey);
  }

  static final _isPrivateKey = RegExp(r'^[0-9a-f]{64}$');

  static int? _expirationIn(Map<String, Object?> record) =>
      switch (record['expiration']) {
        final int seconds => seconds,
        _ => null,
      };

  /// NIP-17 puts the expiration on the wrap and on the seal: the earliest of
  /// the two.
  static int? _expirationOf(GiftWrapUnwrapResult opened) {
    final expirations = [
      ?expirationOf(opened.giftWrap),
      ?expirationOf(opened.seal),
    ];
    return expirations.isEmpty ? null : expirations.reduce(min);
  }

  static bool _isPast(int? expiresAt) =>
      expiresAt != null && expiresAt <= _now();

  /// [copies] names the event that holds [rumor] under a data key. The copy
  /// of a message that was taken back leaves its relays, with the reactions
  /// that waited for it.
  Future<void> _keepMessage(
    Nip01Event rumor, {
    int? expiresAt,
    Map<String, String> copies = const {},
  }) async {
    if (_isPast(expiresAt)) return;
    final message = ChatMessage.fromRumor(rumor, expiresAt: expiresAt);
    if (!holds(message.id)) await _readQuotedBy([message]);
    if (_index.isGone(rumor.id, rumor.pubkey)) {
      copies.forEach(_deletions.deleteEvent);
      if (_index.isEdited(rumor.id, rumor.pubkey)) {
        _copies[rumor.id]?.forEach(_deletions.deleteEvent);
        return;
      }
      _deleteCopiesOf(rumor.id, rumor.pubkey);
      return store.deleteReactions(_forgetReactionsTo(rumor.id, rumor.pubkey));
    }
    if (!message.participants.contains(me)) return;
    final added = _addMessage(message);
    await _keepCopies(rumor.id, copies);
    if (!added) return;
    await _resort(_index.place([_index[message.id]!], fresh: true));
    await store.putMessage(message);
    _unsaved.remove(message.id);
    _scheduleExpiry();
    _changed();
  }

  Future<void> _keepCopies(String id, Map<String, String> copies) async {
    if (copies.isEmpty) return;
    final known = _copies.putIfAbsent(id, () => {})..addAll(copies);
    await store.putCopies(id, known);
  }

  /// What disappears leaves this device as its data keys signed it too.
  void _forgetCopies(String id) {
    final copies = _copies.remove(id);
    if (copies != null) unawaited(outbox.forget(copies.values.toList()));
  }

  /// A reaction lives as long as its message: it is kept without a time of
  /// its own, also when it comes before the message it names.
  Future<void> _keepReaction(
    Nip01Event rumor, {
    int? expiresAt,
    Map<String, String> copies = const {},
  }) async {
    if (_isPast(expiresAt)) return;
    if (_index.isGone(rumor.id, rumor.pubkey)) {
      return copies.forEach(_deletions.deleteEvent);
    }
    final reaction = Reaction.tryFromRumor(rumor);
    if (reaction == null) return;
    final added = _index.addReaction(reaction);
    await _keepCopies(rumor.id, copies);
    if (!added) return;
    await store.putReaction(rumor);
    _changed();
  }

  /// Takes the reactions to the message [id] of [author], and to the
  /// versions it took the place of, out of memory, and gives their ids.
  List<String> _forgetReactionsTo(String id, String author) {
    final ids = [
      for (final reaction in _index.forgetReactionsTo(id, author)) reaction.id,
    ];
    ids.forEach(_forgetCopies);
    return ids;
  }

  /// Has the data keys delete their copies of the message [id] of [author]
  /// and of the reactions to it.
  void _deleteCopiesOf(String id, String author) {
    _copies[id]?.forEach(_deletions.deleteEvent);
    for (final reaction in _index.reactionsTo(id, author)) {
      _copies[reaction.id]?.forEach(_deletions.deleteEvent);
    }
  }

  bool _addMessage(ChatMessage message) {
    if (holds(message.id)) return false;
    final header = MessageHeader.of(message);
    _index.hold(header);
    header.order = _index.orderOf(header);
    _unsaved[message.id] = message;
    final isRead = _conversations
        .putIfAbsent(
          message.conversationId,
          () => Conversation(message.conversationId, message.participants),
        )
        .add(header, message);
    if (isRead) {
      _messages[message.id] = message;
    } else if (_index
        .versionsOf(message.id, message.sender)
        .any(_awaited.contains)) {
      _quoted[message.id] = message;
    }
    return true;
  }

  void _scheduleExpiry() {
    _expiryTimer?.cancel();
    _expiryTimer = null;
    if (_index.expiring.isEmpty || _disposed) return;
    final next = _index.expiring.map((m) => m.expiresAt!).reduce(min);
    // a timer of the web overflows past 24 days and fires at once
    final wait = Duration(seconds: (next - _now()).clamp(0, 86400));
    _expiryTimer = Timer(wait, () => _writing(_dropExpired()));
  }

  static final _settingsPrefix = settingsOf('');

  /// Tells once the notifications of a conversation ring again: it loses its
  /// crossed bell, and leaves the archive when a message came meanwhile.
  void _scheduleUnmute() {
    _unmuteTimer?.cancel();
    _unmuteTimer = null;
    if (_disposed || !_started) return;
    final now = _now();
    final next = [
      for (final MapEntry(:key, :value) in _state.entries)
        if (key.startsWith(_settingsPrefix))
          if (settingsIn(value.content)[kMuted] case final num until
              when until > now)
            until.toInt(),
    ].minOrNull;
    if (next == null) return;
    // a timer of the web overflows past 24 days and fires at once
    final wait = Duration(seconds: min(next - now + 1, 86400));
    _unmuteTimer = Timer(wait, () {
      _changed();
      _scheduleUnmute();
    });
  }

  Future<void> _dropExpired() => _drop([
    for (final header in _index.expiring)
      if (_isPast(header.expiresAt)) header.id,
  ]);

  /// Takes the messages [ids] off the screen and out of the local store, with
  /// their reactions unless an edit took them, and, unless the others keep
  /// them, the files of those the user sent.
  Future<void> _drop(
    List<String> ids, {
    bool othersKeepThem = false,
    bool edited = false,
  }) async {
    final messages = await _bodiesOf([for (final id in ids) ?_index[id]]);
    final accepted = {
      for (final id in ids)
        if (_index[id] case final header? when header.sender == me)
          ?_conversations[header.conversationId],
    }.where(isAccepted).toList();
    final left = ids.where(holds).toList();
    final (:reactions, :removed) = _takeOut(left, edited: edited);
    _scheduleExpiry();
    if (left.isEmpty) return;
    await _moveFollowersOf(removed);
    _keepAccepted(accepted);
    _changed();
    await store.deleteMessages(left);
    await store.deleteReactions(reactions);
    await deliveries.forget(left);
    await scheduled.forget(left);
    left.forEach(_forgetFileCopy);
    unawaited(
      _deleteFiles(
        othersKeepThem
            ? messages.values.where((m) => m.participants.length == 1)
            : messages.values,
      ),
    );
    left.forEach(_fileKeys.remove);
    await _readLasts();
  }

  /// Takes the messages [ids] out of memory. Gives the ids of the reactions
  /// that go with them, none when an edit took them, and their headers.
  ({List<String> reactions, List<MessageHeader> removed}) _takeOut(
    Iterable<String> ids, {
    bool edited = false,
  }) {
    final reactions = <String>[];
    final removed = <MessageHeader>[];
    final byConversation = <String, Set<String>>{};
    for (final id in ids) {
      final header = _index[id];
      if (header == null) continue;
      _index.unhold(header);
      removed.add(header);
      byConversation.putIfAbsent(header.conversationId, () => {}).add(id);
      _messages.remove(id);
      _quoted.remove(id);
      _forgetCopies(id);
      _downloads.forget(id);
      if (!edited) reactions.addAll(_forgetReactionsTo(id, header.sender));
    }
    byConversation.forEach((id, ids) => _conversations[id]?.removeAll(ids));
    return (reactions: reactions, removed: removed);
  }

  /// NIP-17: a kind 5 that came in a wrap takes back the messages and the
  /// reactions its `e` tags name. It is kept for one that comes after it.
  /// The data keys delete their copies. One that goes with an edit names the
  /// new version in an `edit` tag: the reactions and the answers go to it.
  ///
  /// One of the user that names nobody in a `p` tag was sent to nobody, see
  /// [removeMessages]: it takes away the messages of anyone, for them alone.
  Future<void> _applyDeletion(Nip01Event deletion) async {
    final author = deletion.pubkey;
    final ids = <String>{};
    String? into;
    var isRemoval = author == me;
    for (final tag in deletion.tags) {
      if (tag.length < 2) continue;
      if (tag[0] == 'e') ids.add(tag[1]);
      if (tag[0] == 'edit') into = tag[1];
      if (tag[0] == 'p') isRemoval = false;
    }
    final fresh = ids
        .map((id) => isRemoval ? removalOf(id) : deletionOf(id, author))
        .where(_index.markDeleted)
        .toList();
    if (fresh.isEmpty) return;
    final edited =
        !isRemoval &&
        ids.length == 1 &&
        into != null &&
        (_index[ids.single]?.sender ?? author) == author;
    // before any wait, or the message could come in between and be taken as
    // deleted, with its reactions
    if (edited) await _noteEditOf(ids.single, author, into);
    await store.markDeleted(fresh, editedInto: edited ? into : '');
    if (isRemoval) await _forgetScheduled(ids);
    final taken = [
      for (final id in ids)
        if (_index[id] case final header?
            when isRemoval || header.sender == author)
          id,
    ];
    final untied = [
      for (final id in ids)
        if (_index.reaction(id) case final reaction?
            when reaction.sender == author)
          reaction,
    ];
    for (final id in taken) {
      edited
          ? _copies[id]?.forEach(_deletions.deleteEvent)
          : _deleteCopiesOf(id, _index[id]!.sender);
    }
    for (final reaction in untied) {
      _copies.remove(reaction.id)?.forEach(_deletions.deleteEvent);
      _index.removeReaction(reaction);
    }
    if (untied.isNotEmpty) {
      _changed();
      await store.deleteReactions(untied.map((reaction) => reaction.id));
    }
    await _drop(taken, othersKeepThem: isRemoval, edited: edited);
  }

  /// Notes that [into] took the place of the message [id] of [author], and
  /// reads it for the answers that wait for [id].
  Future<void> _noteEditOf(String id, String author, String into) async {
    _index.noteEdit(id, author, into);
    final header = _index[into];
    if (header != null &&
        header.sender == author &&
        _awaited.contains(id) &&
        !isRead(into)) {
      (await _bodiesOf([header])).forEach((id, m) => _quoted[id] = m);
    }
    await _resort(_index.place(_index.followersNaming(id), fresh: false));
    _changed();
  }

  /// Takes the messages [ids] away for the user alone, from each of their
  /// devices and from the relays where their gift wraps are read. NIP-59: the
  /// gift wraps are deleted by the one they are for. One identity signature
  /// for every [kMaxDeleted] of them, and the data keys tell the other
  /// devices.
  Future<void> removeMessages(List<String> ids) async {
    final keys = writableKeys;
    if (keys.isEmpty) {
      throw StateError('No data key of the dm scope is reachable here');
    }
    final rumors = <String>{};
    for (final id in ids) {
      final sender = _index[id]?.sender ?? '';
      rumors
        ..addAll(_index.versionsOf(id, sender))
        ..addAll(_index.reactionsTo(id, sender).map((reaction) => reaction.id));
    }
    final wrapRelays = this.wrapRelays;
    // signed first: an identity that refuses leaves everything as it was
    final deletions = await signDeletions(identity, [
      if (wrapRelays.isNotEmpty)
        for (final MapEntry(key: wrapId, value: rumorId) in _rumorIn.entries)
          if (rumors.contains(rumorId))
            targetOfId(wrapId, GiftWrap.kGiftWrapEventKind),
    ]);
    final removals = ids.slices(kMaxDeleted).map(_removalOf).toList();
    for (final removal in removals) {
      for (final key in keys) {
        await _publishData(await _copy(removal, key, null));
      }
    }
    for (final deletion in deletions) {
      await queue.publish(
        deletion,
        relaySet: UrlSet.explicit(wrapRelays),
        account: me,
      );
    }
    for (final removal in removals) {
      await _applyDeletion(removal);
    }
  }

  /// The gift wraps this device received, opened or not, those already deleted
  /// included.
  Future<List<DeletionTarget>> receivedWraps() async => [
    for (final wrapId in {
      ..._rumorIn.keys,
      for (final event in await store.unopened())
        if (event.kind == GiftWrap.kGiftWrapEventKind) event.id,
    })
      targetOfId(wrapId, GiftWrap.kGiftWrapEventKind),
  ];

  Nip01Event _removalOf(List<String> ids) => Nip01Event(
    pubkey: me,
    kind: kDeletionKind,
    tags: [
      for (final id in ids) ['e', id],
    ],
    content: '',
  );

  /// Takes away all there is in [conversation], as [removeMessages] does. It
  /// comes back if someone writes there again.
  Future<void> removeConversation(Conversation conversation) =>
      removeConversations([conversation]);

  /// The same for several at once, which costs the identity no more than one
  /// with as many messages.
  Future<void> removeConversations(List<Conversation> conversations) async {
    await removeMessages([
      for (final conversation in conversations)
        for (final header in conversation.headers) header.id,
    ]);
    for (final conversation in conversations) {
      for (final file in pendingFilesOf(conversation)) {
        await cancelFile(file);
      }
      for (final entry in scheduledIn(conversation)) {
        unawaited(scheduled.withdraw(entry.id));
      }
      setDraft(conversation.id, '');
      setDraftReply(conversation.id, null);
    }
  }

  /// What another device changed in the state.
  Future<void> _mergeState(
    String name,
    String content, {
    required int createdAt,
    required String d,
    required String dataPubkey,
  }) async {
    final isNewer = await _state.merge(
      name,
      content,
      createdAt: createdAt,
      d: d,
      dataPubkey: dataPubkey,
    );
    if (!isNewer) return;
    if (name.startsWith(_settingsPrefix)) _scheduleUnmute();
    await _readDraftReplies([name]);
    _changed();
    if (name == kBlockedState) await _readLasts();
  }

  void _onStateSet(String name) {
    if (name.startsWith(_settingsPrefix)) _scheduleUnmute();
    _changed();
  }

  void _onStateReplaced(String name, String? before, String content) {
    if (messageOfFileCopy(name) != null) _dropReplacedCopy(before, content);
  }

  /// Names [conversation] for every member, or takes its name away when
  /// [subject] is empty. NIP-17 carries the name in a message.
  Future<void> setSubject(Conversation conversation, String subject) async {
    final cleaned = cleanSubject(subject);
    if (cleaned == (subjectOf(conversation) ?? '')) return;
    await send(conversation.othersThan(me), '', subject: cleaned);
  }

  /// Takes [message] back from everyone it was sent to, with a kind 5 that
  /// names it, wrapped like a message. A client that does not follow NIP-17
  /// there keeps the message. One identity signature per recipient.
  Future<void> deleteMessage(ChatMessage message) async {
    if (message.sender != me) {
      throw ArgumentError.value(message.id, 'message', 'Sent by someone else');
    }
    // the timer drops it
    if (_isPast(message.expiresAt)) return;
    final deletion = _deletionOf(message);
    await _publishRumor(deletion, message.participants, message.expiresAt);
    await scheduled.drop(message.id);
    await _applyDeletion(deletion);
  }

  Nip01Event _deletionOf(ChatMessage message, {String? editedInto}) =>
      _rumorFor(
        message.participants,
        kind: kDeletionKind,
        tags: [
          ['e', message.id],
          ['k', '${message.rumor.kind}'],
          if (editedInto != null) ['edit', editedInto],
        ],
      );

  /// Reacts to [message] with [emoji], or takes that reaction back when the
  /// user already gave it. NIP-17: a kind 7 that names the message, wrapped
  /// like a message, and a kind 5 that names the kind 7 to take it back. One
  /// identity signature per recipient, either way. A custom emoji (NIP-30)
  /// takes the image another reaction gave it.
  Future<void> toggleReaction(ChatMessage message, String emoji) async {
    if (_isPast(message.expiresAt)) return;
    final others = message.participants;
    final given = [
      for (final reaction in _reactionsToAll(message))
        if (reaction.sender == me && reaction.emoji == emoji) reaction,
    ];
    if (given.isEmpty) {
      final at = _nextSendTime();
      final image = imageOf(message, emoji);
      final rumor = Nip01Event(
        pubkey: me,
        kind: kReactionKind,
        createdAt: at ~/ 1000,
        tags: [
          // NIP-25: the author of the message is the last `p`
          for (final pubkey in others)
            if (pubkey != me && pubkey != message.sender) ['p', pubkey],
          ['p', message.sender],
          ['e', message.id, '', message.sender],
          ['k', '${message.rumor.kind}'],
          if (image != null)
            ['emoji', emoji.substring(1, emoji.length - 1), '$image'],
          ...orderTagsOf(at, null),
        ],
        content: emoji,
      );
      final copies = await _publishRumor(rumor, others, message.expiresAt);
      return _keepReaction(rumor, copies: copies);
    }
    final deletion = _rumorFor(
      others,
      kind: kDeletionKind,
      tags: [
        for (final reaction in given) ['e', reaction.id],
        ['k', '$kReactionKind'],
      ],
    );
    await _publishRumor(deletion, others, message.expiresAt);
    await _applyDeletion(deletion);
  }

  /// Gives [message] another text for everyone it was sent to, under the
  /// address of the message it quotes. NIP-17: the message is deleted and
  /// one with the same `created_at` takes its place, with the time it had
  /// left. A client that does not follow the deletion shows both. The
  /// deletion names the new version, which takes the reactions and the
  /// answers. Two identity signatures per recipient.
  Future<void> editMessage(ChatMessage message, String text) async {
    if (message.sender != me || message.rumor.kind != kChatMessageKind) {
      throw ArgumentError.value(
        message.id,
        'message',
        'Not a text of the user',
      );
    }
    if (text == textOf(message) || _isPast(message.expiresAt)) return;
    final address = message.addressIn(_quotedBy(message));
    final content = address == null ? text : '$address\n\n$text';
    final others = message.participants;
    final expiresAt = message.expiresAt;
    final rumor = Nip01Event(
      pubkey: me,
      kind: kChatMessageKind,
      tags: message.rumor.tags,
      content: content,
      createdAt: message.createdAt,
    );
    final deletion = _deletionOf(message, editedInto: rumor.id);
    // both wrapped first: a signer that refuses midway leaves the message as
    // it was
    final replaced = await _wrapRumor(rumor, others, expiresAt);
    final deleted = await _wrapRumor(deletion, others, expiresAt);
    await _publishWrapped(replaced);
    await _publishWrapped(deleted);
    await _keepMessage(
      rumor,
      expiresAt: expiresAt,
      copies: _idsOf(replaced.copies),
    );
    await _applyDeletion(deletion);
  }

  /// Sends [content] to [others]. The identity seals one copy per recipient,
  /// and each data key keeps the user's own copy. With a timer on the
  /// conversation every copy expires, unless the message only names a group:
  /// its name would go with it. NIP-17: an `e` tag names the message of the
  /// conversation it answers, [replyTo].
  Future<void> send(
    Set<String> others,
    String content, {
    String? subject,
    ChatMessage? replyTo,
  }) async {
    await _sendMessage(
      others,
      kind: kChatMessageKind,
      content: content,
      tags: [
        ?_replyTag(others, replyTo),
        if (subject != null) ['subject', subject],
      ],
      stays: subject != null && content.isEmpty,
    );
  }

  /// Whether [message] holds what [forward] sends: a text, or a file iolite
  /// opens.
  bool canForward(ChatMessage message) =>
      message.file != null ||
      message.rumor.kind == kChatMessageKind &&
          textOf(message).trim().isNotEmpty;

  /// Sends what [message] says or holds to [others], as a new message of the
  /// user, which costs the identity as much. Neither the conversation it
  /// comes from nor the message it answers goes with it. A file is encrypted
  /// and uploaded again for them, as it is on this device or once downloaded:
  /// one sent to an inbox server opens for the one it was sent to alone.
  Future<void> forward(ChatMessage message, Set<String> others) async {
    if (!canForward(message)) {
      throw ArgumentError.value(message.id, 'message', 'Nothing to forward');
    }
    if (message.file case final file?) {
      return sendFile(
        others,
        await openFile(message),
        mimeType: file.mimeType,
        width: file.width,
        height: file.height,
      );
    }
    final text = textOf(message);
    await _sendMessage(
      others,
      kind: kChatMessageKind,
      content: text,
      tags: [
        for (final MapEntry(key: shortcode, value: image) in customEmojisOf(
          message.rumor,
        ).entries)
          if (text.contains(':$shortcode:')) ['emoji', shortcode, '$image'],
      ],
    );
  }

  /// Where the messages to send later are left. Each one gets them all, so
  /// they go out even when another is down.
  List<Scheduler> get schedulers => _pickedSchedulers.all;

  /// What [scheduler] calls itself when the user picked it, or the host of its
  /// relay.
  String schedulerNameOf(Scheduler scheduler) =>
      _pickedSchedulers.nameOf(scheduler);

  /// Leaves the next messages with the scheduler [pubkey] too, which calls
  /// itself [name], on each device of the user. It is looked for on [hints]
  /// besides its own relays.
  ///
  /// Throws a [ScheduleException] when it does not take a test.
  Future<void> addScheduler(
    String pubkey, {
    String? name,
    List<RelayUrl> hints = const [],
  }) => _pickedSchedulers.add(pubkey, name: name, hints: hints);

  /// Leaves no more message with the scheduler [pubkey], unless it is the only
  /// one. Those it has stay there.
  void removeScheduler(String pubkey) => _pickedSchedulers.remove(pubkey);

  /// Leaves [content] with the [schedulers], which send it to [others] at [at]
  /// whether this device is on or not. The identity seals it now, one copy per
  /// recipient as for any message. A note to oneself needs no scheduler.
  ///
  /// Gives the schedulers that did not take it. Throws a [ScheduleException]
  /// when none did, and nothing is sent then.
  Future<List<Scheduler>> schedule(
    Set<String> others,
    String content, {
    required DateTime at,
    ChatMessage? replyTo,
  }) async {
    final (_, missing) = await _schedule(
      others,
      await _findRelaysOf(others.difference({me})),
      kind: kChatMessageKind,
      content: content,
      tags: [?_replyTag(others, replyTo)],
      at: at,
    );
    return missing;
  }

  /// Leaves a file with the [schedulers], as [schedule] does a text. The servers
  /// get it now, encrypted, and have it until then.
  ///
  /// Throws a [ChatFileException] when it is too large or no server takes it.
  Future<List<Scheduler>> scheduleFile(
    Set<String> others,
    LocalFile file, {
    required String mimeType,
    required DateTime at,
    int? width,
    int? height,
    ChatMessage? replyTo,
    FileTransfer? transfer,
  }) async {
    if (!canWrite) {
      throw StateError('No data key of the dm scope is reachable here');
    }
    final replyTag = _replyTag(others, replyTo);
    final (described, encrypted) = await _uploads.encrypt(
      file,
      mimeType: mimeType,
      width: width,
      height: height,
    );
    final way = _transfers.follow(transfer ?? FileTransfer());
    final key = _uploads.newKey();
    final Map<String, List<RelayUrl>> relays;
    final ({List<BlobUploadResult> results, bool byFileKey}) answers;
    try {
      relays = await _findRelaysOf(others.difference({me}));
      answers = await _uploads.upload(
        described,
        encrypted,
        others: others,
        fileKey: key,
        transfer: way,
        later: true,
      );
    } finally {
      _transfers.done(way);
      await encrypted.discard();
    }
    final (:results, :byFileKey) = answers;
    final urls = uploadedUrls(results, described.sha256!);
    if (urls.isEmpty) throw FileUploads.refusedBy(results);
    final sent = described.at(urls);
    final fileKey = byFileKey ? key : null;
    final Nip01Event rumor;
    final List<Scheduler> missing;
    try {
      (rumor, missing) = await _schedule(
        others,
        relays,
        kind: kFileMessageKind,
        content: sent.url,
        tags: [?replyTag, ...sent.toTags()],
        at: at,
        fileKey: fileKey,
      );
    } catch (_) {
      unawaited(_uploads.delete(sent, fileKey: fileKey));
      rethrow;
    }
    if (!scheduled.has(rumor.id)) {
      _fileKeys.remove(rumor.id);
      return missing;
    }
    if (fileKey != null) await store.putFileKey(rumor.id, fileKey);
    try {
      await _downloads.keep(rumor.id, file);
    } on LocalFileException {
      // this device downloads it to open it
    }
    return missing;
  }

  Future<(Nip01Event, List<Scheduler>)> _schedule(
    Set<String> others,
    Map<String, List<RelayUrl>> relays, {
    required int kind,
    required String content,
    required List<List<String>> tags,
    required DateTime at,
    String? fileKey,
  }) async {
    final keys = writableKeys;
    if (keys.isEmpty) {
      throw StateError('No data key of the dm scope is reachable here');
    }
    // nothing it follows: it goes at its time, and the same one twice is
    // the same rumor
    final rumor = _rumorFor(
      others,
      kind: kind,
      content: content,
      tags: [...tags, ...orderTagsOf(at.millisecondsSinceEpoch, null)],
      createdAt: at.millisecondsSinceEpoch ~/ 1000,
    );
    if (scheduled.has(rumor.id)) return (rumor, const <Scheduler>[]);
    // in memory first: the copies hold it
    if (fileKey != null) _fileKeys[rumor.id] = fileKey;
    final schedulers = this.schedulers;
    final timer = disappearAfter(conversationIdOf({me, ...others}));
    final expiresAt = timer > 0 ? rumor.createdAt + timer : null;
    final wraps = {
      for (final recipient in relays.keys)
        recipient: (await _wrap(rumor, recipient, expiresAt)).event,
    };
    final requests = [
      for (final scheduler in schedulers)
        for (final MapEntry(key: recipient, value: wrap) in wraps.entries)
          await _schedulerClient.prepare(
            wrap,
            scheduler: scheduler,
            recipient: recipient,
            relays: relays[recipient]!,
            at: rumor.createdAt,
          ),
    ];
    final entry = ScheduledMessage(
      ChatMessage.fromRumor(rumor, expiresAt: expiresAt),
      jobs: [for (final (job, _) in requests) job],
    );
    Future<List<Nip01Event>> copy() async => [
      for (final key in keys) await _scheduledCopy(entry, key),
    ];
    // sealed first: a signer that refuses then leaves nothing to take back
    var copies = await copy();
    if (_closing) return (rumor, const <Scheduler>[]);
    conversationWith(others);
    final missing = await scheduled.leave(
      entry,
      requests: requests,
      onTaken: () async {
        if (entry.jobs.length < requests.length) {
          try {
            copies = await copy();
          } on SignerRequestException {
            // the first ones name a scheduler too many, which another device
            // waits for when it takes the message back
          }
        }
        await _keepCopies(rumor.id, _idsOf(copies));
        for (final copy in copies) {
          await _publishData(copy);
        }
        if (entry.message.isNote) {
          await deliveries.follow(rumor.id, _idsOf(copies), areCopies: true);
        }
      },
    );
    return (rumor, missing);
  }

  /// The messages to [conversation] that did not go out yet, the next one
  /// first.
  List<ScheduledMessage> scheduledIn(Conversation conversation) => [
    for (final entry in scheduled.waiting)
      if (entry.message.conversationId == conversation.id) entry,
  ];

  /// The next message to [conversation], but for those the user took back.
  ScheduledMessage? nextIn(Conversation conversation) =>
      scheduledIn(conversation).firstWhereOrNull((e) => !e.isWithdrawing);

  /// Where each of [recipients] receives messages, but for those of a group
  /// whom no relay takes messages for.
  Future<Map<String, List<RelayUrl>>> _findRelaysOf(
    Set<String> recipients,
  ) async {
    if (recipients.isEmpty) return const {};
    final relays = <String, List<RelayUrl>>{};
    final found = await lookUpMessageRelays(recipients, dmRelaysFetcher);
    for (final recipient in recipients) {
      final its = found[recipient]?.relays;
      if (its == null) {
        throw const ScheduleException(ScheduleProblem.recipientNotFound);
      }
      if (its.isNotEmpty) relays[recipient] = its;
    }
    if (relays.isNotEmpty) return relays;
    throw const ScheduleException(ScheduleProblem.recipientNotFound);
  }

  /// What the other devices need to show [entry], and to take it back.
  Future<Nip01Event> _scheduledCopy(ScheduledMessage entry, NostrSigner key) =>
      _record(
        key,
        {
          'scheduled': entry.message.rumor.withoutSig().toJson(),
          'jobs': [for (final job in entry.jobs) job.toMap()],
          'fileKey': ?_fileKeys[entry.id],
        },
        expiresAt: entry.message.expiresAt,
        // a relay does not take an event of the days to come
        before: _now(),
      );

  /// A message scheduled from another device.
  Future<void> _keepScheduled(
    ScheduledMessage entry,
    Map<String, String> copies,
  ) async {
    final ChatMessage(:rumor, :expiresAt, :participants) = entry.message;
    if (_index.isGone(rumor.id, me)) {
      return copies.forEach(_deletions.deleteEvent);
    }
    if (holds(rumor.id) || !ScheduledMessages.isFollowed(entry.at)) {
      return _keepMessage(rumor, expiresAt: expiresAt, copies: copies);
    }
    await _keepCopies(rumor.id, copies);
    conversationWith({...participants}..remove(me));
    await scheduled.keep(entry);
  }

  /// Puts a scheduled message that went out with the others.
  Future<void> _keepOut(ScheduledMessage entry) async {
    final ChatMessage(:id, :rumor, :expiresAt) = entry.message;
    await _keepMessage(rumor, expiresAt: expiresAt);
    if (_disposed) return;
    if (!holds(id)) {
      // it was deleted from another device, or expired while this one was off
      await _forgetScheduled({id});
    } else if (_copies[id] == null) {
      // the app closed right after the schedulers took it
      unawaited(_copyOut(entry.message));
    }
  }

  Future<void> _copyOut(ChatMessage message) async {
    try {
      for (final key in writableKeys) {
        final copy = await _copy(message.rumor, key, message.expiresAt);
        if (_disposed || !holds(message.id)) return;
        await _publishData(copy);
        await _keepCopies(message.id, {key.publicKey: copy.id});
      }
    } on SignerRequestException {
      // this device keeps it
    }
  }

  /// Tells the other devices of the user that nobody gets [entry].
  Future<void> _forgetWithdrawn(ScheduledMessage entry) async {
    if (entry.becomesDraft) {
      final ChatMessage(:conversationId, :content) = entry.message;
      final written = draft(conversationId);
      setDraft(
        conversationId,
        written.isEmpty ? content : '$content\n\n$written',
      );
    }
    unawaited(_deleteFiles([entry.message]));
    final removal = _removalOf([entry.id]);
    await _applyDeletion(removal);
    try {
      for (final key in writableKeys) {
        await _publishData(await _copy(removal, key, null));
      }
    } on SignerRequestException {
      // they learn from the schedulers that they will not send it
    }
  }

  /// Forgets those of the messages [ids] that never were among the others.
  Future<void> _forgetScheduled(Set<String> ids) async {
    final gone = [
      for (final id in ids)
        if (_copies.containsKey(id) && !holds(id) && !_index.hasReaction(id))
          id,
    ];
    for (final id in gone) {
      _deleteCopiesOf(id, me);
      _forgetCopies(id);
    }
    final left = ids.whereNot(holds).toList();
    for (final id in left) {
      _downloads.forget(id);
      _fileKeys.remove(id);
    }
    await store.deleteMessages(gone);
    await store.deleteFiles(left);
    await scheduled.forget(left);
    await deliveries.forget(left);
    if (gone.isNotEmpty) _changed();
  }

  List<String>? _replyTag(Set<String> others, ChatMessage? replyTo) {
    if (replyTo == null) return null;
    if (replyTo.conversationId != conversationIdOf({me, ...others})) {
      throw ArgumentError.value(
        replyTo.id,
        'replyTo',
        'Of another conversation',
      );
    }
    return replyTagOf(replyTo);
  }

  /// Has the servers drop the files of those of [messages] the user sent.
  /// Only the key that uploaded a file can, and a server that is not reached
  /// keeps it: what stays there is encrypted with a key that went with the
  /// message.
  Future<void> _deleteFiles(Iterable<ChatMessage> messages) async {
    // taken now: the messages are leaving
    final files = [
      for (final message in messages)
        if (message.file case final file? when message.sender == me)
          (file, _fileKeys.remove(message.id)),
    ];
    for (final (file, fileKey) in files) {
      await _uploads.delete(file, fileKey: fileKey);
    }
  }

  /// Sends a file to [others], as a NIP-17 kind 15, see [PendingFiles.send].
  /// It answers [replyTo] as a text does.
  ///
  /// When no server answers, the file waits on this device and is sent once
  /// one does, see [pendingFilesOf].
  ///
  /// Throws a [ChatFileException] when the file is too large, every server
  /// refused it, or [transfer] was stopped. One that is refused once the user
  /// left, as [hasLeft] says, stays among [pendingFilesOf] with its refusal
  /// instead.
  Future<void> sendFile(
    Set<String> others,
    LocalFile file, {
    required String mimeType,
    int? width,
    int? height,
    ChatMessage? replyTo,
    FileTransfer? transfer,
    bool Function()? hasLeft,
  }) async {
    if (!canWrite) {
      throw StateError('No data key of the dm scope is reachable here');
    }
    await _pendingFiles.send(
      others,
      file,
      mimeType: mimeType,
      width: width,
      height: height,
      replyTag: _replyTag(others, replyTo),
      transfer: transfer,
      hasLeft: hasLeft,
    );
  }

  /// The files of [conversation] that are on their way to the servers, that no
  /// server answered for yet, or that were refused since.
  List<PendingFile> pendingFilesOf(Conversation conversation) =>
      _pendingFiles.of(conversation.id);

  /// Gives up on [file], and stops it when it is on its way.
  Future<void> cancelFile(PendingFile file) => _pendingFiles.cancel(file);

  Future<void> retryFile(PendingFile file) => _pendingFiles.retry(file);

  /// The file of [message] when this session already opened it.
  LocalFile? openedFile(ChatMessage message) => _downloads.opened(message);

  /// How far the file of [message] is, null when it is not being opened.
  FileTransfer? openingOf(ChatMessage message) => _downloads.openingOf(message);

  /// The file of [message], from this device when it was opened or sent
  /// here, or else downloaded and decrypted, then kept. Throws a
  /// [ChatFileException] when no server has it, it is not what the message
  /// names, or the transfer of [openingOf] was stopped.
  Future<LocalFile> openFile(ChatMessage message) => _downloads.open(message);

  FileCopy? _fileCopyOf(String id) =>
      FileCopy.tryDecode(_state[fileCopyOf(id)]?.content);

  /// The headers of the messages whose file has a copy, the latest first.
  List<MessageHeader> _copiedHeaders() => [
    for (final name in _state.names)
      if (messageOfFileCopy(name) case final id? when _fileCopyOf(id) != null)
        ?_index[id],
  ]..sort((a, b) => b.compareTo(a));

  /// The copy of the file of [message], if any. On a new device the message may
  /// come before it: one of a past day waits a while for the data relays, since
  /// its addresses may be of no use and cost the identity a signature.
  Future<FileCopy?> _findFileCopy(
    ChatMessage message,
    FileTransfer transfer,
  ) async {
    final known = _fileCopyOf(message.id);
    final isRecent = message.createdAt > _now() - _day;
    if (known != null || _histories.isDataRead || isRecent) return known;
    final waited = Completer<void>();
    final timer = Timer(delays.fileCopy, waited.complete);
    await Future.any([waited.future, _histories.dataRead, transfer.stopped]);
    timer.cancel();
    return _fileCopyOf(message.id);
  }

  /// See [FileCopies.uncopied]. A message that disappears has no copy: it would
  /// stay on a server when no device is there to delete it. Nor has what a
  /// stranger sent.
  Stream<ChatMessage> _uncopiedFiles({required bool all}) async* {
    final here = await store.filesHere();
    final pages = pagesOf(
      where: (header) {
        final isMine = header.sender == me;
        if (header.expiresAt != null || isBlocked(header.sender)) return false;
        if (!here.contains(header.id) && !(all && isMine)) return false;
        if (_fileCopyOf(header.id) != null) return false;
        final conversation = _conversations[header.conversationId];
        return isMine || conversation != null && !isRequest(conversation);
      },
    );
    await for (final page in pages) {
      for (final message in page) {
        if (message.file != null) yield message;
      }
    }
  }

  /// See [FileCopies.seal]. A new copy has a key of its own.
  Future<(FileCopy, LocalFile)?> _sealFile(
    String id,
    FileTransfer transfer,
  ) async {
    final header = _index[id];
    if (header == null) return null;
    final known = _fileCopyOf(id);
    try {
      final kept = await store.file(id);
      if (kept == null && known != null) {
        for (final server in known.servers) {
          final cut = CutDownload();
          try {
            final hash = known.sha256;
            return (
              known,
              (await _downloads.downloadBlob(server, hash, transfer, cut))!,
            );
          } on LocalFileException {
            rethrow;
          } on Exception {
            if (transfer.isStopped) return null;
          } finally {
            await cut.discard();
          }
        }
        return null;
      }
      final message = (await _bodiesOf([header]))[id];
      final file = message?.file;
      if (message == null || file == null) return null;
      final clear = kept ?? await _downloads.download(message, file, transfer);
      try {
        final key = known?.key ?? randomBytes(32);
        final nonce = known?.nonce ?? randomBytes(12);
        final sealed = await encryptFile(clear, key: key, nonce: nonce);
        final copy =
            known ??
            FileCopy(
              servers: const [],
              sha256: sealed.hash,
              key: key,
              nonce: nonce,
              fileKey: _uploads.newKey(),
            );
        if (copy.sha256 == sealed.hash) return (copy, sealed.file);
        await sealed.file.discard();
        return null;
      } finally {
        if (kept == null) await clear.discard();
      }
    } on LocalFileException {
      // no room on this device
      return null;
    } on ChatFileException {
      return null;
    }
  }

  /// See [FileCopies.save].
  Future<void> _saveCopy(String id, FileCopy copy) async {
    final before = _fileCopyOf(id);
    final isReplaced = before != null && before.sha256 != copy.sha256;
    if (!holds(id) || isReplaced) return _uploads.deleteCopy(copy);
    _state.set(fileCopyOf(id), copy.encode());
    final left = before?.servers.whereNot(copy.servers.contains).toList();
    if (left != null) unawaited(_uploads.deleteCopy(before!.at(left)));
  }

  /// Another device copied the same file, and [content] took the place of
  /// [before]: what that one names is of no use any more.
  void _dropReplacedCopy(String? before, String content) {
    final replaced = FileCopy.tryDecode(before);
    if (replaced == null) return;
    if (FileCopy.tryDecode(content)?.sha256 == replaced.sha256) return;
    unawaited(_uploads.deleteCopy(replaced));
  }

  /// The message [id] left: the copy of its file does too, for each device.
  void _forgetFileCopy(String id) {
    final copy = _fileCopyOf(id);
    final forgetting = _state.forget(fileCopyOf(id));
    if (forgetting == null) return;
    unawaited(_writing(forgetting));
    if (copy != null) unawaited(_uploads.deleteCopy(copy));
  }

  /// Has the servers drop the files of the notes to oneself and the copies of
  /// the others, which nobody else opens, for an account that is about to go
  /// with its keys. What a server did not drop within [limit] stays there.
  Future<void> deleteOwnFiles({required Duration limit}) async {
    await _fileCopies.close();
    final copies = [
      for (final header in _copiedHeaders()) _fileCopyOf(header.id)!,
    ];
    final id = conversationIdOf({me});
    final notes = await _bodiesOf(
      _index.headers.where((header) => header.conversationId == id),
    );
    final files = notes.values.where((note) => note.file != null).toList();
    const atOnce = 4;
    await Future.wait([
      for (var first = 0; first < atOnce; first++) ...[
        _deleteFiles([
          for (var i = first; i < files.length; i += atOnce) files[i],
        ]),
        () async {
          for (var i = first; i < copies.length; i += atOnce) {
            await _uploads.deleteCopy(copies[i]);
          }
        }(),
      ],
    ]).timeout(limit, onTimeout: () => const []);
  }

  /// The `dm` keys this device reaches, those that were replaced included.
  List<NostrSigner> get _dataKeysHere => [
    for (final key in list.keysOf(kDmScope)) ?dataSigners.signerOf(key.pubkey),
  ];

  /// Sends a message of the identity to [others] and keeps it. Unless it
  /// [stays], it expires with the timer of the conversation.
  ///
  /// The copies keep [fileKey], which uploaded the file it names, and which
  /// [opening] gives.
  Future<Nip01Event> _sendMessage(
    Set<String> others, {
    required int kind,
    required String content,
    List<List<String>> tags = const [],
    bool stays = false,
    String? fileKey,
    OpeningFile? opening,
  }) async {
    final conversationId = conversationIdOf({me, ...others});
    final conversation = _conversations[conversationId];
    final at = _nextSendTime();
    final rumor = _rumorFor(
      others,
      kind: kind,
      content: content,
      tags: [
        ...tags,
        ...orderTagsOf(
          at,
          conversation == null ? null : _lastHeaderOf(conversation),
        ),
      ],
      createdAt: at ~/ 1000,
    );
    final timer = stays ? 0 : disappearAfter(conversationId);
    final expiresAt = timer > 0 ? rumor.createdAt + timer : null;
    if (fileKey != null) _fileKeys[rumor.id] = fileKey;
    final Map<String, String> copies;
    try {
      copies = await _publishRumor(rumor, others, expiresAt);
    } catch (_) {
      _fileKeys.remove(rumor.id);
      rethrow;
    }
    if (fileKey != null) await store.putFileKey(rumor.id, fileKey);
    if (opening != null) _downloads.expect(rumor.id, opening);
    await _keepMessage(rumor, expiresAt: expiresAt, copies: copies);
    return rumor;
  }

  /// Now, in milliseconds, and after what this device sent before.
  int _nextSendTime() =>
      _lastSentAt = max(DateTime.now().millisecondsSinceEpoch, _lastSentAt + 1);

  Nip01Event _rumorFor(
    Set<String> others, {
    required int kind,
    String content = '',
    List<List<String>> tags = const [],
    int? createdAt,
  }) {
    final recipients = others.difference({me});
    return Nip01Event(
      pubkey: me,
      kind: kind,
      tags: [
        for (final pubkey in recipients.isEmpty ? {me} : recipients)
          ['p', pubkey],
        ...tags,
      ],
      content: content,
      createdAt: createdAt,
    );
  }

  /// Sends [rumor] to each of [others] and keeps it under each data key.
  /// Gives the event that holds it under each data key.
  Future<Map<String, String>> _publishRumor(
    Nip01Event rumor,
    Set<String> others,
    int? expiresAt,
  ) async {
    final wrapped = await _wrapRumor(rumor, others, expiresAt);
    await _publishWrapped(wrapped);
    return _idsOf(wrapped.copies);
  }

  /// [rumor] wrapped for each of [others] and copied under each data key.
  Future<_Wrapped> _wrapRumor(
    Nip01Event rumor,
    Set<String> others,
    int? expiresAt,
  ) async {
    final keys = writableKeys;
    if (keys.isEmpty) {
      throw StateError('No data key of the dm scope is reachable here');
    }
    return (
      rumor: rumor,
      wraps: [
        for (final recipient in others.difference({me}))
          (recipient, await _wrap(rumor, recipient, expiresAt)),
      ],
      copies: [for (final key in keys) await _copy(rumor, key, expiresAt)],
    );
  }

  Future<void> _publishWrapped(_Wrapped wrapped) async {
    for (final (recipient, wrap) in wrapped.wraps) {
      await _publishWrap(wrap, recipient);
    }
    if (_isMessage(wrapped.rumor)) {
      await deliveries.follow(wrapped.rumor.id, {
        for (final (recipient, wrap) in wrapped.wraps) recipient: wrap.event.id,
      });
    }
    for (final copy in wrapped.copies) {
      await _publishData(copy);
    }
    if (_isMessage(wrapped.rumor) && wrapped.wraps.isEmpty) {
      await deliveries.follow(
        wrapped.rumor.id,
        _idsOf(wrapped.copies),
        areCopies: true,
      );
    }
  }

  static bool _isMessage(Nip01Event rumor) =>
      rumor.kind == kChatMessageKind || rumor.kind == kFileMessageKind;

  Future<void> _publishWrap(KeyedWrap wrap, String recipient) async {
    await _markKnown(wrap.event);
    await wrapKeys.publish(
      wrap,
      relaySet: UrlSet.dm(recipient),
      account: me,
      openTo: relaysOpenTo(recipient),
    );
  }

  /// The relays that refused [message] from someone they do not know, by
  /// recipient: one of them may take it once it knows who writes.
  Map<String, Set<RelayUrl>> relaysAskingWho(ChatMessage message) => {
    if (canWrite && !message.isNote)
      for (final MapEntry(key: recipient, value: state)
          in deliveries.of(message.id).entries)
        if (state == DeliveryState.failed)
          if (_askingWho(message.id, recipient) case final relays
              when relays.isNotEmpty)
            recipient: relays,
  };

  Set<RelayUrl> _askingWho(String messageId, String recipient) => {
    for (final MapEntry(key: relay, value: answer) in {
      ...?deliveries.answersOf(messageId, recipient),
    }.entries)
      if (answer != null && mayDependOnSender(answer)) relay,
  }.difference(relaysOpenTo(recipient));

  /// Lets [relays], by recipient, know who writes to each of them, from now on
  /// and on each device of the user, then sends [message] again.
  Future<void> sendOpenly(
    ChatMessage message,
    Map<String, Set<RelayUrl>> relays,
  ) async {
    if (!canWrite) {
      throw StateError('No data key of the dm scope is reachable here');
    }
    relays.forEach(
      (recipient, added) => _state.setSetting(personOf(recipient), {
        kOpenTo: [
          ...{...relaysOpenTo(recipient), ...added},
        ],
      }),
    );
    await sendAgain(message);
  }

  /// Sends [message] again to those it did not reach, where they receive
  /// messages by now, or the copies of a note to the data relays. One identity
  /// signature for each wrap that this device no longer has, or no longer has
  /// the key of.
  Future<void> sendAgain(ChatMessage message) async {
    final missed = deliveriesOf(message.id);
    if (message.isNote) return _copyAgain(message.id, missed.keys);
    await findMessageRelays(missed.keys.toSet(), refresh: true);
    for (final MapEntry(key: recipient, value: state) in missed.entries) {
      if (_disposed || _isPast(message.expiresAt)) return;
      // it would fail the same way
      if (state == DeliveryState.failed &&
          _recipients.isUnreachable(recipient)) {
        continue;
      }
      // it arrived, or the message was taken back
      if (!deliveriesOf(message.id).containsKey(recipient)) continue;
      final wrapId = deliveries.wrapOf(message.id, recipient);
      final wrap =
          await _queuedWrap(wrapId) ??
          await _wrap(message.rumor, recipient, message.expiresAt);
      // the queue never asks again a relay that refused
      if (wrapId != null) await wrapKeys.remove(wrapId, account: me);
      if (!holds(message.id)) return;
      await _publishWrap(wrap, recipient);
      await deliveries.follow(message.id, {recipient: wrap.event.id});
      await scheduled.handOver(message.id, recipient);
    }
  }

  Future<void> _copyAgain(String id, Iterable<String> dataPubkeys) async {
    for (final pubkey in dataPubkeys) {
      final copyId = deliveries.wrapOf(id, pubkey);
      // another copy arrived, or the note was deleted
      if (copyId == null) return;
      await outbox.sendAgain(copyId);
      if (!holds(id) || deliveries.wrapOf(id, pubkey) == null) return;
      await deliveries.follow(id, {pubkey: copyId}, areCopies: true);
    }
  }

  /// With the work it lacks when an older version of iolite made it.
  Future<KeyedWrap?> _queuedWrap(String? wrapId) async {
    if (wrapId == null) return null;
    final key = wrapKeys[wrapId];
    final record = await queue.get(wrapId, account: me);
    if (key == null || record == null) return null;
    final wrap = await signWithWork(record.event, key, work: wrapWork);
    return (event: wrap, key: key);
  }

  /// Those the message [id] did not reach yet, see [Deliveries.of].
  Map<String, DeliveryState> deliveriesOf(String id) => {
    ...scheduled.deliveriesOf(id),
    ...deliveries.of(id),
  };

  /// Whether a relay of each recipient of [message] took it, or a data relay a
  /// copy of a note, as far as this device knows.
  bool hasArrived(ChatMessage message) =>
      deliveriesOf(message.id).isEmpty && deliveries.hasArrived(message.id);

  /// The id of each of [copies] by its data key.
  static Map<String, String> _idsOf(List<Nip01Event> copies) => {
    for (final copy in copies) copy.pubkey: copy.id,
  };

  Future<void> _publishData(Nip01Event event) async {
    await _markKnown(event);
    await outbox.publish(event);
  }

  Future<void> _markKnown(Nip01Event event) async {
    _knownEvents.add(event.id);
    await store.markKnown(event.id);
  }

  /// [rumor] sealed by the identity and wrapped for [recipient]. NIP-17: one
  /// that disappears has its `expiration` on the wrap, and on the seal in
  /// case it leaks.
  Future<KeyedWrap> _wrap(
    Nip01Event rumor,
    String recipient,
    int? expiresAt,
  ) async {
    final expiration = [
      if (expiresAt != null) ['expiration', '$expiresAt'],
    ];
    // dostr_nip59 seals without tags, and does not give the key of a wrap
    final seal = await identity.sign(
      Nip01Event(
        pubkey: me,
        kind: GiftWrap.kSealEventKind,
        tags: expiration,
        content: await identity.encryptNip44(
          plaintext: rumor.withoutSig().toJsonString(),
          recipientPubkey: recipient,
        ),
        createdAt: _upToTwoDaysBefore(rumor.createdAt),
      ),
    );
    final key = signerFactory.createWithNewKeyPair();
    final wrap = await signWithWork(
      Nip01Event(
        pubkey: key.publicKey,
        kind: GiftWrap.kGiftWrapEventKind,
        tags: [
          ['p', recipient],
          ...expiration,
        ],
        content: await key.encryptNip44(
          plaintext: seal.toJsonString(),
          recipientPubkey: recipient,
        ),
        createdAt: _upToTwoDaysBefore(rumor.createdAt),
      ),
      key,
      work: wrapWork,
    );
    return (event: wrap, key: key);
  }

  /// [rumor] as [key] keeps it. Its recipients know its exact times, which
  /// would point them to the data key: the event shows blurred ones.
  Future<Nip01Event> _copy(Nip01Event rumor, NostrSigner key, int? expiresAt) =>
      _record(
        key,
        {'rumor': rumor.withoutSig().toJson(), 'fileKey': ?_fileKeys[rumor.id]},
        expiresAt: expiresAt,
        before: rumor.createdAt,
      );

  Future<Nip01Event> _record(
    NostrSigner key,
    Map<String, Object?> content, {
    required int? expiresAt,
    required int before,
  }) => sealData(
    key,
    kind: kDataRecordKind,
    tags: [
      if (expiresAt != null)
        ['expiration', '${(expiresAt / _day).ceil() * _day}'],
    ],
    content: {...content, 'expiration': ?expiresAt},
    createdAt: _upToTwoDaysBefore(before),
  );

  static const _day = 24 * 60 * 60;

  static final _random = Random.secure();

  static int _upToTwoDaysBefore(int createdAt) =>
      createdAt - _random.nextInt(2 * _day) - 1;

  /// Writes under [key] what the user wrote for themselves and that it does
  /// not hold on this device: the copy of each message and reaction, sent or
  /// received, and the current state.
  Future<void> copyTo(NostrSigner key) async {
    bool isHeld(String id) => outbox.holds(_copies[id]?[key.publicKey]);
    Future<String> publish(Nip01Event rumor, {int? expiresAt}) async {
      final copy = await _copy(rumor, key, expiresAt);
      if (!_disposed) await _publishData(copy);
      return copy.id;
    }

    await for (final page in pagesOf(where: (_) => true)) {
      for (final message in page) {
        if (_disposed) return;
        if (isHeld(message.id) || _isPast(message.expiresAt)) continue;
        final copyId = await publish(
          message.rumor,
          expiresAt: message.expiresAt,
        );
        if (!_disposed && holds(message.id)) {
          await _keepCopies(message.id, {key.publicKey: copyId});
        }
      }
    }
    for (final entry in scheduled.waiting) {
      if (_disposed) return;
      if (isHeld(entry.id)) continue;
      final copy = await _scheduledCopy(entry, key);
      if (_disposed || !scheduled.has(entry.id)) continue;
      await _publishData(copy);
      await _keepCopies(entry.id, {key.publicKey: copy.id});
    }
    for (final reaction in _index.reactions.toList()) {
      if (_disposed) return;
      if (isHeld(reaction.id)) continue;
      final expiresAt = _index[reaction.target]?.expiresAt;
      if (_isPast(expiresAt)) continue;
      final copyId = await publish(reaction.rumor, expiresAt: expiresAt);
      if (!_disposed && _index.hasReaction(reaction.id)) {
        await _keepCopies(reaction.id, {key.publicKey: copyId});
      }
    }
    await _state.copyTo(key);
  }

  void markRead(Conversation conversation) {
    final last = _lastHeaderOf(conversation);
    if (last == null || last.order <= markerOf(conversation)) return;
    _state.set(readMarkerOf(conversation.id), '${last.order}');
  }

  void setDraft(String conversationId, String text) =>
      _state.set(draftOf(conversationId), text);

  /// Has the draft of [conversationId] answer [message], or nothing when it is
  /// null.
  void setDraftReply(String conversationId, ChatMessage? message) =>
      _state.set(draftReplyOf(conversationId), message?.id ?? '');

  /// What the user sends to the conversation from now on disappears after
  /// [seconds], for the others as for the user, or stays when it is 0.
  void setDisappearAfter(String conversationId, int seconds) => _setSettings(
    conversationId,
    {kDisappearAfter: seconds > 0 ? seconds : null},
  );

  /// Sets the [changes] in the settings of [conversationId] at once. Null
  /// takes a setting away.
  void _setSettings(String conversationId, Map<String, Object?> changes) {
    if (!canWrite) {
      throw StateError('No data key of the dm scope is reachable here');
    }
    _state.setSetting(settingsOf(conversationId), changes);
  }

  /// Hides or shows again the messages of [pubkey]. The list is state of the
  /// data keys: the identity signs nothing and nobody else can read it.
  void setBlocked(String pubkey, bool blocked) {
    if (pubkey == me) return;
    if (!canWrite) {
      throw StateError('No data key of the dm scope is reachable here');
    }
    final next = {...this.blocked};
    if (!(blocked ? next.add(pubkey) : next.remove(pubkey))) return;
    _state.set(kBlockedState, jsonEncode(next.toList()..sort()));
    if (blocked) {
      // their conversation is hidden: nothing would show what still goes out
      for (final entry in scheduledIn(conversationWith({pubkey}))) {
        unawaited(scheduled.withdraw(entry.id));
      }
    }
    unawaited(_writing(_readLasts()));
  }

  /// Gives [pubkey] a [name] and a [note], on each device of the user and
  /// nowhere else. Null leaves one as it is, and an empty one goes.
  void describe(String pubkey, {String? name, String? note}) {
    if (!canWrite) {
      throw StateError('No data key of the dm scope is reachable here');
    }
    String? kept(String text) => text.isEmpty ? null : text;
    _state.setSetting(personOf(pubkey), {
      if (name != null) kGivenName: kept(cleanSubject(name)),
      if (note != null) kPersonNote: kept(note.trim()),
    });
  }

  /// Publishes a NIP-56 report of [pubkey], public and signed by the
  /// identity. One identity signature.
  Future<void> report(
    String pubkey,
    ReportType type, {
    String details = '',
  }) async {
    final event = await identity.sign(
      Nip01Event(
        pubkey: me,
        kind: kReportKind,
        tags: [
          ['p', pubkey, type.name],
        ],
        content: details,
      ),
    );
    await queue.publish(
      event,
      relaySet: UrlSet.fallback([
        UrlSet.outbox(me),
        UrlSet.explicit(fallbacks),
      ]),
      account: me,
    );
  }

  static int _now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  void _changed() {
    _contacts = null;
    if (_disposed || _notifyTimer != null) return;
    _notifyTimer = Timer(const Duration(milliseconds: 50), () {
      _notifyTimer = null;
      if (!_disposed) notifyListeners();
    });
  }

  /// Sends what still waits for its timer, then stops listening.
  Future<void> close() async {
    _closing = true;
    if (!_closeAsked.isCompleted) _closeAsked.complete();
    _transfers.stopAll();
    await _opening.catchError((_) {});
    await _relays.announcing;
    _fileCopyTimer?.cancel();
    // before the state goes out: it says where the copies are
    await _fileCopies.close();
    _state.cancel();
    _deletions.cancel();
    _expiryTimer?.cancel();
    _unmuteTimer?.cancel();
    _pendingFiles.cancelTimer();
    _copyTimer?.cancel();
    _relays.cancel();
    _newRelays.cancel();
    await _followsFound?.cancel();
    await _histories.close();
    await scheduled.close();
    await _state.flush();
    await _deletions.flush();
    _disposed = true;
    await Future.wait(_writes.toList());
    await _downloads.close();
    // first, since a check waits for the outbox
    await outbox.close();
    await _dataRelayChecks.close();
    deliveries.close();
    _ownHttpClient?.close();
    _notifyTimer?.cancel();
    super.dispose();
  }
}
