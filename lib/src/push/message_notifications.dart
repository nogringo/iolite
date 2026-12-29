import 'dart:convert';
import 'dart:math';

import 'package:collection/collection.dart';

import '../../l10n/app_localizations.dart';
import '../chat/chat_service.dart';
import '../chat/models.dart';
import '../mentions.dart';
import '../profiles.dart';
import '../storage/local_store.dart';
import '../ui/file_widgets.dart' show fileLabel;
import '../ui/message_cards.dart' show wordsOf;
import 'notification_shelf.dart';

/// What a notification opens: the messages of an identity, at a conversation
/// when it names one.
typedef NotificationTarget = ({String pubkey, String? conversationId});

/// The conversations of a chat whose latest message someone else wrote since
/// it started, each time another comes. What came before is left alone, or a
/// launch would ring for all the messages the device missed.
class Arrivals {
  final ChatService chat;

  /// In seconds.
  final int _since;
  final _seen = <String>{};

  Arrivals(this.chat, {int? since})
    : _since = since ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;

  /// Those that came since the last call.
  List<Conversation> take() => [
    for (final conversation in chat.conversations)
      if (conversation.last case final last?
          when last.sender != chat.me &&
              last.createdAt >= _since &&
              !chat.isBlocked(last.sender) &&
              _seen.add(last.id))
        conversation,
  ];
}

/// The notifications of this device: one for each conversation with unread
/// messages, and one for all the requests of an identity. Their tags give back
/// what they are about.
class MessageNotifications {
  final Profiles profiles;
  final AppLocalizations Function() l10n;

  /// Whether a notification has to say which identity it is for.
  final bool Function() hasSeveralIdentities;

  final void Function(NotificationTarget target) onOpened;
  final NotificationShelf shelf;

  static const _requests = 'requests';
  static const _unopened = 'unopened';
  static const _call = 'call';
  static const _missedCall = 'missed-call:';
  static const _maxShown = 8;
  static const _namesStay = Duration(days: 7);

  /// The tags shown since this process started or found then, gone or not.
  final _tags = <String>{};
  String? _lastOpened;

  MessageNotifications({
    required this.profiles,
    required this.l10n,
    required this.hasSeveralIdentities,
    required this.onOpened,
    NotificationShelf? shelf,
  }) : shelf = shelf ?? AndroidShelf(l10n);

  Future<void> open() async {
    await shelf.open(_open);
    await recall();
  }

  /// Takes in those the system showed without iolite, such as what the
  /// notification service extension of iOS and macOS shows for a push.
  Future<void> recall() async => _tags.addAll(await shelf.shown());

  /// Opens what the user tapped, when that opened the app.
  Future<void> openLaunching() async => _open(await shelf.launchPayload());

  void _open(String? payload) {
    // the activity keeps what it was opened with
    if (payload == null || payload == _lastOpened) return;
    _lastOpened = payload;
    if (jsonDecode(payload) case {
      'pubkey': final String pubkey,
      'conversation': final String? conversationId,
    }) {
      onOpened((pubkey: pubkey, conversationId: conversationId));
    }
  }

  static String _tagOf(String pubkey, String about) => '$pubkey:$about';

  /// Shows what is unread in [conversation], or takes its notification away
  /// when nothing is. Makes a sound with [alerts].
  Future<void> show(
    ChatService chat,
    Conversation conversation, {
    bool alerts = false,
  }) async {
    if (chat.isRequest(conversation)) return _showRequests(chat, alerts);
    final unread = _unreadIn(chat, conversation);
    final tag = _tagOf(chat.me, conversation.id);
    if (unread.isEmpty || chat.isMuted(conversation.id)) return _cancel(tag);
    final l10n = this.l10n();
    final store = chat.store.store;
    final shown = unread.skip(max(0, unread.length - _maxShown)).toList();
    final names = {
      for (final sender in {for (final message in shown) message.sender})
        sender: await nameOf(sender, chat),
    };
    final mentioned = await _mentionedIn(shown, chat);
    final isGroup = chat.isGroup(conversation);
    final title = isGroup
        ? chat.subjectOf(conversation) ?? await _membersOf(chat, conversation)
        : names[shown.last.sender]!;
    String textIn(ChatMessage message) => switch (message.file) {
      final file? => fileLabel(l10n, file),
      null when isGroup && message.onlyNames =>
        message.subject!.isEmpty
            ? l10n.groupNameRemoved
            : l10n.groupNamed(message.subject!),
      null => wordsOf(
        l10n,
        chat.textOf(message),
        (pubkey) => mentioned[pubkey] ?? shortNpub(pubkey),
      ),
    };
    await _post(
      tag,
      title: title,
      body: textIn(shown.last),
      pubkey: chat.me,
      conversationId: conversation.id,
      alerts: alerts,
      at: shown.last.createdAt,
      store: store,
      expiresAt: shown.map((message) => message.expiresAt).nonNulls.minOrNull,
      group: isGroup ? title : null,
      messages: [
        for (final message in shown)
          (
            sender: names[message.sender]!,
            senderKey: message.sender,
            text: textIn(message),
            at: _timeOf(message.createdAt),
          ),
      ],
    );
  }

