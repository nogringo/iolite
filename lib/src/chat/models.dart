import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dostr_nip01/dostr_nip01.dart';

const kChatMessageKind = 14;
const kAppStateKind = 30078;
const kReportKind = 1984;

/// The types of a NIP-56 report, named as they are written in its tag.
enum ReportType {
  spam,
  impersonation,
  illegal,
  nudity,
  profanity,
  malware,
  other,
}

/// The sha256 of the sorted participant pubkeys, the user's included.
String conversationIdOf(Iterable<String> participants) {
  final sorted = participants.toSet().toList()..sort();
  return sha256.convert(utf8.encode(sorted.join())).toString();
}

/// A group name on one line, as it is sent and shown.
String cleanSubject(String subject) =>
    subject.replaceAll(RegExp(r'\s+'), ' ').trim();

/// NIP-40: when [event] expires, in seconds, or null when it stays.
int? expirationOf(Nip01Event event) =>
    int.tryParse(event.getFirstTag('expiration') ?? '');

class ChatMessage {
  final Nip01Event rumor;
  final Set<String> participants;
  final String conversationId;

  /// When the message disappears, in seconds. Its wraps say it, never the
  /// rumor.
  final int? expiresAt;

  /// NIP-17: the name this message gives its conversation, empty when it
  /// takes the name away, null when it says nothing of it.
  final String? subject;

  ChatMessage._(this.rumor, this.participants, this.expiresAt)
    : conversationId = conversationIdOf(participants),
      subject = rumor.tags
          .where((tag) => tag.length > 1 && tag[0] == 'subject')
          .map((tag) => cleanSubject(tag[1]))
          .firstOrNull;

  factory ChatMessage.fromRumor(Nip01Event rumor, {int? expiresAt}) =>
      ChatMessage._(rumor, {
        rumor.pubkey,
        for (final tag in rumor.tags)
          if (tag.length > 1 && tag[0] == 'p') tag[1],
      }, expiresAt);

  String get id => rumor.id;
  String get sender => rumor.pubkey;
  int get createdAt => rumor.createdAt;
  String get content => rumor.content;

  /// Sent to name the conversation, with nothing to read.
  bool get onlyNames => subject != null && content.isEmpty;
}

class Conversation {
  final String id;
  final Set<String> participants;
  final List<ChatMessage> messages = [];

  Conversation(this.id, this.participants);

  ChatMessage? get last => messages.isEmpty ? null : messages.last;

  Set<String> othersThan(String me) {
    final others = participants.difference({me});
    return others.isEmpty ? {me} : others;
  }

  void add(ChatMessage message) {
    var index = messages.length;
    while (index > 0 && _isAfter(messages[index - 1], message)) {
      index--;
    }
    messages.insert(index, message);
  }

  static bool _isAfter(ChatMessage a, ChatMessage b) =>
      a.createdAt > b.createdAt ||
      (a.createdAt == b.createdAt && a.id.compareTo(b.id) > 0);
}

String readMarkerOf(String conversationId) => 'iolite:read:$conversationId';
String draftOf(String conversationId) => 'iolite:draft:$conversationId';
String settingsOf(String conversationId) =>
    'iolite:conversation:$conversationId';
const kBlockedState = 'iolite:blocked';

/// The setting of a conversation that holds the seconds after which what the
/// user sends there disappears.
const kDisappearAfter = 'disappearAfter';

/// The settings in the content of a [settingsOf] entry, a JSON object.
Map<String, Object?> settingsIn(String? content) {
  if (content == null || content.isEmpty) return const {};
  final Object? decoded;
  try {
    decoded = jsonDecode(content);
  } on FormatException {
    return const {};
  }
  return decoded is Map<String, Object?> ? decoded : const {};
}

/// The pubkeys in the content of a [kBlockedState] entry, a JSON array.
Set<String> blockedOf(String? content) {
  if (content == null || content.isEmpty) return const {};
  final Object? decoded;
  try {
    decoded = jsonDecode(content);
  } on FormatException {
    return const {};
  }
  return decoded is List ? decoded.whereType<String>().toSet() : const {};
}

class StateEntry {
  final int createdAt;
  final String content;

  /// The wrap that holds this version under each data key.
  final Map<String, String> wraps;

  StateEntry({
    required this.createdAt,
    required this.content,
    required this.wraps,
  });

  Map<String, Object?> toMap() => {
    'createdAt': createdAt,
    'content': content,
    'wraps': wraps,
  };

  static StateEntry? fromMap(Map<String, Object?> map) => switch (map) {
    {
      'createdAt': final int createdAt,
      'content': final String content,
      'wraps': final Map wraps,
    } =>
      StateEntry(
        createdAt: createdAt,
        content: content,
        wraps: wraps.cast<String, String>(),
      ),
    _ => null,
  };
}
