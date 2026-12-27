import 'dart:async';
import 'dart:collection' show ListQueue;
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
import '../config.dart';
import '../data_keys/data_events.dart';
import '../data_keys/data_key_list.dart';
import '../data_keys/data_outbox.dart';
import '../data_keys/data_relay_checks.dart';
import '../data_keys/data_signers.dart';
import '../delays.dart';
import '../deletions.dart';
import '../link_previews.dart';
import '../server_list_editor.dart';
import '../storage/local_file.dart';
import 'chat_store.dart';
import 'deliveries.dart';
import 'file_cipher.dart';
import 'file_copies.dart';
import 'file_servers.dart';
import 'file_transfer.dart';
import 'message_relays.dart';
import 'models.dart';
import 'pending_file.dart';
import 'refusing_servers.dart';
import 'relay_history.dart';
import 'relay_silences.dart';
import 'relay_watch.dart';
import 'scheduled.dart';
import 'scheduler_client.dart';
import 'scheduler_directory.dart';
import 'wrap_keys.dart';

/// NIP-02: the people an identity follows.
const kFollowListKind = 3;

enum ChatFileProblem {
  /// Over [kMaxFileBytes].
  tooLarge,

  /// Over what each server takes.
  tooLargeForServers,

  /// No server took the file.
  notUploaded,

  /// No server gave the file.
  notFound,

  /// No server gave the file of a message older than some keep files.
  gone,

  /// What came is not the file the message names, or does not decrypt.
  damaged,

  /// This device did not write it, for want of room most often.
  notWritten,

  /// The user stopped it on its way.
  stopped,

  /// The user gave a folder in its place.
  folder,
}

typedef _OpeningFile = ({Future<LocalFile> file, FileTransfer transfer});

class ChatFileException implements Exception {
  final ChatFileProblem problem;

  /// What the servers answered, when they did, or the device.
  final String? details;

  const ChatFileException(this.problem, [this.details]);

