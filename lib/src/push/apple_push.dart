import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_localizations.dart';
import '../chat/chat_service.dart';
import '../nostr_posts.dart';
import '../profiles.dart';
import 'notification_shelf.dart';
import 'push_device.dart';

/// iOS and macOS, through Apple (APNs). The notification service extension of
/// the app shows what the pushes bring, iolite running or not: this side gets
/// the device token, the callback of the push server and the taps. See
/// apple/Runner/ApplePush.swift.
class ApplePush implements PushDevice, NotificationShelf {
  static const _channel = MethodChannel('iolite/apple_push');

  void Function(PushDeviceEvent event)? _onEvent;
  void Function(String? payload)? _onTap;

  /// Whether a call to an identity can ring. The extension has to open the
  /// offer, so the key has to be on this device.
  final bool Function(String pubkey) mayRing;

  ApplePush({required this.mayRing}) {
    _channel.setMethodCallHandler(_answer);
  }

  static bool get isSupported =>
      !kIsWeb &&
      switch (defaultTargetPlatform) {
        TargetPlatform.iOS || TargetPlatform.macOS => true,
        _ => false,
      };

  Future<Object?> _answer(MethodCall call) async {
    final arguments = call.arguments;
    // all the identities share the one token of the app
    final instances = switch (arguments) {
      {'instances': final List instances} => instances.cast<String>(),
      _ => const <String>[],
    };
    switch ((call.method, arguments)) {
      case (
        'endpoint',
        {
          'token': final String token,
          'topic': final String topic,
          'sandbox': final bool sandbox,
          'p256dh': final String p256dh,
          'auth': final String auth,
        },
      ):
        final endpoint = ApnsEndpoint(
          token: token,
          topic: topic,
          sandbox: sandbox,
          p256dh: p256dh,
          auth: auth,
        );
        for (final instance in instances) {
          _onEvent?.call(EndpointGiven(instance, endpoint));
        }
      case ('endpointRefused', {'reason': final String reason}):
        for (final instance in instances) {
          _onEvent?.call(EndpointRefused(instance, reason));
        }
      case ('push', {'content': final Uint8List content}):
        for (final instance in instances) {
          _onEvent?.call(PushReceived(instance, content));
        }
      case ('tap', final String? payload):
        _onTap?.call(payload);
    }
    return null;
  }

  // PushDevice

  @override
  bool get isBrowser => false;

  // the extension has no way to CallKit on a Mac
  @override
  bool ringsFor(String pubkey) =>
      defaultTargetPlatform == TargetPlatform.iOS && mayRing(pubkey);

  @override
  Future<void> listen(void Function(PushDeviceEvent event) onEvent) async =>
      _onEvent = onEvent;

  @override
  Future<bool> hasDistributor() async => true;

  @override
  Future<bool> pickDistributor() async => true;

  @override
  Future<String?> distributor() async => 'apns';

  /// Apple has no VAPID: the push server signs for it with a key of the app.
  @override
  Future<void> register(String instance, {required String vapid}) =>
      _channel.invokeMethod('register', {'instance': instance});

  @override
  Future<void> unregister(String instance) =>
      _channel.invokeMethod('unregister', {'instance': instance});

  @override
  Future<bool> mayNotify({bool asks = false}) async =>
      await _channel.invokeMethod<bool>('mayNotify', {'asks': asks}) ?? false;

  @override
  Future<void> openSettings() => _channel.invokeMethod('openSettings');

  // NotificationShelf

  @override
  Future<void> open(void Function(String? payload) onTap) async =>
      _onTap = onTap;

  @override
  Future<String?> launchPayload() =>
      _channel.invokeMethod<String>('launchPayload');

  @override
  Future<void> post(NotificationContent content) =>
      _channel.invokeMethod('post', {
        'tag': content.tag,
        'title': content.title,
        'subtitle': content.identity,
        'body': singleLineOf(content) ?? '',
        'payload': content.payload,
        'alerts': content.alerts,
      });

  /// Also those the extension showed under [tag].
  @override
  Future<void> cancel(String tag) =>
      _channel.invokeMethod('cancel', {'tag': tag});

  @override
  Future<Set<String>> shown() async => {
    ...?await _channel.invokeListMethod<String>('shown'),
  };

  @override
  Future<void> settle() async {}

  /// On a Mac, where iolite also notifies what comes while it runs.
  Future<void> askToNotify() async {
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      await mayNotify(asks: true);
    }
  }

  /// The identity whose messages the user has before their eyes, null when
  /// iolite does not have the focus: the extension's notifications for it are
  /// not shown then.
  Future<void> showing(String? pubkey) =>
      _channel.invokeMethod('show', {'pubkey': pubkey});

  Future<String?> _readBook() => _channel.invokeMethod<String>('readBook');

  Future<void> _writeBook(String book) =>
      _channel.invokeMethod('writeBook', {'book': book});

  /// Into a keychain the extension shares, readable while the device is
  /// locked, never in a backup.
  Future<void> _saveKey(String pubkey, Uint8List secret) =>
      _channel.invokeMethod('saveKey', {'pubkey': pubkey, 'secret': secret});

  Future<void> _keepKeys(Set<String> pubkeys) =>
      _channel.invokeMethod('keepKeys', {'pubkeys': pubkeys.toList()});
}

