import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dostr_nip01/dostr_nip01.dart';

const kChatMessageKind = 14;
const kAppStateKind = 30078;

/// The sha256 of the sorted participant pubkeys, the user's included.
String conversationIdOf(Iterable<String> participants) {
  final sorted = participants.toSet().toList()..sort();
  return sha256.convert(utf8.encode(sorted.join())).toString();
}

class ChatMessage {
  final Nip01Event rumor;
  final Set<String> participants;
  final String conversationId;

  ChatMessage._(this.rumor, this.participants)
    : conversationId = conversationIdOf(participants);

  factory ChatMessage.fromRumor(Nip01Event rumor) => ChatMessage._(rumor, {
    rumor.pubkey,
    for (final tag in rumor.tags)
      if (tag.length > 1 && tag[0] == 'p') tag[1],
  });

  String get id => rumor.id;
  String get sender => rumor.pubkey;
  int get createdAt => rumor.createdAt;
  String get content => rumor.content;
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
