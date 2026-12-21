import 'dart:convert';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../../l10n/app_localizations.dart';
import '../chat/chat_service.dart';
import '../chat/models.dart';
import '../profiles.dart';
import '../storage/local_store.dart';
import '../ui/file_widgets.dart' show fileLabel;

/// What a notification opens: the messages of an identity, at a conversation
/// when it names one.
typedef NotificationTarget = ({String pubkey, String? conversationId});

/// The notifications of this device (Android): one for each conversation with
/// unread messages that a push brought, and one for all the requests of an
/// identity.
class MessageNotifications {
  final Profiles profiles;
  final AppLocalizations Function() l10n;

  /// Whether a notification has to say which identity it is for.
  final bool Function() hasSeveralIdentities;

  final void Function(NotificationTarget target) onOpened;

  static const _messages = 'messages';
  static const _requests = 'requests';
  static const _unopened = 'unopened';
  static const _maxShown = 8;
  static const _namesStay = Duration(days: 7);

  // told apart by their tags, which give back what they are about
  static const _id = 0;

  final _plugin = AndroidFlutterLocalNotificationsPlugin();

  /// The tags shown since this process started or found then, gone or not.
  final _tags = <String>{};
  String? _lastOpened;

  MessageNotifications({
    required this.profiles,
    required this.l10n,
    required this.hasSeveralIdentities,
    required this.onOpened,
  });

  Future<void> open() async {
    await _plugin.initialize(
      settings: const AndroidInitializationSettings('ic_notification'),
      onDidReceiveNotificationResponse: (response) => _open(response.payload),
    );
    _tags.addAll(await _shown());
  }

  /// Opens what the user tapped, when that opened the app.
  Future<void> openLaunching() async {
    final launch = await _plugin.getNotificationAppLaunchDetails();
    if (launch == null || !launch.didNotificationLaunchApp) return;
    _open(launch.notificationResponse?.payload);
  }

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
    if (unread.isEmpty) return _cancel(tag);
    final l10n = this.l10n();
    final store = chat.store.store;
    final shown = unread.skip(max(0, unread.length - _maxShown)).toList();
    final names = {
      for (final sender in {for (final message in shown) message.sender})
        sender: await _nameOf(sender, store),
    };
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
      null => chat.textOf(message),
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
      style: MessagingStyleInformation(
        Person(name: l10n.you),
        conversationTitle: isGroup ? title : null,
        groupConversation: isGroup,
        messages: [
          for (final message in shown)
            Message(
              textIn(message),
              _timeOf(message.createdAt),
              Person(name: names[message.sender], key: message.sender),
            ),
        ],
      ),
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

  /// Brings the notifications of [chat] to what it holds now: messages may
  /// have been taken back.
  Future<void> refresh(ChatService chat) async {
    for (final tag in await _shown()) {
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
                    _unreadIn(chat, conversation).isEmpty,
              null => tag != _tagOf(chat.me, _unopened),
            };
      if (isRead) await _cancel(tag);
    }
  }

  /// The user has the messages of [pubkey] before their eyes.
  Future<void> clearUnopened(String pubkey) =>
      _cancel(_tagOf(pubkey, _unopened));

  /// Takes away all the notifications of [pubkey].
  Future<void> clear(String pubkey) async {
    for (final tag in {..._tags, ...await _shown()}) {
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
    final readAt = chat.readAt(conversation.id);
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
      for (final pubkey in others.take(3))
        await _nameOf(pubkey, chat.store.store),
    ];
    final more = others.length - names.length;
    return '${names.join(', ')}${more > 0 ? ' +$more' : ''}';
  }

  /// The name of [pubkey], kept in [store] so that most pushes ask no relay
  /// about who wrote.
  Future<String> _nameOf(String pubkey, LocalStore store) async {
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
        await profiles
            .of(pubkey)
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
    StyleInformation? style,
  }) async {
    final l10n = this.l10n();
    final isRequest = tag == _tagOf(pubkey, _requests);
    final left = expiresAt == null
        ? null
        : _timeOf(expiresAt).difference(DateTime.now()).inMilliseconds;
    if (left != null && left <= 0) return _cancel(tag);
    _tags.add(tag);
    await _plugin.show(
      id: _id,
      title: title,
      body: body,
      notificationDetails: AndroidNotificationDetails(
        isRequest ? _requests : _messages,
        isRequest ? l10n.messageRequests : l10n.messages,
        tag: tag,
        importance: isRequest ? Importance.defaultImportance : Importance.high,
        priority: isRequest ? Priority.defaultPriority : Priority.high,
        category: AndroidNotificationCategory.message,
        visibility: NotificationVisibility.private,
        styleInformation: style,
        silent: !alerts,
        // strangers ring once until the user looks
        onlyAlertOnce: isRequest,
        when: at == null ? null : at * 1000,
        timeoutAfter: left,
        subText: store != null && hasSeveralIdentities()
            ? await _nameOf(pubkey, store)
            : null,
      ),
      payload: jsonEncode({
        'pubkey': pubkey,
        'conversation': conversationId,
        // tells a tap from the one before
        'at': DateTime.now().microsecondsSinceEpoch,
      }),
    );
  }

  Future<void> _cancel(String tag) async {
    if (_tags.remove(tag)) await _plugin.cancel(id: _id, tag: tag);
  }

  Future<Set<String>> _shown() async => {
    for (final notification in await _plugin.getActiveNotifications())
      ?notification.tag,
  };

  static DateTime _timeOf(int seconds) =>
      DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
}