/// What the notification service extension needs to word what a push brings,
/// as [MessageNotifications] would, and the keys it opens the messages with.
/// See apple/Sources/IoliteNotifications/Book.swift.
class NotificationBook {
  final ApplePush apple;
  final AppLocalizations Function() l10n;
  final Profiles profiles;
  final bool Function() hasSeveralIdentities;

  /// The identities whose messages wake this device.
  final Iterable<String> Function() wanted;

  /// The private key of an identity, in hex. Null when a bunker, an app or an
  /// extension keeps it: the extension then only says that a message came.
  final String? Function(String pubkey) privateKeyOf;

  static const _delay = Duration(seconds: 1);

  var _identities = <String, Map<String, Object?>>{};

  /// The keys in the keychain of the extension, null before the first look.
  Set<String>? _keys;

  /// The chat whose identity is the one of the session.
  ChatService? _chat;
  Timer? _writing;

  NotificationBook({
    required this.apple,
    required this.l10n,
    required this.profiles,
    required this.hasSeveralIdentities,
    required this.wanted,
    required this.privateKeyOf,
  });

  Future<void> open() async {
    final saved = await apple._readBook();
    if (saved == null) return;
    try {
      if (jsonDecode(saved) case {
        'identities': final Map<String, Object?> identities,
      }) {
        _identities = {
          for (final MapEntry(:key, :value) in identities.entries)
            if (value is Map<String, Object?>) key: value,
        };
      }
    } on FormatException {
      // of an older iolite
    }
  }

  /// Takes in what [chat] says of its identity, soon.
  void follow(ChatService chat) {
    _chat = chat;
    if (wanted().contains(chat.me)) _writeSoon();
  }

  /// Follows the identities that want notifications: their keys, and what
  /// the book says of them.
  void sync() => _writeSoon();

  void _writeSoon() {
    _writing?.cancel();
    _writing = Timer(_delay, () => unawaited(write()));
  }

  /// Writes it now. Throws nothing: the extension makes do without.
  Future<void> write() async {
    _writing?.cancel();
    _writing = null;
    final wanted = this.wanted().toSet();
    try {
      await _syncKeys(wanted);
      _identities.removeWhere((pubkey, _) => !wanted.contains(pubkey));
      if (_chat case final chat? when wanted.contains(chat.me)) {
        _identities[chat.me] = _entryOf(chat);
      }
      final several = hasSeveralIdentities();
      final l10n = this.l10n();
      await apple._writeBook(
        jsonEncode({
          'strings': {
            'newMessage': l10n.newMessage,
            'messageRequests': l10n.messageRequests,
            'image': l10n.image,
            'video': l10n.video,
            'audio': l10n.audio,
            'file': l10n.file,
            'groupNamed': l10n.groupNamed('{name}'),
            'groupNameRemoved': l10n.groupNameRemoved,
            'voiceCall': l10n.voiceCall,
            'videoCall': l10n.videoCall,
            'cashuToken': l10n.cashuToken,
            'lightningInvoice': l10n.lightningInvoice,
            'publicNote': l10n.nostrPost(PostKind.note.name),
            'article': l10n.nostrPost(PostKind.article.name),
            'post': l10n.nostrPost(PostKind.other.name),
          },
          'identities': {
            for (final pubkey in wanted)
              pubkey: {
                ...?_identities[pubkey],
                'name': several ? _nameOf(pubkey) : null,
              },
          },
        }),
      );
    } on PlatformException {
      // the extension says that a message came
    }
  }

  Future<void> _syncKeys(Set<String> wanted) async {
    final keys = <String>{};
    for (final pubkey in wanted) {
      final key = privateKeyOf(pubkey);
      if (key == null) continue;
      keys.add(pubkey);
      if (_keys?.contains(pubkey) ?? false) continue;
      await apple._saveKey(pubkey, _bytesOf(key));
    }
    if (!setEquals(keys, _keys)) await apple._keepKeys(keys);
    _keys = keys;
  }

  Map<String, Object?> _entryOf(ChatService chat) {
    final conversations = chat.conversations;
    final known = chat.known;
    final names = <String, String>{
      for (final pubkey in {
        // a message can mention the user
        chat.me,
        ...known,
        for (final conversation in conversations)
          ...conversation.othersThan(chat.me),
      })
        if (chat.nameGivenTo(pubkey) ?? profiles.known(pubkey)?.name
            case final name? when name.isNotEmpty)
          pubkey: name,
    };
    return {
      'known': known.toList(),
      'accepted': [
        for (final conversation in conversations)
          if (chat.isAccepted(conversation)) conversation.id,
      ],
      'names': names,
      'subjects': {
        for (final conversation in conversations)
          if (chat.subjectOf(conversation) case final subject?
              when subject.isNotEmpty)
            conversation.id: subject,
      },
      'muted': {
        for (final conversation in conversations)
          if (chat.isMuted(conversation.id))
            conversation.id: chat.mutedUntil(conversation.id) ?? 0,
      },
      'blocked': chat.blocked.toList(),
      'relays': [for (final relay in chat.identityRelays) relay.toString()],
    };
  }

  String _nameOf(String pubkey) => switch (profiles.known(pubkey)?.name) {
    final name? when name.isNotEmpty => name,
    _ => shortNpub(pubkey),
  };

  static Uint8List _bytesOf(String hex) => Uint8List.fromList([
    for (var i = 0; i + 1 < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ]);

  void dispose() => _writing?.cancel();
}