  /// What strangers write is neither named nor quoted.
  Future<void> _showRequests(ChatService chat, bool alerts) async {
    final requests = _unreadRequestsOf(chat);
    final tag = _tagOf(chat.me, _requests);
    if (requests.isEmpty) return _cancel(tag);
    final l10n = this.l10n();
    await _post(
      tag,
      title: l10n.messageRequests,
      body: l10n.requestCount(requests.length),
      pubkey: chat.me,
      alerts: alerts,
      store: chat.store.store,
    );
  }

  /// A message came that [pubkey] could not read without the user.
  Future<void> showUnopened(String pubkey) => _post(
    _tagOf(pubkey, _unopened),
    title: l10n().newMessage,
    pubkey: pubkey,
    alerts: true,
  );

  /// [name] calls [pubkey]. A tap opens iolite, which shows the call.
  Future<void> showCall(
    String pubkey, {
    required String name,
    required bool isVideo,
    String? conversationId,
  }) => _post(
    _tagOf(pubkey, _call),
    title: name,
    body: isVideo ? l10n().videoCall : l10n().voiceCall,
    pubkey: pubkey,
    conversationId: conversationId,
    alerts: true,
  );

  Future<void> clearCall(String pubkey) => _cancel(_tagOf(pubkey, _call));

  Future<void> showMissedCall(
    String pubkey, {
    required String peer,
    required String name,
    required bool isVideo,
    String? conversationId,
  }) => _post(
    _tagOf(pubkey, '$_missedCall$peer'),
    title: name,
    body: isVideo ? l10n().missedVideoCall : l10n().missedCall,
    pubkey: pubkey,
    conversationId: conversationId,
    alerts: false,
  );

  /// Brings the notifications of [chat] to what it holds now: messages may
  /// have been taken back.
  Future<void> refresh(ChatService chat) async {
    for (final tag in await shelf.shown()) {
      final conversation = _aboutIn(tag, chat);
      if (conversation != null) await show(chat, conversation);
    }
    await clearRead(chat);
  }

  /// Takes away the notifications of [chat] where nothing is unread anymore.
  Future<void> clearRead(ChatService chat) async {
    for (final tag in _tags.toList()) {
      if (!tag.startsWith(_tagOf(chat.me, ''))) continue;
      final isRead = tag == _tagOf(chat.me, _requests)
          ? _unreadRequestsOf(chat).isEmpty
          : switch (_aboutIn(tag, chat)) {
              final conversation? =>
                chat.isRequest(conversation) ||
                    chat.isMuted(conversation.id) ||
                    _unreadIn(chat, conversation).isEmpty,
              null => !_isOfNoConversation(tag, chat.me),
            };
      if (isRead) await _cancel(tag);
    }
  }

  static bool _isOfNoConversation(String tag, String pubkey) =>
      tag == _tagOf(pubkey, _unopened) ||
      tag == _tagOf(pubkey, _call) ||
      tag.startsWith(_tagOf(pubkey, _missedCall));

  /// iolite opened all that a push brought.
  Future<void> settle() => shelf.settle();

  /// The user has the messages of [pubkey] before their eyes.
  Future<void> clearUnopened(String pubkey) =>
      _cancel(_tagOf(pubkey, _unopened));

  /// Takes away all the notifications of [pubkey].
  Future<void> clear(String pubkey) async {
    for (final tag in {..._tags, ...await shelf.shown()}) {
      if (tag.startsWith(_tagOf(pubkey, ''))) await _cancel(tag);
    }
  }