  @override
  String toString() =>
      'ChatFileException: ${problem.name}${details == null ? '' : ', $details'}';
}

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

  /// For what dostr_blossom does not ask a file server. Null to make one,
  /// closed with this.
  final http.Client? httpClient;
  http.Client? _ownHttpClient;
  late final _fileRequests = FileServerRequests(
    httpClient ?? (_ownHttpClient = http.Client()),
  );
  final ChatStore store;

  /// Where the data keys keep what they sign: the private relays of the
  /// identity (NIP-37).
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

  /// Whether other devices reach a relay too, see [_onTried].
  final bool Function(RelayUrl relay) isPublic;

  late final deliveries = Deliveries(
    store: store.store,
    queue: queue,
    account: me,
    patience: delays.delivery,
    onChanged: _changed,
  );

  late final _fileCopies = FileCopies(
    store: store,
    requests: _fileRequests,
    me: me,
    servers: _copyServers,
    openServers: _openServers,
    copies: () => {
      for (final header in _copiedHeaders()) header.id: _fileCopyOf(header.id)!,
    },
    uncopied: _uncopiedFiles,
    holds: holds,
    seal: _sealFile,
    upload: _uploadCopy,
    save: _saveCopy,
    every: delays.fileCheck,
    patience: delays.silentRelay,
  );
  Timer? _fileCopyTimer;

  late final _refusingServers = RefusingServers(
    store: store,
    blossom: blossom,
    signerFactory: signerFactory,
    onChanged: _changed,
    closed: _closeAsked.future,
  );

  /// Where the identity puts its files (kind 10063), as last read.
  List<String> _ownFileServers = const [];

  /// Those that take files from any key.
  late final _openServers = {...defaultFileServers, ...spareFileServers};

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

  /// Where the schedulers are looked for, null for the usual relays.
  final List<RelayUrl>? schedulerIndexers;

  /// The longest the copy of what the identity opened waits for those of the
  /// other devices, see [_toCopy].
  final Duration copyWait;
  final Delays delays;

  /// Where a report goes when the identity has no relay list.
  final List<String> fallbacks;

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

  /// Asks the relays each time, and shares what it finds with
  /// [dmRelaysFetcher].
  late final _newestDmRelays = DmRelaysFetcher(
    reqs: reqs,
    nip65Fetcher: switch (dmRelaysFetcher.nip65Fetcher) {
      final nip65? => Nip65Fetcher(
        reqs: reqs,
        relays: nip65.relays,
        cache: nip65.cache,
        checks: nip65.checks,
        maxAge: Duration.zero,
      ),
      null => null,
    },
    relays: dmRelaysFetcher.relays,
    cache: dmRelaysFetcher.cache,
    checks: dmRelaysFetcher.checks,
    maxAge: Duration.zero,
  );

  /// Asks the indexers alone, for strangers: a relay they name may be theirs,
  /// and would learn when the user reads them.
  late final _indexedDmRelays = DmRelaysFetcher(
    reqs: reqs,
    relays: dmRelaysFetcher.relays,
    cache: dmRelaysFetcher.cache,
    maxAge: Duration.zero,
  );

  /// Those no relay takes messages for, as relays answered.
  final _unreachable = <String>{};

  /// See [unannouncedIn].
  final _unannounced = <String>{};

  DataKeyList list;
  var _started = false;
  Future<void> _opening = Future.value();
  var _closing = false;
  Future<void> _filling = Future.value();

  /// What a relay said when it ended the subscription of a data key.
  final _unread = <RelayUrl, String>{};
  List<RelayUrl> _identityRelays = [];

  /// What a relay said when it ended the subscription of the identity.
  final _unreadMessages = <RelayUrl, String>{};

  /// The relays that gave the identity the messages they have.
  final _serving = <RelayUrl>{};

  /// The kind 10050 [_identityRelays] comes from.
  Nip01Event? _messageRelayList;
  int get _dmRelaysAt => _messageRelayList?.createdAt ?? 0;

  /// Those of the relay list of the identity (kind 10002). Other clients sent
  /// messages there, without a kind 10050 to go by, so they are read too.
  /// Nothing announces them, and what they refuse is not shown.
  List<RelayUrl> _listedRelays = [];

  /// The kind 10002 [_listedRelays] comes from.
  Nip01Event? _relayList;

  /// Where the gift wraps of the identity are read and deleted.
  List<RelayUrl> get wrapRelays =>
      {..._identityRelays, ..._listedRelays}.toList();

  /// The last one its relays were asked for, see [_register].
  String? _registered;
  Future<void> _announcing = Future.value();
  final _closeAsked = Completer<void>();
  Timer? _lookupTimer;
  var _lookupFailures = 0;
  var _lookingUp = false;

  final _conversations = <String, Conversation>{};

  /// Every message, read or not.
  final _headers = <String, MessageHeader>{};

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
  final _expiring = <String, MessageHeader>{};

  final _reactions = <String, Reaction>{};

  /// The reactions by the message they name. One may wait there for a message
  /// that comes after it.
  final _reactionsTo = <String, List<Reaction>>{};

  /// The event that holds the copy of a sent message or reaction under each
  /// data key, by rumor id.
  final _copies = <String, Map<String, String>>{};

  /// The messages and reactions taken back, each as [deletionOf] names it.
  final _deleted = <String>{};

  /// For the id of each message an edit took the place of, the version that
  /// did, by who said so. Only the author of that version is believed.
  final _editsOf = <String, Map<String, String>>{};

  /// The other way: the messages each version may have taken the place of.
  final _editedFrom = <String, Set<String>>{};

  /// The messages that say they come after the message of each id.
  final _followers = <String, Set<String>>{};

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

  /// Whether the data relays gave what they hold: the copies other devices
  /// made of what the identity opened.
  var _dataRead = false;

  /// Completes once they did.
  var _dataReading = Completer<void>();

  /// The data keys whose relays did not give it yet.
  final _dataUnread = <String>{};

  /// Those of the store that no signer opened yet, by id.
  final _unopened = <String>{};
  final _state = <String, StateEntry>{};
  final _dirtyState = <String>{};

  /// What each data key has yet to delete, as the NIP-09 tags that name it.
  final _stale = <String, Set<(String, String)>>{};
  StateEntry? _blockedEntry;
  Set<String> _blocked = const {};

  /// The files opened in this session, decrypted, by message id. Where they are
  /// held in memory, the oldest leave first once they weigh more than
  /// [_maxFilesInMemory].
  final _files = <String, LocalFile>{};
  final _openingFiles = <String, _OpeningFile>{};
  var _filesInMemory = 0;
  static const _maxFilesInMemory = 64 * 1024 * 1024;

  /// The private key that uploaded the file of a message the user sent, when
  /// it was made for that file, by rumor id.
  final _fileKeys = <String, String>{};

  /// What the identity signed to read the files of each of its inbox servers,
  /// by origin.
  final _readTokens = <String, ({String header, int expiresAt})>{};

  final _pendingFiles = <String, PendingFile>{};

  /// Those no server answered for, shown until they are sent.
  final _waitingFiles = <String>{};
  var _sendingWaiting = false;
  var _fileFailures = 0;
  Timer? _fileTimer;

  Set<String> _follows = const {};
  StreamSubscription<Nip01Event>? _followsFound;

  /// The members of the conversations the user takes part in, null until it is
  /// asked for.
  Set<String>? _contacts;

  final _histories = <RelayHistory>[];

  /// What is on its way to the store, which closes after [close].
  final _writes = <Future<void>>{};
  Timer? _stateTimer;
  Timer? _deletionTimer;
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
  }) : defaultScheduler = defaultScheduler ?? proposedScheduler,
       proposedFileServer =
           proposedFileServer ?? (fileServer == '' ? null : fileServer) {
    outbox.relays = dataRelays;
  }

  String get me => identity.publicKey;

  /// [identity], for what nothing on this device should keep.
  NostrSigner get uncachedIdentity => _uncached(identity);

  /// False once relays answered that the identity has no kind 10050.
  bool hasDmRelays = true;

  List<RelayUrl> get identityRelays => _identityRelays;

  /// What each message relay that does not serve the identity said.
  Map<RelayUrl, String> get messageRelayRefusals => {
    for (final relay in identityRelays) relay: ?_unreadMessages[relay],
  };

  /// The message relays that stopped answering for good.
  Set<RelayUrl> get goneMessageRelays => _silences.goneAmong(identityRelays);

  bool servesIdentity(RelayUrl relay) => _serving.contains(relay);

  /// The private relays of the identity. Empty while they are not known: what
  /// the data keys sign then waits on this device.
  List<RelayUrl> get dataRelays => outbox.relays;

  /// What each data relay that refuses a data key said.
  Map<RelayUrl, String> get dataRelayRefusals => {
    for (final relay in dataRelays)
      relay: ?(outbox.refusalOf(relay) ?? _unread[relay]),
  };

  /// The data relays that do not keep what they take.
  Set<RelayUrl> get forgetfulDataRelays => _dataRelayChecks.forgetful;

  /// The data relays that stopped answering for good.
  Set<RelayUrl> get goneDataRelays => _silences.goneAmong(dataRelays);

  /// The servers the identity lists that refuse the files it sends, since these
  /// are encrypted.
  Set<String> get refusingFileServers => {
    for (final server in _ownFileServers)
      if (_refusingServers.has(server)) server,
  };

  /// Whether [server] takes a file from this device. It is sent one.
  Future<bool> takesFiles(String server) {
    final taken = _refusingServers.takesFiles(server);
    unawaited(_writing(taken));
    return taken;
  }

  /// Puts the files where [list] says, a kind 10063 that the identity just
  /// published or read.
  void useFileServers(Nip01Event? list) {
    _setFileServers([if (list != null) ...blossomServersOf(list)]);
    if (_started && !_closing) {
      unawaited(_writing(_refusingServers.ask(_ownFileServers)));
    }
  }

  void _setFileServers(List<String> servers) {
    if (listEquals(servers, _ownFileServers)) return;
    _ownFileServers = servers;
    _changed();
  }

  Future<List<String>> _readFileServers() async {
    final servers = await blossomServersFor(blossomServers, me, fallback: []);
    _setFileServers(servers);
    return servers;
  }

  Future<void> _checkFileServers() async {
    final List<String> servers;
    try {
      servers = await _readFileServers();
    } on StateError {
      // the relays are closed before the answer came
      return;
    }
    if (!_closing) await _writing(_refusingServers.ask(servers));
  }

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
    _setSetting(settingsOf(conversation.id), {kAccepted: true});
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
  /// from another client.
  int readAt(Conversation conversation) {
    var at = _markerOf(conversation.id);
    for (final header in conversation.headers.reversed) {
      if (header.order <= at) break;
      if (header.sender == me) at = max(at, _seenBefore(header));
    }
    return at;
  }

  /// Up to where the sender of [header] had read. Other clients do not say it:
  /// all that goes before counts.
  int _seenBefore(MessageHeader header) {
    if (header.followsNothing) return 0;
    final after = header.after;
    if (after == null) return header.order;
    return _headers[_heldIdOf(after)]?.order ?? header.afterAt ?? header.order;
  }

  /// A marker written in seconds covers its whole second.
  int _markerOf(String conversationId) {
    final at =
        int.tryParse(_state[readMarkerOf(conversationId)]?.content ?? '') ?? 0;
    return at < _inSecondsBelow ? at * 1000 + 999 : at;
  }

  /// A time in seconds stays below it until the year 5138, one in
  /// milliseconds is above it since 1973.
  static const _inSecondsBelow = 100000000000;

  /// Where [message] goes in its conversation, see [MessageHeader.order].
  int orderOf(ChatMessage message) =>
      _headers[message.id]?.order ?? message.time;

  int unreadOf(Conversation conversation) {
    final since = readAt(conversation);
    return conversation.headers.reversed
        .takeWhile((header) => header.order > since)
        .where((header) => header.sender != me && !isBlocked(header.sender))
        .length;
  }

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

  /// Those the user gave a name.
  List<String> get named => [
    for (final state in _state.keys)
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
  bool holds(String id) => _headers.containsKey(id);

  bool isRead(String id) => _messages.containsKey(id);

  bool get hasUnreadBack => _messages.length < _headers.length;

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
  List<Reaction> _reactionsToAll(ChatMessage message) => [
    for (final id in _versionsOf(message.id, message.sender))
      ...?_reactionsTo[id],
  ];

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
    final held = _heldIdOf(id);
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
      _versionsOf(message.id, message.sender).length > 1;

  bool isGroup(Conversation conversation) =>
      conversation.othersThan(me).length > 1;

  /// Those of [conversation] whom no relay takes messages for, see
  /// [lookUpMessageRelays]. Nothing is sent to them. Unknown until
  /// [findMessageRelays] ran, and while no relay answers.
  Set<String> unreachableIn(Conversation conversation) =>
      conversation.othersThan(me).intersection(_unreachable);

  /// Those of [conversation] who have no kind 10050, and whose messages go to
  /// the relays of their kind 10002, where they may not look. Known when
  /// [unreachableIn] is.
  Set<String> unannouncedIn(Conversation conversation) =>
      conversation.othersThan(me).intersection(_unannounced);

  /// False when nobody would get a message sent to [conversation].
  bool canReach(Conversation conversation) =>
      !_unreachable.containsAll(conversation.othersThan(me));

  /// Finds out where [pubkeys] receive messages, and which of them say it.
  /// With [refresh], the relays are asked again even if they just answered.
  Future<void> findMessageRelays(
    Set<String> pubkeys, {
    bool refresh = false,
  }) async {
    final strangers = pubkeys.where(isStranger).toSet();
    final (known, indexed) = await (
      lookUpMessageRelays(
        pubkeys.difference({me, ...strangers}),
        refresh ? _newestDmRelays : dmRelaysFetcher,
      ),
      lookUpMessageRelays(strangers, _indexedDmRelays),
    ).wait;
    for (final MapEntry(key: pubkey, value: found) in {
      ...known,
      ...indexed,
    }.entries) {
      if (found == null) continue;
      final (:relays, :isAnnounced) = found;
      // their own relays may have a kind 10050
      if (!isAnnounced && strangers.contains(pubkey)) continue;
      _unreachable.remove(pubkey);
      _unannounced.remove(pubkey);
      if (relays.isEmpty) {
        _unreachable.add(pubkey);
      } else if (!isAnnounced) {
        _unannounced.add(pubkey);
      }
    }
    _changed();
  }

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
    unawaited(_register());
    _changed();
    unawaited(_openLeftovers());
    unawaited(_sweepFiles());
    unawaited(_sendWaitingFiles());
    await _lookUp();
  }

  Future<void> _sweepFiles() async {
    try {
      await store.sweepFiles(
        hasMessage: (id) => holds(id) || scheduled.has(id),
        isPending: _pendingFiles.containsKey,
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
    await _refusingServers.open();
    await _silences.open();
    for (final MapEntry(key: eventId, value: rumorId)
        in (await store.knownEvents()).entries) {
      _knownEvents.add(eventId);
      if (rumorId.isNotEmpty) _rumorIn[eventId] = rumorId;
    }
    _follows = await store.follows();
    for (final file in await store.pendingFiles(newKey: _newFileKey)) {
      _pendingFiles[file.id] = file;
      _waitingFiles.add(file.id);
      conversationWith(file.others);
    }
    if (_knownEvents.isEmpty) await store.markCacheClean();
    _state.addAll(await store.state());
    _copies.addAll(await store.copies());
    _fileKeys.addAll(await store.fileKeys());
    _uncopied.addAll(await store.uncopied());
    _deleted.addAll(await store.deletions());
    (await store.edits()).forEach((deletion, into) {
      final at = deletion.indexOf(':');
      _noteEdit(deletion.substring(0, at), deletion.substring(at + 1), into);
    });
    for (final rumor in await store.reactions()) {
      final reaction = Reaction.tryFromRumor(rumor);
      if (reaction != null) _addReaction(reaction);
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
          _headers[id]?.conversationId == notes || laterNotes.contains(id),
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
    final relays = await store.messageRelays();
    if (relays != null) _useMessageRelays(relays);
    final relayList = await store.relayList();
    if (relayList != null) _useRelayList(relayList);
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
          _isPast(header.expiresAt) || _isGone(header.id, header.sender);
      (isGone ? gone : kept).add(header);
    }
    // those that came meanwhile are held already
    final stored = kept.whereNot((header) => holds(header.id)).toList()
      ..sort((a, b) => a.time.compareTo(b.time));
    stored.forEach(_hold);
    _place(stored, fresh: true);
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
      if (message.isEmpty) return headers.forEach(_unhold);
      final conversation = _conversations.putIfAbsent(
        id,
        () => Conversation(id, message.first.participants),
      );
      conversation.addHeaders(headers);
      _keepRead(conversation.readBack(read));
    });
    await _readQuotedBy(_messages.values.toList());
    await _readDraftReplies(_state.keys);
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
      if (_isEdited(header.id, header.sender)) continue;
      reactions.addAll(_forgetReactionsTo(header.id, header.sender));
    }
    await store.deleteMessages(ids);
    await store.deleteReactions(reactions);
    ids.forEach(_forgetFileCopy);
    unawaited(
      _deleteFiles(
        messages.values.whereNot((m) => _deleted.contains(removalOf(m.id))),
      ),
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

  void _hold(MessageHeader header) {
    _headers[header.id] = header;
    if (header.expiresAt != null) _expiring[header.id] = header;
    if (header.after case final after?) {
      (_followers[after] ??= {}).add(header.id);
    }
  }

  void _unhold(MessageHeader header) {
    _headers.remove(header.id);
    _expiring.remove(header.id);
    if (header.after case final after?) {
      final followers = _followers[after]?..remove(header.id);
      if (followers?.isEmpty ?? false) _followers.remove(after);
    }
  }

  /// Where [header] goes: at its time, or right after the message it says it
  /// follows. The time it gives that message counts when this device does
  /// not hold it, and one of another conversation does not count.
  int _orderOf(MessageHeader header) {
    final after = header.after;
    if (after == null) return header.time;
    final held = _heldIdOf(after);
    final followed = held == null ? null : _headers[held];
    if (followed == null) return max(header.time, (header.afterAt ?? -1) + 1);
    if (followed.id == header.id ||
        followed.conversationId != header.conversationId) {
      return header.time;
    }
    return max(header.time, followed.order + 1);
  }

  /// Those that say they follow [header], or a version it took the place of.
  Iterable<MessageHeader> _followersOf(MessageHeader header) => [
    for (final version in _versionsOf(header.id, header.sender))
      for (final id in _followers[version] ?? const <String>{})
        if (id != header.id) ?_headers[id],
  ];

  /// How many times one message moves at most while others do: those that
  /// say they follow each other in a loop would move forever.
  static const _maxMoves = 64;

  /// Places [headers], then those that follow them when they moved, or when
  /// they are [fresh] and their followers waited for them. Gives the ids of
  /// the conversations where some moved.
  Set<String> _place(Iterable<MessageHeader> headers, {required bool fresh}) {
    final next = ListQueue.of(headers);
    final waited = {
      if (fresh)
        for (final header in headers) header.id,
    };
    final moves = <String, int>{};
    final moved = <String>{};
    while (next.isNotEmpty) {
      final header = next.removeFirst();
      if (!holds(header.id)) continue;
      final count = moves[header.id] = (moves[header.id] ?? 0) + 1;
      if (count > _maxMoves) continue;
      final order = _orderOf(header);
      final isMoved = order != header.order;
      header.order = order;
      if (isMoved) moved.add(header.conversationId);
      if (isMoved || waited.remove(header.id)) {
        next.addAll(_followersOf(header));
      }
    }
    return moved;
  }

  /// Sorts the conversations [ids] again once messages moved there. The
  /// latest stay read: one that moved among them is read now.
  Future<void> _resort(Iterable<String> ids) async {
    for (final id in ids) {
      final conversation = _conversations[id];
      if (conversation == null) continue;
      final joining = [
        for (final id in conversation.unreadOnceSorted()) ?_headers[id],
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
    _place([
      for (final header in headers) ..._followersOf(header),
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
        _headers[id]?.conversationId == conversation.id) {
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
      final id = _heldIdOf(name) ?? name;
      if (isRead(id) || _quoted.containsKey(id)) continue;
      final header = _headers[id];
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
    final headers = _headers.values.where(where).toList()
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

  /// Where the identity receives its messages, as [event] says it.
  void _useMessageRelays(Nip01Event event) {
    _identityRelays = dmRelaysOf(event);
    _messageRelayList = event;
    hasDmRelays = _identityRelays.isNotEmpty;
  }

  void _useRelayList(Nip01Event event) {
    _listedRelays = allRelaysOf(event);
    _relayList = event;
  }

  /// Keeps [event], the kind 10002 of the identity, when it is newer.
  Future<void> _keepRelayList(Nip01Event event) async {
    if (event.createdAt <= (_relayList?.createdAt ?? 0)) return;
    _useRelayList(event);
    await _writing(store.putRelayList(event));
  }

  /// Reads the gift wraps on the relays of [event], a kind 10002 of the
  /// identity that was just published.
  Future<void> useRelayList(Nip01Event event) async {
    final before = wrapRelays;
    await _keepRelayList(event);
    if (!_started || _closing || listEquals(before, wrapRelays)) return;
    _subscribe();
    _changed();
  }

  Future<EventLookup> _lookUpRelayList() async {
    final fetcher = dmRelaysFetcher.nip65Fetcher;
    if (fetcher == null) return const EventNotFound();
    try {
      return await fetcher.lookup(me);
    } on StateError catch (e) {
      return EventUnavailable('$e');
    }
  }

  /// Asks where the identity receives its messages, which relays it lists,
  /// and who it follows, until a relay answers.
  Future<void> _lookUp() async {
    _lookupTimer?.cancel();
    _lookupTimer = null;
    if (_lookingUp || _closing) return;
    _lookingUp = true;
    // the lookup of the kind 10050 needs this one anyway
    final relayListLookup = _lookUpRelayList();
    final EventLookup lookup;
    final EventLookup relayList;
    try {
      lookup = await dmRelaysFetcher.lookup(me);
    } on StateError {
      // the relays are closed before the answer came
      if (_closing) return;
      rethrow;
    } finally {
      relayList = await relayListLookup;
      _lookingUp = false;
    }
    if (_closing) return;
    final before = wrapRelays;
    if (relayList case EventFound(:final event)) {
      await _keepRelayList(event);
      if (_closing) return;
    }
    switch (lookup) {
      case EventFound(:final event) when event.createdAt > _dmRelaysAt:
        _useMessageRelays(event);
        await _writing(store.putMessageRelays(event));
        if (_closing) return;
      case EventFound(:final event) when event.createdAt < _dmRelaysAt:
        // the app closed before the last list went further than its relays
        unawaited(_announce(_messageRelayList!));
      case EventFound() || EventUnavailable():
        break;
      case EventNotFound():
        hasDmRelays = false;
    }
    if (lookup is EventUnavailable || relayList is EventUnavailable) {
      final wait = Duration(seconds: 2 << min(_lookupFailures++, 5));
      _lookupTimer = Timer(wait, _lookUp);
    }
    if (_histories.isEmpty || !listEquals(before, wrapRelays)) {
      _subscribe();
    }
    unawaited(_register());
    _changed();
    unawaited(_followsFound?.cancel());
    _followsFound = followsFetcher?.watch(me).listen(_keepFollows);
    unawaited(_checkFileServers());
  }

  /// Tries again now what waits for the network, which may be back.
  void reconnect() {
    if (!_started || _closing) return;
    for (final history in _histories) {
      history.retryNow();
    }
    scheduled.retryNow();
    _lookupFailures = 0;
    if (_lookupTimer != null) unawaited(_lookUp());
    unawaited(_sendWaitingFiles());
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
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final event = await identity.sign(
      Nip01Event(
        pubkey: me,
        kind: 10050,
        tags: [
          for (final url in urls) ['relay', url],
        ],
        content: '',
        // a relay keeps the newer of two versions
        createdAt: max(now, _dmRelaysAt + 1),
      ),
    );
    await store.putMessageRelays(event);
    await dmRelaysFetcher.cache?.save(event);
    _useMessageRelays(event);
    _registered = event.id;
    await _announce(event);
    _subscribe();
    _changed();
  }

  /// Sends [list], a kind 10050, to the relays it names, then where senders
  /// look for it. In the other order, a sender could read it first, and have
  /// their message refused by a relay that does not know of it yet.
  Future<void> _announce(Nip01Event list) async {
    final named = UrlSet.explicit(dmRelaysOf(list));
    await queue.publish(list, relaySet: named, account: me);
    _announcing = _announceFurther(list, named);
  }

  Future<void> _announceFurther(Nip01Event list, UrlSet named) async {
    await Future.any([
      queue
          .watch(list.id, account: me)
          .firstWhere(_triedEverywhere, orElse: () => null),
      _closeAsked.future,
    ]);
    await queue.publish(
      list,
      relaySet: UrlSet.union([named, UrlSet.outbox(me)]),
      account: me,
    );
  }

  /// Whether each relay of [entry] took it, refused it or failed once. The
  /// queue counts no attempt for a relay it already knows to be out of reach.
  static bool _triedEverywhere(QueuedPublish? entry) =>
      entry?.status != QueuedPublishStatus.pending ||
      entry!.remainingRelays.every(entry.lastErrors.containsKey);

  /// Gives the kind 10050 to the relays it names that do not have it: one may
  /// take messages only for who has a list there (docs/services.md).
  Future<void> _register() async {
    final list = _messageRelayList;
    if (list == null || list.id == _registered) return;
    _registered = list.id;
    await Future.wait([
      for (final relay in dmRelaysOf(list))
        _lacks(relay, list).then((lacks) async {
          if (!lacks || _closing) return;
          await queue.republish(list.id, relay: relay, account: me) ??
              await queue.publish(
                list,
                relaySet: UrlSet.explicit([relay]),
                account: me,
              );
        }),
    ]);
  }

  Future<bool> _lacks(RelayUrl relay, Nip01Event list) async {
    final req = reqs.req(
      relays: {
        relay: [
          Filter(kinds: [list.kind], authors: [me], limit: 1),
        ],
      },
      auth: AuthPolicy.allow(identity),
      timeout: const Duration(seconds: 10),
    );
    await for (final received in req.events) {
      if (received.event.createdAt >= list.createdAt) return false;
    }
    return (await req.done)[relay]?.status == RelayRequestStatus.eose;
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
    unawaited(_flushDeletions());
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

  void _subscribe() {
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
    if (_closing) return;

    final wrapRelays = this.wrapRelays;
    if (wrapRelays.isNotEmpty) {
      _listen(
        lane: me,
        relays: wrapRelays,
        filter: Filter(kinds: [GiftWrap.kGiftWrapEventKind], pTags: [me]),
        auth: AuthPolicy.allow(identity),
        onOutcomes: _onMessageOutcomes,
        onRead: _onMessagesRead,
      );
    }
    if (dataRelays.isEmpty) return;
    for (final pubkey in list.trustedPubkeysOf(kDmScope)) {
      final signer = dataSigners.signerOf(pubkey);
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
      onEvent: _receive,
      onOutcomes: onOutcomes,
      onTried: _onTried,
      onRead: onRead,
    )..open(),
  );

  void _onMessagesRead() {
    unawaited(_writing(_cleanCache()));
    // the network is back, if it was gone
    if (_lookupTimer != null) unawaited(_lookUp());
    unawaited(_sendWaitingFiles());
  }

  void _onDataRead(String pubkey) {
    final isFirst = _dataUnread.remove(pubkey);
    if (_dataUnread.isNotEmpty) return;
    unawaited(_dataRelayChecks.run());
    if (isFirst) {
      _dataRead = true;
      if (!_dataReading.isCompleted) _dataReading.complete();
      _copyLater();
    }
    _copyFilesLater();
  }

  void _onDataOutcomes(Map<RelayUrl, RelayRequestOutcome> outcomes) {
    for (final MapEntry(key: relay, value: outcome) in outcomes.entries) {
      if (outcome.status != RelayRequestStatus.closed) continue;
      _unread[relay] = outcome.message ?? '';
      _changed();
    }
  }

  void _onMessageOutcomes(Map<RelayUrl, RelayRequestOutcome> outcomes) {
    for (final MapEntry(key: relay, value: outcome) in outcomes.entries) {
      if (!_identityRelays.contains(relay)) continue;
      switch (outcome.status) {
        case RelayRequestStatus.eose:
          if (_serving.add(relay)) _changed();
        case RelayRequestStatus.closed:
          _serving.remove(relay);
          _unreadMessages[relay] = outcome.message ?? '';
          _changed();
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
      unawaited(_writing(_silences.noteAnswer(relay)));
      return;
    }
    final isOnline = relayManager.connectivities.values.any(
      (other) =>
          other.isConnected &&
          other.key.url != relay &&
          isPublic(other.key.url),
    );
    if (isOnline) unawaited(_writing(_silences.noteFailure(relay)));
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
    if (!_deleted.add(deletion)) return;
    _deleteLater(event.pubkey, event.id);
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
    kReactionKind => _reactions.containsKey(rumor.id),
    kDeletionKind => true,
    _ => false,
  };

  void _copyLater() {
    if (!_dataRead || _copyTimer != null || _uncopied.isEmpty || _closing) {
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
    if (!_dataRead || _fileCopyTimer != null || _closing) return;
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
    _deleteLater(dataPubkey, extra);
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

  /// Whether its author took back the rumor [id], or the user removed it.
  bool _isGone(String id, String author) =>
      _deleted.contains(deletionOf(id, author)) ||
      _deleted.contains(removalOf(id));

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
    if (_isGone(rumor.id, rumor.pubkey)) {
      copies.forEach(_deleteLater);
      if (_isEdited(rumor.id, rumor.pubkey)) {
        _copies[rumor.id]?.forEach(_deleteLater);
        return;
      }
      _deleteCopiesOf(rumor.id, rumor.pubkey);
      return store.deleteReactions(_forgetReactionsTo(rumor.id, rumor.pubkey));
    }
    if (!message.participants.contains(me)) return;
    final added = _addMessage(message);
    await _keepCopies(rumor.id, copies);
    if (!added) return;
    await _resort(_place([_headers[message.id]!], fresh: true));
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
    if (_isGone(rumor.id, rumor.pubkey)) return copies.forEach(_deleteLater);
    final reaction = Reaction.tryFromRumor(rumor);
    if (reaction == null) return;
    final added = _addReaction(reaction);
    await _keepCopies(rumor.id, copies);
    if (!added) return;
    await store.putReaction(rumor);
    _changed();
  }

  bool _addReaction(Reaction reaction) {
    if (_reactions.containsKey(reaction.id)) return false;
    _reactions[reaction.id] = reaction;
    _reactionsTo.putIfAbsent(reaction.target, () => []).add(reaction);
    return true;
  }

  /// Takes the reactions to the message [id] of [author], and to the
  /// versions it took the place of, out of memory, and gives their ids.
  List<String> _forgetReactionsTo(String id, String author) {
    final ids = <String>[];
    for (final version in _versionsOf(id, author)) {
      for (final reaction in _reactionsTo.remove(version) ?? const []) {
        _reactions.remove(reaction.id);
        _forgetCopies(reaction.id);
        ids.add(reaction.id);
      }
    }
    return ids;
  }

  /// Has the data keys delete their copies of the message [id] of [author]
  /// and of the reactions to it.
  void _deleteCopiesOf(String id, String author) {
    _copies[id]?.forEach(_deleteLater);
    for (final version in _versionsOf(id, author)) {
      for (final reaction in _reactionsTo[version] ?? const <Reaction>[]) {
        _copies[reaction.id]?.forEach(_deleteLater);
      }
    }
  }

  void _noteEdit(String id, String author, String into) {
    (_editsOf[id] ??= {})[author] = into;
    (_editedFrom[into] ??= {}).add(id);
  }

  /// Whether the message [id] of [author] gave its place to a version they
  /// made, which takes its reactions and the answers to it.
  bool _isEdited(String id, String author) =>
      _editsOf[id]?.containsKey(author) == true &&
      !_deleted.contains(removalOf(id));

  /// The message [id] of [author], and the versions it took the place of.
  Set<String> _versionsOf(String id, String author) {
    final versions = {id};
    final next = [id];
    while (next.isNotEmpty) {
      final into = next.removeLast();
      for (final before in _editedFrom[into] ?? const <String>{}) {
        if (_editsOf[before]?[author] == into && versions.add(before)) {
          next.add(before);
        }
      }
    }
    return versions;
  }

  /// The id of the message this device holds for [id]: [id] itself, or the
  /// last version its author made of it. Null when it holds neither.
  String? _heldIdOf(String id) {
    final seen = <String>{};
    String? find(String id) {
      if (!seen.add(id)) return null;
      if (holds(id)) return id;
      for (final MapEntry(key: author, value: into)
          in (_editsOf[id] ?? const <String, String>{}).entries) {
        if (find(into) case final held? when _headers[held]!.sender == author) {
          return held;
        }
      }
      return null;
    }

    return find(id);
  }

  bool _addMessage(ChatMessage message) {
    if (holds(message.id)) return false;
    final header = MessageHeader.of(message);
    _hold(header);
    header.order = _orderOf(header);
    _unsaved[message.id] = message;
    final isRead = _conversations
        .putIfAbsent(
          message.conversationId,
          () => Conversation(message.conversationId, message.participants),
        )
        .add(header, message);
    if (isRead) {
      _messages[message.id] = message;
    } else if (_versionsOf(message.id, message.sender).any(_awaited.contains)) {
      _quoted[message.id] = message;
    }
    return true;
  }

  void _scheduleExpiry() {
    _expiryTimer?.cancel();
    _expiryTimer = null;
    if (_expiring.isEmpty || _disposed) return;
    final next = _expiring.values.map((m) => m.expiresAt!).reduce(min);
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
    for (final header in _expiring.values)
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
    final messages = await _bodiesOf([for (final id in ids) ?_headers[id]]);
    final accepted = {
      for (final id in ids)
        if (_headers[id] case final header? when header.sender == me)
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
      final header = _headers[id];
      if (header == null) continue;
      _unhold(header);
      removed.add(header);
      byConversation.putIfAbsent(header.conversationId, () => {}).add(id);
      _messages.remove(id);
      _quoted.remove(id);
      _forgetCopies(id);
      _filesInMemory -= _files.remove(id)?.inMemory ?? 0;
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
        .where(_deleted.add)
        .toList();
    if (fresh.isEmpty) return;
    final edited =
        !isRemoval &&
        ids.length == 1 &&
        into != null &&
        (_headers[ids.single]?.sender ?? author) == author;
    // before any wait, or the message could come in between and be taken as
    // deleted, with its reactions
    if (edited) await _noteEditOf(ids.single, author, into);
    await store.markDeleted(fresh, editedInto: edited ? into : '');
    if (isRemoval) await _forgetScheduled(ids);
    final taken = [
      for (final id in ids)
        if (_headers[id] case final header?
            when isRemoval || header.sender == author)
          id,
    ];
    final untied = [
      for (final id in ids)
        if (_reactions[id] case final reaction? when reaction.sender == author)
          reaction,
    ];
    for (final id in taken) {
      edited
          ? _copies[id]?.forEach(_deleteLater)
          : _deleteCopiesOf(id, _headers[id]!.sender);
    }
    for (final reaction in untied) {
      _copies.remove(reaction.id)?.forEach(_deleteLater);
      _reactions.remove(reaction.id);
      _reactionsTo[reaction.target]?.remove(reaction);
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
    _noteEdit(id, author, into);
    final header = _headers[into];
    if (header != null &&
        header.sender == author &&
        _awaited.contains(id) &&
        !isRead(into)) {
      (await _bodiesOf([header])).forEach((id, m) => _quoted[id] = m);
    }
    await _resort(
      _place([
        for (final follower in _followers[id] ?? const <String>{})
          ?_headers[follower],
      ], fresh: false),
    );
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
    final rumors = {
      for (final id in ids)
        for (final version in _versionsOf(id, _headers[id]?.sender ?? '')) ...[
          version,
          for (final reaction in _reactionsTo[version] ?? const <Reaction>[])
            reaction.id,
        ],
    };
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

  /// The latest `created_at` wins. Two devices that wrote the same state
  /// before they saw each other gave it two `d` tags: one is deleted.
  Future<void> _mergeState(
    String name,
    String content, {
    required int createdAt,
    required String d,
    required String dataPubkey,
  }) async {
    final current = _state[name];
    final known = current?.dTags[dataPubkey];
    final wins =
        current == null ||
        createdAt > current.createdAt ||
        // the same choice on every device, or each would delete the other's
        createdAt == current.createdAt &&
            known != null &&
            d.compareTo(known) < 0;
    if (!wins && known != null) {
      if (known != d) _deleteStateLater(dataPubkey, d);
      return;
    }
    if (known != null && known != d) _deleteStateLater(dataPubkey, known);
    _stale[dataPubkey]?.remove(_addressTag(dataPubkey, d));
    final dTags = (current?.dTags ?? {})..[dataPubkey] = d;
    if (!wins) return store.putState(name, current);
    final entry = StateEntry(
      createdAt: createdAt,
      content: content,
      dTags: dTags,
    );
    if (messageOfFileCopy(name) != null) {
      _dropReplacedCopy(current?.content, content);
    }
    _state[name] = entry;
    _dirtyState.remove(name);
    await store.putState(name, entry);
    if (name.startsWith(_settingsPrefix)) _scheduleUnmute();
    await _readDraftReplies([name]);
    _changed();
    if (name == kBlockedState) await _readLasts();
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
  List<Scheduler> get schedulers => [
    for (final (:scheduler, name: _) in _picked) scheduler,
  ];

  /// What [scheduler] calls itself when the user picked it, or the host of its
  /// relay.
  String schedulerNameOf(Scheduler scheduler) =>
      _picked
          .firstWhereOrNull((e) => e.scheduler.pubkey == scheduler.pubkey)
          ?.name ??
      Uri.parse(scheduler.relay).host;

  List<({Scheduler scheduler, String? name})> get _picked {
    final settings = settingsIn(_state[kSettingsState]?.content);
    final picked = <String, ({Scheduler scheduler, String? name})>{};
    if (settings[kSchedulersSetting] case final List<Object?> entries) {
      for (final entry in entries) {
        if (entry case {
          'pubkey': final String pubkey,
          'relay': final String url,
          'name': final String? name,
        }) {
          final relay = pubkey == defaultScheduler.pubkey
              ? defaultScheduler.relay
              : RelayUrl.tryParse(url);
          if (relay == null) continue;
          picked[pubkey] = (
            scheduler: (pubkey: pubkey, relay: relay),
            name: name,
          );
        }
      }
    }
    return picked.isEmpty
        ? [(scheduler: defaultScheduler, name: null)]
        : picked.values.take(kMaxSchedulers).toList();
  }

  void _pick(List<({Scheduler scheduler, String? name})> picked) {
    final isDefault =
        picked.length == 1 && picked.single.scheduler == defaultScheduler;
    _setSetting(kSettingsState, {
      kSchedulersSetting: isDefault
          ? null
          : [
              for (final (:scheduler, :name) in picked)
                {
                  'pubkey': scheduler.pubkey,
                  'relay': scheduler.relay,
                  'name': name,
                },
            ],
    });
  }

  /// Leaves the next messages with the scheduler [pubkey] too, which calls
  /// itself [name], on each device of the user. It is looked for on [hints]
  /// besides its own relays.
  ///
  /// Throws a [ScheduleException] when it does not take a test.
  Future<void> addScheduler(
    String pubkey, {
    String? name,
    List<RelayUrl> hints = const [],
  }) async {
    if (!canWrite) {
      throw StateError('No data key of the dm scope is reachable here');
    }
    bool isFree() =>
        _picked.length < kMaxSchedulers &&
        schedulers.every((scheduler) => scheduler.pubkey != pubkey);
    if (!isFree()) return;
    final found = pubkey == defaultScheduler.pubkey
        ? defaultScheduler
        : await schedulerDirectory.reach(pubkey, hints: hints);
    // another device may have changed them in the meantime
    if (_closing || !isFree()) return;
    _pick([..._picked, (scheduler: found, name: name)]);
  }

  /// Leaves no more message with the scheduler [pubkey], unless it is the only
  /// one. Those it has stay there.
  void removeScheduler(String pubkey) {
    final others = _picked.where((e) => e.scheduler.pubkey != pubkey).toList();
    if (others.isNotEmpty) _pick(others);
  }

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
    final (described, encrypted) = await _encryptFile(
      file,
      mimeType: mimeType,
      width: width,
      height: height,
    );
    final way = _follow(transfer ?? FileTransfer());
    final key = _newFileKey();
    final Map<String, List<RelayUrl>> relays;
    final ({List<BlobUploadResult> results, bool byFileKey}) answers;
    try {
      relays = await _findRelaysOf(others.difference({me}));
      answers = await _upload(
        described,
        encrypted,
        others: others,
        fileKey: key,
        transfer: way,
        later: true,
      );
    } finally {
      _transfers.remove(way);
      await encrypted.discard();
    }
    final (:results, :byFileKey) = answers;
    final urls = uploadedUrls(results, described.sha256!);
    if (urls.isEmpty) throw _refusedBy(results);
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
      unawaited(_deleteFile(sent, fileKey: fileKey));
      rethrow;
    }
    if (!scheduled.has(rumor.id)) {
      _fileKeys.remove(rumor.id);
      return missing;
    }
    if (fileKey != null) await store.putFileKey(rumor.id, fileKey);
    try {
      await _keepFile(rumor.id, file);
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
    if (_isGone(rumor.id, me)) return copies.forEach(_deleteLater);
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
        if (_copies.containsKey(id) &&
            !holds(id) &&
            !_reactions.containsKey(id))
          id,
    ];
    for (final id in gone) {
      _deleteCopiesOf(id, me);
      _forgetCopies(id);
    }
    final left = ids.whereNot(holds).toList();
    for (final id in left) {
      _filesInMemory -= _files.remove(id)?.inMemory ?? 0;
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

  /// Sends a file to [others], as a NIP-17 kind 15. It is encrypted with a
  /// key only the message carries, and uploaded where [_upload] says, never
  /// by the identity, which signs no more than for a text. It answers
  /// [replyTo] as a text does.
  ///
  /// When no server answers, the file waits on this device and is sent once
  /// one does, see [pendingFilesOf]. A temporary [file] moves to where the
  /// message keeps it, once sent.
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
    final replyTag = _replyTag(others, replyTo);
    final way = transfer ?? FileTransfer();
    final (described, encrypted) = await _encryptFile(
      file,
      mimeType: mimeType,
      width: width,
      height: height,
    );
    if (way.isStopped) {
      await encrypted.discard();
      throw const ChatFileException(ChatFileProblem.stopped);
    }
    final pending = PendingFile(
      id: hexOf(_randomBytes(16)),
      others: others,
      file: described,
      replyTag: replyTag,
      createdAt: _now(),
      fileKey: _newFileKey(),
    );
    final LocalFile kept;
    try {
      kept = await store.putPendingFile(pending, encrypted);
    } on LocalFileException catch (e) {
      await encrypted.discard();
      throw ChatFileException(ChatFileProblem.notWritten, e.details);
    }
    _pendingFiles[pending.id] = pending;
    conversationWith(others);
    // whoever opens the message meanwhile waits, rather than download it
    final keeping = Completer<LocalFile>()..future.ignore();
    final Nip01Event? sent;
    try {
      sent = await _sendPending(
        pending,
        kept,
        transfer: way,
        clear: keeping.future,
      );
      if (sent != null) keeping.complete(await _keepFile(sent.id, file));
    } on LocalFileException catch (e) {
      // sent all the same: this device downloads it to open it
      keeping.completeError(
        ChatFileException(ChatFileProblem.notWritten, e.details),
      );
      return;
    } catch (e) {
      // the next launch sends it
      if (_closing) return;
      final isGivenUp = !_pendingFiles.containsKey(pending.id);
      if (e is Exception && !isGivenUp && (hasLeft?.call() ?? false)) {
        pending.refusal = e;
        _waitingFiles.add(pending.id);
        _changed();
        return;
      }
      await cancelFile(pending);
      rethrow;
    } finally {
      _openingFiles.removeWhere((_, opening) => opening.transfer == way);
    }
    if (sent != null) return;
    if (_closing) return;
    _waitingFiles.add(pending.id);
    _changed();
    _sendWaitingLater();
  }

  /// What a message says of [file], but for where it is, and what to upload.
  Future<(ChatFile, LocalFile)> _encryptFile(
    LocalFile file, {
    required String mimeType,
    int? width,
    int? height,
  }) async {
    if (file.length > kMaxFileBytes) {
      throw const ChatFileException(ChatFileProblem.tooLarge);
    }
    final key = _randomBytes(32);
    final nonce = _randomBytes(12);
    final ({LocalFile file, String hash}) encrypted;
    try {
      encrypted = await encryptFile(file, key: key, nonce: nonce);
    } on LocalFileException catch (e) {
      throw ChatFileException(ChatFileProblem.notWritten, e.details);
    }
    final described = ChatFile(
      url: '',
      mimeType: mimeType,
      key: key,
      nonce: nonce,
      sha256: encrypted.hash,
      width: width,
      height: height,
      size: encrypted.file.length,
    );
    return (described, encrypted.file);
  }

  String _newFileKey() => signerFactory.generateKeyPair().privateKey;

  /// Puts [encrypted], the bytes of [file], where docs/services.md says, and
  /// gives what each server answered, and whether [fileKey] signed the uploads
  /// that worked.
  ///
  /// Between two people it goes to the inbox servers of the recipient (kind
  /// 11708), for them and for [fileKey], which the other devices of the user
  /// read it with. Otherwise, or when none of those takes it, it goes by link:
  /// to the servers the identity lists (kind 10063), uploaded by a data key
  /// they may have allowed, or else by [fileKey] to [proposedFileServer], then
  /// to [defaultFileServers] when it does not take it. A file sent [later]
  /// goes by link alone, and not to [proposedFileServer]: they may forget it
  /// before it goes out.
  ///
  /// Throws a [ChatFileException] once [transfer] stopped.
  Future<({List<BlobUploadResult> results, bool byFileKey})> _upload(
    ChatFile file,
    LocalFile encrypted, {
    required Set<String> others,
    required String fileKey,
    required FileTransfer transfer,
    bool later = false,
  }) async {
    final hash = file.sha256!;
    final tried = <String>[];
    Future<List<BlobUploadResult>> uploadTo(
      List<String> servers,
      NostrSigner signer, {
      List<String>? readers,
    }) async {
      tried.addAll(servers);
      try {
        return await _uploadTo(
          servers,
          encrypted,
          hash: hash,
          signer: signer,
          readers: readers,
          transfer: transfer,
        );
      } on ChatFileException {
        // one of them may have it already
        if (transfer.isStopped && !_closing && tried.isNotEmpty) {
          final urls = [for (final server in tried) '$server/$hash'];
          unawaited(_deleteFile(file.at(urls), fileKey: fileKey));
        }
        rethrow;
      }
    }

    final key = signerFactory.create(fileKey);
    final results = <BlobUploadResult>[];
    final recipients = others.difference({me});
    if (!later && recipients.length == 1) {
      final readers = [recipients.single, key.publicKey];
      for (final server in await _inboxServersOf(recipients.single)) {
        // one at a time: a token names the servers it is for
        results.addAll(await uploadTo([server], key, readers: readers));
      }
      if (results.any((result) => result.success)) {
        return (results: results, byFileKey: true);
      }
    }
    final listed = await _readFileServers();
    if (listed.isNotEmpty) {
      results.addAll(await uploadTo(listed, writableKeys.first));
      return (results: results, byFileKey: false);
    }
    if (proposedFileServer case final server? when !later) {
      results.addAll(await uploadTo([server], key));
      if (results.any((result) => result.success)) {
        return (results: results, byFileKey: true);
      }
    }
    results.addAll(await uploadTo(defaultFileServers, key));
    return (results: results, byFileKey: true);
  }

  /// What each of [servers] answers to [encrypted] when [signer] uploads it,
  /// for [readers] alone when there are some (BUD inbox servers). One that says
  /// it would refuse a file of this size is not sent it (BUD-06).
  Future<List<BlobUploadResult>> _uploadTo(
    List<String> servers,
    LocalFile encrypted, {
    required String hash,
    required NostrSigner signer,
    required FileTransfer transfer,
    List<String>? readers,
  }) async {
    const stopped = ChatFileException(ChatFileProblem.stopped);
    if (transfer.isStopped) throw stopped;
    if (servers.isEmpty) return const [];
    final upload = blossom.uploadBlobFromStream(
      openRead: encrypted.openRead,
      contentLength: encrypted.length,
      serverUrls: servers,
      contentType: 'application/octet-stream',
      auth: AuthPolicy.require(signer),
      precomputedSha256: hash,
      pinFor: readers,
      abortTrigger: transfer.stopped,
    );
    final following = upload.progress.listen(
      // the servers left then copy it from the first, which says nothing
      (progress) => transfer.value = progress.phase == UploadPhase.uploading
          ? progress.progressPhase
          : null,
    );
    try {
      final results = await upload.done;
      if (transfer.isStopped) throw stopped;
      unawaited(_writing(_refusingServers.note(results)));
      return results;
    } on Exception catch (e) {
      if (transfer.isStopped) throw stopped;
      throw ChatFileException(ChatFileProblem.notUploaded, '$e');
    } finally {
      await following.cancel();
      transfer.value = null;
    }
  }

  static ChatFileException _refusedBy(List<BlobUploadResult> results) =>
      results.isNotEmpty && results.every((r) => r.statusCode == 413)
      ? ChatFileException(
          ChatFileProblem.tooLargeForServers,
          {for (final r in results) Uri.parse(r.serverUrl).host}.join(', '),
        )
      : ChatFileException(ChatFileProblem.notUploaded, uploadRefusals(results));

  /// The inbox servers [pubkey] lists, as origins: the first few.
  Future<List<String>> _inboxServersOf(String pubkey) async =>
      switch (await inboxServersFetcher?.lookup(pubkey)) {
        EventFound(:final event) => inboxServersIn(
          event,
        ).take(_maxInboxServers).toList(),
        _ => const [],
      };

  /// Uploads to more would be a way to have the sender's device fill servers.
  static const _maxInboxServers = 3;

  /// The files of [conversation] that are on their way to the servers, that no
  /// server answered for yet, or that were refused since.
  List<PendingFile> pendingFilesOf(Conversation conversation) => [
    for (final file in _pendingFiles.values)
      if (conversationIdOf({me, ...file.others}) == conversation.id) file,
  ];

  /// Gives up on [file], and stops it when it is on its way.
  Future<void> cancelFile(PendingFile file) async {
    _waitingFiles.remove(file.id);
    if (_pendingFiles.remove(file.id) != null) _changed();
    file.transfer?.stop();
    await store.deletePendingFile(file.id);
  }

  Future<void> retryFile(PendingFile file) async {
    file.refusal = null;
    _changed();
    await _sendWaitingFiles();
  }

  void _sendWaitingLater() {
    _fileTimer?.cancel();
    final wait = Duration(seconds: 10 * (1 << min(_fileFailures, 6)));
    _fileFailures++;
    _fileTimer = Timer(wait, _sendWaitingFiles);
  }

  Future<void> _sendWaitingFiles() async {
    if (_sendingWaiting || _disposed || !canWrite) return;
    _fileTimer?.cancel();
    _sendingWaiting = true;
    try {
      for (final id in _waitingFiles.toList()) {
        final file = _pendingFiles[id];
        if (file != null && file.refusal == null) await _sendWaiting(file);
        if (_disposed) return;
      }
    } finally {
      _sendingWaiting = false;
    }
    if (_pendingFiles.values.any(
      (file) => _waitingFiles.contains(file.id) && file.refusal == null,
    )) {
      _sendWaitingLater();
    } else {
      _fileFailures = 0;
    }
  }

  Future<void> _sendWaiting(PendingFile file) async {
    try {
      final encrypted = await store.pendingBlob(file.id);
      if (encrypted == null) return await cancelFile(file);
      if (await _sendPending(file, encrypted) != null) _changed();
    } on Exception catch (e) {
      file.refusal = e;
      _changed();
    }
  }

  /// Uploads [encrypted] and sends the message that names it. Null when no
  /// server answered. Throws a [ChatFileException] when every server refused, or
  /// when the user gave up on [pending] meanwhile. [clear] is what the message
  /// opens to, when this device has it.
  Future<Nip01Event?> _sendPending(
    PendingFile pending,
    LocalFile encrypted, {
    FileTransfer? transfer,
    Future<LocalFile>? clear,
  }) async {
    final way = pending.transfer = _follow(transfer ?? FileTransfer());
    _changed();
    try {
      final (:results, :byFileKey) = await _upload(
        pending.file,
        encrypted,
        others: pending.others,
        fileKey: pending.fileKey,
        transfer: way,
      );
      final urls = uploadedUrls(results, pending.file.sha256!);
      final file = urls.isEmpty ? null : pending.file.at(urls);
      final fileKey = byFileKey ? pending.fileKey : null;
      if (file == null) {
        if (results.any(mayTakeLater)) return null;
        throw _refusedBy(results);
      }
      final sent = await _sendMessage(
        pending.others,
        kind: kFileMessageKind,
        content: file.url,
        tags: [?pending.replyTag, ...file.toTags()],
        fileKey: fileKey,
        opening: clear == null ? null : (file: clear, transfer: way),
      );
      _pendingFiles.remove(pending.id);
      _waitingFiles.remove(pending.id);
      await store.deletePendingFile(pending.id);
      return sent;
    } finally {
      _transfers.remove(way);
      pending.transfer = null;
      _changed();
    }
  }

  /// Those under way, which [close] stops.
  final _transfers = <FileTransfer>{};

  FileTransfer _follow(FileTransfer transfer) {
    _transfers.add(transfer);
    if (_closing) transfer.stop();
    return transfer;
  }

  /// The file of [message] when this session already opened it.
  LocalFile? openedFile(ChatMessage message) => _files[message.id];

  /// How far the file of [message] is, null when it is not being opened.
  FileTransfer? openingOf(ChatMessage message) =>
      _openingFiles[message.id]?.transfer;

  /// The file of [message], from this device when it was opened or sent
  /// here, or else downloaded and decrypted, then kept. Throws a
  /// [ChatFileException] when no server has it, it is not what the message
  /// names, or the transfer of [openingOf] was stopped.
  Future<LocalFile> openFile(ChatMessage message) {
    final opened = _files[message.id];
    if (opened != null) return Future.value(opened);
    if (_openingFiles[message.id] case final opening?) return opening.file;
    final transfer = _follow(FileTransfer());
    // a block: whenComplete would wait for the future that remove returns
    final file = _openFile(message, transfer).whenComplete(() {
      _transfers.remove(transfer);
      _openingFiles.remove(message.id);
    });
    _openingFiles[message.id] = (file: file, transfer: transfer);
    return file;
  }

  Future<LocalFile> _openFile(
    ChatMessage message,
    FileTransfer transfer,
  ) async {
    final file = message.file;
    if (file == null) throw const ChatFileException(ChatFileProblem.damaged);
    try {
      if (await store.file(message.id) case final kept?) {
        _remember(message.id, kept);
        return kept;
      }
      final clear = await _download(message, file, transfer);
      return holds(message.id) ? await _keepFile(message.id, clear) : clear;
    } on LocalFileException catch (e) {
      throw ChatFileException(ChatFileProblem.notWritten, e.details);
    } on ChatFileException catch (e) {
      final isOld = message.createdAt < _now() - _filesKeptFor.inSeconds;
      final hasCopy = _fileCopyOf(message.id) != null;
      if (e.problem != ChatFileProblem.notFound || !isOld || hasCopy) rethrow;
      throw const ChatFileException(ChatFileProblem.gone);
    }
  }

  /// By the file server of iolite-server, and other inbox servers.
  static const _filesKeptFor = Duration(days: 28);

  /// The [file] of [message], decrypted, from its copy when there is one, which
  /// asks nothing of the identity. Else from its addresses, then from the
  /// servers of its sender (BUD-03). An address that does not serve it to
  /// anyone may serve it to one of its readers, see [_downloadAsReader].
  Future<LocalFile> _download(
    ChatMessage message,
    ChatFile file,
    FileTransfer transfer,
  ) async {
    if (await _findFileCopy(message, transfer) case final copy?) {
      try {
        return await _fetch(
          (key: copy.key, nonce: copy.nonce, hash: copy.sha256),
          transfer,
          (cut) => Stream.fromIterable([
            for (final server in copy.servers)
              () => _downloadBlob(server, copy.sha256, transfer, cut),
          ]),
        );
      } on ChatFileException catch (e) {
        if (e.problem == ChatFileProblem.stopped) rethrow;
      }
    }
    final hash = file.sha256;
    return _fetch((key: file.key, nonce: file.nonce, hash: hash), transfer, (
      cut,
    ) async* {
      for (final url in [file.url, ...file.fallbacks]) {
        yield () => _downloadByLink(url, transfer, cut);
        yield () => _downloadAsReader(message.id, url, hash, transfer, cut);
      }
      // BUD-03: a blob that left its url may be on the servers of its sender
      if (hash == null) return;
      for (final server in await blossomServersFor(
        blossomServers,
        message.sender,
        fallback: const [],
      )) {
        yield () => _downloadBlob(server, hash, transfer, cut);
      }
    });
  }

  /// What the first of the downloads that works gives, decrypted. They all are
  /// of the same file, and go on from where one of them was cut.
  Future<LocalFile> _fetch(
    ({Uint8List key, Uint8List nonce, String? hash}) sealed,
    FileTransfer transfer,
    Stream<Future<LocalFile?> Function()> Function(CutDownload cut) downloads,
  ) async {
    var problem = ChatFileProblem.notFound;
    final hash = sealed.hash;
    final cut = _cutDownloads.remove(hash) ?? CutDownload();

    Future<LocalFile?> openFrom(Future<LocalFile?> Function() download) async {
      final wasCut = cut.length > 0;
      LocalFile? encrypted;
      try {
        encrypted = await download();
      } on LocalFileException {
        rethrow;
      } on Exception {
        // the next address may have it
      }
      try {
        if (transfer.isStopped) {
          throw const ChatFileException(ChatFileProblem.stopped);
        }
        if (encrypted == null) return null;
        transfer.value = null;
        return await decryptFile(
          encrypted,
          key: sealed.key,
          nonce: sealed.nonce,
          hash: hash,
        );
      } on DamagedFileException {
        problem = ChatFileProblem.damaged;
        // what came before the cut may be to blame
        return wasCut && cut.length == 0 ? await openFrom(download) : null;
      } finally {
        await encrypted?.discard();
      }
    }

    try {
      await for (final download in downloads(cut)) {
        final opened = await openFrom(download);
        if (opened != null) return opened;
      }
      throw ChatFileException(problem);
    } on ChatFileException {
      // without a hash, nothing tells what it is the start of
      if (hash != null && !_closing) _keepCut(hash, cut);
      rethrow;
    } finally {
      await cut.discard();
    }
  }

  /// What came of the files whose download was cut or stopped, by sha256, for
  /// as long as this session lasts.
  final _cutDownloads = <String, CutDownload>{};

  void _keepCut(String hash, CutDownload cut) {
    if (cut.length == 0) return;
    (_cutDownloads[hash] ??= CutDownload()).takeOver(cut);
    int inMemory() => _cutDownloads.values.map((cut) => cut.inMemory).sum;
    while (inMemory() > _maxFilesInMemory) {
      _cutDownloads.remove(_cutDownloads.keys.first);
    }
  }

  /// The file at [url], as anyone downloads it.
  Future<LocalFile?> _downloadByLink(
    String url,
    FileTransfer transfer,
    CutDownload cut,
  ) async {
    final named = Blossom.sha256MatchIn(url);
    if (named != null && cut.length == 0) {
      try {
        return await _downloadBlob(
          url.substring(0, named.start),
          named[1]!.toLowerCase(),
          transfer,
          cut,
        );
      } on LocalFileException {
        rethrow;
      } on Exception {
        // the hash of the url may name something else
        if (transfer.isStopped) rethrow;
      }
    }
    return _fileRequests.download(url, transfer: transfer, cut: cut);
  }

  Future<LocalFile?> _downloadBlob(
    String server,
    String hash,
    FileTransfer transfer,
    CutDownload cut,
  ) async {
    if (cut.length > 0) {
      final url = Uri.parse(server).resolve('/$hash').toString();
      return _fileRequests.download(url, transfer: transfer, cut: cut);
    }
    final blob = await blossom.getBlobStream(
      sha256: hash,
      serverUrls: [server],
      abortTrigger: transfer.stopped,
    );
    try {
      return await LocalFile.write(
        blob.data,
        onWritten: (length) => transfer.moved(length, blob.contentLength),
        onCut: cut.keep,
      );
    } on BlossomHashMismatchException {
      await cut.discard();
      rethrow;
    }
  }

  /// The file at [url] when it was uploaded for its readers alone: the key
  /// made for it reads what the user sent, and the identity what was sent to
  /// its inbox servers. Null when neither is one of them.
  Future<LocalFile?> _downloadAsReader(
    String id,
    String url,
    String? hash,
    FileTransfer transfer,
    CutDownload cut,
  ) async {
    final origin = Uri.parse(url).origin;
    final String authorization;
    if (_fileKeys[id] case final fileKey?) {
      authorization = await blossomAuthorization(
        signerFactory.create(fileKey),
        verb: 'get',
        server: origin,
        hash: hash,
      );
    } else if ((await _inboxServersOf(me)).contains(origin)) {
      authorization = await _readToken(origin);
    } else {
      return null;
    }
    return _fileRequests.download(
      url,
      authorization: authorization,
      maxBytes: kMaxReceivedBytes,
      transfer: transfer,
      cut: cut,
    );
  }

  /// What the identity signs to read every file sent to it on [origin], for a
  /// day: one signature, the first time the user opens such a file.
  Future<String> _readToken(String origin) async {
    final known =
        _readTokens[origin] ??
        switch (jsonDecode(await store.readToken(origin) ?? 'null')) {
          {'header': final String header, 'expiresAt': final int expiresAt} => (
            header: header,
            expiresAt: expiresAt,
          ),
          _ => null,
        };
    if (known != null && known.expiresAt > _now() + 60) {
      return (_readTokens[origin] = known).header;
    }
    final header = await blossomAuthorization(
      identity,
      verb: 'get',
      server: origin,
      lasts: readTokenLifetime,
    );
    final token = (
      header: header,
      expiresAt: _now() + readTokenLifetime.inSeconds,
    );
    _readTokens[origin] = token;
    await store.putReadToken(
      origin,
      jsonEncode({'header': token.header, 'expiresAt': token.expiresAt}),
    );
    return header;
  }

  void _remember(String id, LocalFile file) {
    _filesInMemory += file.inMemory - (_files.remove(id)?.inMemory ?? 0);
    _files[id] = file;
    while (_filesInMemory > _maxFilesInMemory && _files.length > 1) {
      _filesInMemory -= _files.remove(_files.keys.first)!.inMemory;
    }
  }

  /// Keeps the file of the message [id] on this device, until the message
  /// leaves it, and gives it where it is kept.
  Future<LocalFile> _keepFile(String id, LocalFile file) async {
    final writing = store.putFile(id, file);
    // [close] waits for it, whatever comes of it
    unawaited(_writing(writing.then((_) {}, onError: (_) {})));
    final kept = await writing;
    // it may have left meanwhile
    if (holds(id) || scheduled.has(id)) {
      _remember(id, kept);
      _copyFilesLater();
    } else {
      await store.deleteFiles([id]);
    }
    return kept;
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
      await _deleteFile(file, fileKey: fileKey);
    }
  }

  FileCopy? _fileCopyOf(String id) =>
      FileCopy.tryDecode(_state[fileCopyOf(id)]?.content);

  /// The headers of the messages whose file has a copy, the latest first.
  List<MessageHeader> _copiedHeaders() => [
    for (final name in _state.keys)
      if (messageOfFileCopy(name) case final id? when _fileCopyOf(id) != null)
        ?_headers[id],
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
    if (known != null || _dataRead || isRecent) return known;
    final waited = Completer<void>();
    final timer = Timer(delays.fileCopy, waited.complete);
    await Future.any([waited.future, _dataReading.future, transfer.stopped]);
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

  /// The servers the identity lists, then the others. That of iolite is left
  /// out: it forgets.
  Future<List<String>> _copyServers() async {
    final listed = await _readFileServers();
    return [
      for (final server in {...listed, ..._openServers})
        if (server != defaultInboxServer &&
            server != proposedFileServer &&
            isOnTheInternet(Uri.parse(server)))
          server,
    ];
  }

  /// See [FileCopies.seal]. A new copy has a key of its own.
  Future<(FileCopy, LocalFile)?> _sealFile(
    String id,
    FileTransfer transfer,
  ) async {
    final header = _headers[id];
    if (header == null) return null;
    final known = _fileCopyOf(id);
    try {
      final kept = await store.file(id);
      if (kept == null && known != null) {
        for (final server in known.servers) {
          final cut = CutDownload();
          try {
            final hash = known.sha256;
            return (known, (await _downloadBlob(server, hash, transfer, cut))!);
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
      final clear = kept ?? await _download(message, file, transfer);
      try {
        final key = known?.key ?? _randomBytes(32);
        final nonce = known?.nonce ?? _randomBytes(12);
        final sealed = await encryptFile(clear, key: key, nonce: nonce);
        final copy =
            known ??
            FileCopy(
              servers: const [],
              sha256: sealed.hash,
              key: key,
              nonce: nonce,
              fileKey: _newFileKey(),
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

  /// See [FileCopies.upload]. The key made for the copy signs, or a data key
  /// for the servers that only the user lists, which may allow it alone.
  Future<List<BlobUploadResult>> _uploadCopy(
    List<String> servers,
    FileCopy copy,
    LocalFile encrypted,
    FileTransfer transfer,
  ) async {
    final signer = _openServers.contains(servers.first)
        ? signerFactory.create(copy.fileKey)
        : writableKeys.firstOrNull;
    if (signer == null) return const [];
    try {
      return await _uploadTo(
        servers,
        encrypted,
        hash: copy.sha256,
        signer: signer,
        transfer: transfer,
      );
    } on ChatFileException {
      return const [];
    }
  }

  /// See [FileCopies.save].
  Future<void> _saveCopy(String id, FileCopy copy) async {
    final before = _fileCopyOf(id);
    final isReplaced = before != null && before.sha256 != copy.sha256;
    if (!holds(id) || isReplaced) return _deleteFileCopy(copy);
    _setState(fileCopyOf(id), copy.encode());
    final left = before?.servers.whereNot(copy.servers.contains).toList();
    if (left != null) unawaited(_deleteFileCopy(before!.at(left)));
  }

  /// Another device copied the same file, and [content] took the place of
  /// [before]: what that one names is of no use any more.
  void _dropReplacedCopy(String? before, String content) {
    final replaced = FileCopy.tryDecode(before);
    if (replaced == null) return;
    if (FileCopy.tryDecode(content)?.sha256 == replaced.sha256) return;
    unawaited(_deleteFileCopy(replaced));
  }

  /// The message [id] left: the copy of its file does too, for each device.
  void _forgetFileCopy(String id) {
    final name = fileCopyOf(id);
    final copy = _fileCopyOf(id);
    final entry = _state.remove(name);
    if (entry == null) return;
    _dirtyState.remove(name);
    entry.dTags.forEach(_deleteStateLater);
    unawaited(_writing(store.deleteState(name)));
    if (copy != null) unawaited(_deleteFileCopy(copy));
  }

  Future<void> _deleteFileCopy(FileCopy copy) async {
    final (open, others) = (<String>[], <String>[]);
    for (final server in copy.servers) {
      (_openServers.contains(server) ? open : others).add(server);
    }
    await _deleteBlob(copy.sha256, open, [signerFactory.create(copy.fileKey)]);
    await _deleteBlob(copy.sha256, others, _dataKeysHere);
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
      _headers.values.where((header) => header.conversationId == id),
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
            await _deleteFileCopy(copies[i]);
          }
        }(),
      ],
    ]).timeout(limit, onTimeout: () => const []);
  }

  /// The key made for [file] when there is one, then each data key, since
  /// any of them may have uploaded it.
  Future<void> _deleteFile(ChatFile file, {String? fileKey}) async {
    final hash = file.sha256;
    if (hash == null) return;
    final servers = {
      for (final url in [file.url, ...file.fallbacks]) Uri.parse(url).origin,
    }.toList();
    await _deleteBlob(hash, servers, [
      if (fileKey != null) signerFactory.create(fileKey),
      ..._dataKeysHere,
    ]);
  }

  /// The `dm` keys this device reaches, those that were replaced included.
  List<NostrSigner> get _dataKeysHere => [
    for (final key in list.keysOf(kDmScope)) ?dataSigners.signerOf(key.pubkey),
  ];

  /// Tries each of [signers] until one is the key that uploaded the blob.
  Future<void> _deleteBlob(
    String hash,
    List<String> servers,
    List<NostrSigner> signers,
  ) async {
    if (servers.isEmpty) return;
    for (final signer in signers) {
      if (_disposed) return;
      try {
        final results = await blossom.deleteBlob(
          sha256: hash,
          serverUrls: servers,
          auth: AuthPolicy.require(signer),
        );
        if (results.any((result) => result.success)) return;
      } catch (_) {
        // nobody waits for it: the next key may be the one that uploaded
      }
    }
  }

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
    _OpeningFile? opening,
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
    if (opening != null) _openingFiles[rumor.id] = opening;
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
    await wrapKeys.publish(wrap, relaySet: UrlSet.dm(recipient), account: me);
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
      if (state == DeliveryState.failed && _unreachable.contains(recipient)) {
        continue;
      }
      // it arrived, or the message was taken back
      if (!deliveriesOf(message.id).containsKey(recipient)) continue;
      final wrapId = deliveries.wrapOf(message.id, recipient);
      final wrap =
          await _queuedWrap(wrapId) ??
          await _wrap(message.rumor, recipient, message.expiresAt);
      // the queue never asks again a relay that refused
      if (wrapId != null) await queue.remove(wrapId, account: me);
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

  Future<KeyedWrap?> _queuedWrap(String? wrapId) async {
    if (wrapId == null) return null;
    final key = wrapKeys[wrapId];
    final record = await queue.get(wrapId, account: me);
    return key == null || record == null
        ? null
        : (event: record.event, key: key);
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
    final wrap = await key.sign(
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

  static Uint8List _randomBytes(int length) => Uint8List.fromList([
    for (var i = 0; i < length; i++) _random.nextInt(256),
  ]);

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
    for (final reaction in _reactions.values.toList()) {
      if (_disposed) return;
      if (isHeld(reaction.id)) continue;
      final expiresAt = _headers[reaction.target]?.expiresAt;
      if (_isPast(expiresAt)) continue;
      final copyId = await publish(reaction.rumor, expiresAt: expiresAt);
      if (!_disposed && _reactions.containsKey(reaction.id)) {
        await _keepCopies(reaction.id, {key.publicKey: copyId});
      }
    }
    for (final MapEntry(key: name, value: entry) in _state.entries.toList()) {
      if (_disposed) return;
      if (outbox.holdsState(key.publicKey, entry.dTags[key.publicKey])) {
        continue;
      }
      await _publishState(name, entry, key);
      if (!_disposed && identical(_state[name], entry)) {
        await store.putState(name, entry);
      }
    }
  }

  void markRead(Conversation conversation) {
    final last = _lastHeaderOf(conversation);
    if (last == null || last.order <= _markerOf(conversation.id)) return;
    _setState(readMarkerOf(conversation.id), '${last.order}');
  }

  void setDraft(String conversationId, String text) =>
      _setState(draftOf(conversationId), text);

  /// Has the draft of [conversationId] answer [message], or nothing when it is
  /// null.
  void setDraftReply(String conversationId, ChatMessage? message) =>
      _setState(draftReplyOf(conversationId), message?.id ?? '');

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
    _setSetting(settingsOf(conversationId), changes);
  }

  /// Null takes the setting away.
  void _setSetting(String state, Map<String, Object?> changes) {
    final settings = {...settingsIn(_state[state]?.content)};
    changes.forEach(
      (name, value) =>
          value == null ? settings.remove(name) : settings[name] = value,
    );
    _setState(state, settings.isEmpty ? '' : jsonEncode(settings));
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
    _setState(kBlockedState, jsonEncode(next.toList()..sort()));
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
    _setSetting(personOf(pubkey), {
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

  void _setState(String name, String content) {
    final current = _state[name];
    if ((current?.content ?? '') == content) return;
    _state[name] = StateEntry(
      createdAt: max(_now(), (current?.createdAt ?? 0) + 1),
      content: content,
      dTags: current?.dTags ?? {},
    );
    _dirtyState.add(name);
    _stateTimer?.cancel();
    _stateTimer = Timer(delays.state, _flushState);
    if (name.startsWith(_settingsPrefix)) _scheduleUnmute();
    _changed();
  }

  Future<void> _flushState() async {
    final keys = writableKeys;
    if (keys.isEmpty || _disposed) return;
    for (final name in _dirtyState.toList()) {
      final entry = _state[name];
      if (entry == null || !_dirtyState.remove(name)) continue;
      for (final key in keys) {
        await _publishState(name, entry, key);
      }
      if (identical(_state[name], entry)) await store.putState(name, entry);
    }
  }

  /// The `d` tag is random and the name is encrypted: anyone can compute the
  /// id of a conversation from its pubkeys, and would recognize the data key.
  Future<void> _publishState(
    String name,
    StateEntry entry,
    NostrSigner key,
  ) async {
    final d = entry.dTags[key.publicKey] ??= hexOf(_randomBytes(16));
    final event = await sealData(
      key,
      kind: kDataStateKind,
      tags: [
        ['d', d],
      ],
      content: {'name': name, 'content': entry.content},
      createdAt: entry.createdAt,
    );
    if (!_disposed) await _publishData(event);
  }

  static (String, String) _addressTag(String dataPubkey, String d) =>
      ('a', addressOfState(dataPubkey, d));

  void _deleteStateLater(String dataPubkey, String d) =>
      _deleteTagLater(dataPubkey, _addressTag(dataPubkey, d));

  void _deleteLater(String dataPubkey, String eventId) =>
      _deleteTagLater(dataPubkey, ('e', eventId));

  void _deleteTagLater(String dataPubkey, (String, String) tag) {
    _stale.putIfAbsent(dataPubkey, () => {}).add(tag);
    unawaited(outbox.forget([tag.$2]));
    _deletionTimer?.cancel();
    _deletionTimer = Timer(delays.deletion, _flushDeletions);
  }

  Future<void> _flushDeletions() async {
    if (_disposed || dataRelays.isEmpty) return;
    final stale = Map.of(_stale);
    _stale.clear();
    for (final MapEntry(key: dataPubkey, value: tags) in stale.entries) {
      final signer = dataSigners.signerOf(dataPubkey);
      if (signer == null || tags.isEmpty) continue;
      final deletions = await signDeletions(signer, [
        for (final (name, value) in tags)
          (
            tag: name,
            value: value,
            kind: name == 'a' ? kDataStateKind : kDataRecordKind,
          ),
      ]);
      for (final deletion in deletions) {
        await queue.publish(
          deletion,
          relaySet: UrlSet.explicit(dataRelays),
          account: me,
        );
      }
    }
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
    for (final transfer in _transfers.toList()) {
      transfer.stop();
    }
    await _opening.catchError((_) {});
    await _announcing;
    _fileCopyTimer?.cancel();
    // before the state goes out: it says where the copies are
    await _fileCopies.close();
    _stateTimer?.cancel();
    _deletionTimer?.cancel();
    _expiryTimer?.cancel();
    _unmuteTimer?.cancel();
    _fileTimer?.cancel();
    _copyTimer?.cancel();
    _lookupTimer?.cancel();
    await _followsFound?.cancel();
    await Future.wait(_histories.map((history) => history.close()));
    _histories.clear();
    await scheduled.close();
    await _flushState();
    await _flushDeletions();
    _disposed = true;
    await Future.wait(_writes.toList());
    await Future.wait(_cutDownloads.values.map((cut) => cut.discard()));
    // first, since a check waits for the outbox
    await outbox.close();
    await _dataRelayChecks.close();
    deliveries.close();
    _ownHttpClient?.close();
    _notifyTimer?.cancel();
    super.dispose();
  }
}
