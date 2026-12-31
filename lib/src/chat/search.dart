import 'package:dostr_nip19/dostr_nip19.dart';

import '../profiles.dart';
import 'chat_service.dart';
import 'models.dart';

const _marked = {
  'a': 'àáâãäåā',
  'c': 'çćč',
  'e': 'èéêëēėę',
  'i': 'ìíîïī',
  'n': 'ñń',
  'o': 'òóôõöøō',
  's': 'śš',
  'u': 'ùúûüū',
  'y': 'ýÿ',
  'z': 'źżž',
};

final _plain = {
  for (final MapEntry(key: plain, value: marked) in _marked.entries)
    for (final unit in marked.codeUnits) unit: plain.codeUnitAt(0),
};

/// [text] as it is searched: in lower case and without accents, each code
/// unit where it was, so that what is found there is found in [text] too.
String foldText(String text) {
  var lower = text.toLowerCase();
  if (lower.length != text.length) {
    // 'İ' lowers to two code units
    lower = String.fromCharCodes([
      for (final unit in text.codeUnits)
        switch (String.fromCharCode(unit).toLowerCase()) {
          final one when one.length == 1 => one.codeUnitAt(0),
          _ => unit,
        },
    ]);
  }
  if (!lower.codeUnits.any(_plain.containsKey)) return lower;
  return String.fromCharCodes([
    for (final unit in lower.codeUnits) _plain[unit] ?? unit,
  ]);
}

/// What the user looks for. A text holds it when it holds each of its words,
/// whatever their case and their accents.
class SearchQuery {
  final List<String> _words;

  SearchQuery(String text)
    : _words = foldText(text)
          .split(RegExp(r'\s+'))
          .where((word) => word.isNotEmpty)
          .toSet()
          .toList();

  bool get isEmpty => _words.isEmpty;

  /// Whom the npub, the nprofile or the link typed names. Null when anything
  /// else is typed.
  late final String? person = switch (_words) {
    // an npub may be the name in a name@domain address
    [final word] when !word.contains('@') => pubkeyIn(word),
    _ => null,
  };

  bool matches(String text) {
    if (isEmpty) return false;
    final folded = foldText(text);
    return _words.every(folded.contains);
  }

  /// Whether each word is in one of [names], or starts the npub of one of
  /// [pubkeys], or whether [person] is one of them. Any letter is somewhere in
  /// an npub, so only its start counts.
  bool matchesPeople(Iterable<String> names, Iterable<String> pubkeys) {
    if (isEmpty) return false;
    if (pubkeys.contains(person)) return true;
    final folded = [for (final name in names) foldText(name)];
    return _words.every((word) {
      if (folded.any((name) => name.contains(word))) return true;
      // alone, or at the end of a link
      final key = word.substring(word.lastIndexOf(RegExp('[:/#]')) + 1);
      return key.startsWith('npub1') &&
          pubkeys.any((pubkey) => Npub(pubkey).encode().startsWith(key));
    });
  }

  /// Where the words are in [text], as a start and an end, in order. Those
  /// that touch are one.
  List<(int, int)> rangesIn(String text) {
    final folded = foldText(text);
    final found = <(int, int)>[];
    for (final word in _words) {
      var at = folded.indexOf(word);
      while (at >= 0) {
        found.add((at, at + word.length));
        at = folded.indexOf(word, at + word.length);
      }
    }
    found.sort((a, b) => a.$1.compareTo(b.$1));
    final ranges = <(int, int)>[];
    for (final (start, end) in found) {
      if (ranges.isNotEmpty && start <= ranges.last.$2) {
        final (lastStart, lastEnd) = ranges.removeLast();
        ranges.add((lastStart, end > lastEnd ? end : lastEnd));
      } else {
        ranges.add((start, end));
      }
    }
    return ranges;
  }
}

/// What a search found, the latest first.
class SearchResults {
  final List<Conversation> conversations;
  final List<ChatMessage> messages;

  /// Whom the query names, when none of [conversations] is with them alone.
  final String? person;

  const SearchResults({
    this.conversations = const [],
    this.messages = const [],
    this.person,
  });

  bool get isEmpty =>
      conversations.isEmpty && messages.isEmpty && person == null;
}

/// The messages whose text holds [query] among those that were not read yet,
/// the latest first, a few at a time. A blocked account may be in.
Stream<List<ChatMessage>> searchOlder(ChatService chat, SearchQuery query) =>
    chat
        .pagesOf(where: (header) => !chat.isRead(header.id))
        .map(
          (messages) => [
            for (final message in messages)
              if (_isFound(chat, query, message)) message,
          ],
        );

bool _isFound(ChatService chat, SearchQuery query, ChatMessage message) =>
    message.file == null && query.matches(chat.textOf(message));

/// The conversations [query] names, by the name of their group, of a member
/// or by an npub, and the messages whose text holds it: those that were read,
/// and those of [older], which [searchOlder] gave. Someone the user has yet to
/// write to is found by their npub. [namesOf] gives the names of an account
/// this device knows, and [notesName] is the one of the notes to oneself. What
/// a blocked account wrote stays hidden.
SearchResults search(
  ChatService chat,
  SearchQuery query, {
  required Iterable<String> Function(String pubkey) namesOf,
  required String notesName,
  Iterable<ChatMessage> older = const [],
}) {
  if (query.isEmpty) return const SearchResults();
  final conversations = <Conversation>[];
  var person = query.person;
  final messages = {
    for (final message in older)
      if (chat.holds(message.id) && !chat.isBlocked(message.sender))
        message.id: message,
  };
  for (final conversation in chat.conversations) {
    final others = conversation.othersThan(chat.me);
    final names = [
      ?chat.subjectOf(conversation),
      if (others.contains(chat.me)) notesName,
      for (final pubkey in others) ...namesOf(pubkey),
    ];
    if (query.matchesPeople(names, others)) conversations.add(conversation);
    if (others.length == 1 && others.contains(person)) person = null;
    for (final message in chat.messagesOf(conversation)) {
      if (_isFound(chat, query, message)) messages[message.id] = message;
    }
  }
  return SearchResults(
    conversations: conversations,
    messages: messages.values.toList()
      ..sort((a, b) {
        final byTime = b.createdAt.compareTo(a.createdAt);
        return byTime != 0 ? byTime : b.id.compareTo(a.id);
      }),
    person: person,
  );
}