  Conversation? _aboutIn(String tag, ChatService chat) {
    final start = _tagOf(chat.me, '');
    return tag.startsWith(start)
        ? chat.conversationById(tag.substring(start.length))
        : null;
  }

  static List<ChatMessage> _unreadIn(
    ChatService chat,
    Conversation conversation,
  ) {
    final readAt = chat.readAt(conversation);
    return [
      for (final message in chat.messagesOf(conversation))
        if (message.sender != chat.me && chat.orderOf(message) > readAt)
          message,
    ];
  }

  static List<Conversation> _unreadRequestsOf(ChatService chat) => [
    for (final conversation in chat.conversations)
      if (chat.isRequest(conversation) && chat.unreadOf(conversation) > 0)
        conversation,
  ];

  Future<String> _membersOf(ChatService chat, Conversation conversation) async {
    final others = conversation.othersThan(chat.me).toList();
    final names = [
      for (final pubkey in others.take(3)) await nameOf(pubkey, chat),
    ];
    final more = others.length - names.length;
    return '${names.join(', ')}${more > 0 ? ' +$more' : ''}';
  }

  Future<String> nameOf(
    String pubkey,
    ChatService chat, {
    bool isMentioned = false,
  }) async =>
      chat.nameGivenTo(pubkey) ??
      await _nameOf(pubkey, chat.store.store, isMentioned: isMentioned);

  /// The names of those [messages] mention, by pubkey.
  Future<Map<String, String>> _mentionedIn(
    List<ChatMessage> messages,
    ChatService chat,
  ) async => Map.fromEntries(
    await Future.wait([
      for (final pubkey in {
        for (final message in messages)
          for (final mention in mentionsIn(chat.textOf(message)))
            mention.pubkey,
      })
        nameOf(
          pubkey,
          chat,
          isMentioned: true,
        ).then((name) => MapEntry(pubkey, name)),
    ]),
  );

  /// The name of [pubkey], kept in [store] so that most pushes ask no relay
  /// about who wrote. The relays of someone who [isMentioned] are not asked:
  /// they would learn when the message comes.
  Future<String> _nameOf(
    String pubkey,
    LocalStore store, {
    bool isMentioned = false,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    String? kept;
    if (await store.read(Tables.names, pubkey) case final saved?) {
      if (jsonDecode(saved) case {
        'name': final String? name,
        'at': final int at,
      }) {
        kept = name;
        final isRecent = now - at < _namesStay.inMilliseconds;
        if (isRecent && profiles.known(pubkey) == null) {
          return name ?? shortNpub(pubkey);
        }
      }
    }
    final profile =
        profiles.known(pubkey) ??
        await (isMentioned
                ? profiles
                      .readMeanwhile([pubkey])
                      .then((_) => profiles.known(pubkey))
                : profiles.of(pubkey))
            .timeout(const Duration(seconds: 4), onTimeout: () => null);
    if (profile != null) {
      kept = profile.name;
      await store.write(Tables.names, {
        pubkey: jsonEncode({'name': kept, 'at': now}),
      });
    }
    return kept ?? shortNpub(pubkey);
  }

  Future<void> _post(
    String tag, {
    required String title,
    required String pubkey,
    required bool alerts,
    String? body,
    String? conversationId,
    int? at,
    int? expiresAt,
    LocalStore? store,
    String? group,
    List<QuotedMessage> messages = const [],
  }) async {
    final left = expiresAt == null
        ? null
        : _timeOf(expiresAt).difference(DateTime.now());
    if (left != null && left <= Duration.zero) return _cancel(tag);
    _tags.add(tag);
    await shelf.post(
      NotificationContent(
        tag: tag,
        title: title,
        body: body,
        isRequest: tag == _tagOf(pubkey, _requests),
        alerts: alerts,
        at: at == null ? null : _timeOf(at),
        lasts: left,
        identity: store != null && hasSeveralIdentities()
            ? await _nameOf(pubkey, store)
            : null,
        group: group,
        messages: messages,
        payload: jsonEncode({
          'pubkey': pubkey,
          'conversation': conversationId,
          // tells a tap from the one before
          'at': DateTime.now().microsecondsSinceEpoch,
        }),
      ),
    );
  }

  Future<void> _cancel(String tag) async {
    if (_tags.remove(tag)) await shelf.cancel(tag);
  }

  static DateTime _timeOf(int seconds) =>
      DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
}
