import 'dart:collection' show ListQueue;
import 'dart:math';

import 'models.dart';

/// What this device holds of the messages, in memory: the header of each one,
/// where it goes among those of its conversation, the versions an edit took
/// the place of, the reactions, and what was taken back.
class MessageIndex {
  /// Every message, read or not.
  final _headers = <String, MessageHeader>{};
  final _expiring = <String, MessageHeader>{};

  final _reactions = <String, Reaction>{};

  /// The reactions by the message they name. One may wait there for a message
  /// that comes after it.
  final _reactionsTo = <String, List<Reaction>>{};

  /// The messages and reactions taken back, each as [deletionOf] names it.
  final _deleted = <String>{};

  /// For the id of each message an edit took the place of, the version that
  /// did, by who said so. Only the author of that version is believed.
  final _editsOf = <String, Map<String, String>>{};

  /// The other way: the messages each version may have taken the place of.
  final _editedFrom = <String, Set<String>>{};

  /// The messages that say they come after the message of each id.
  final _followers = <String, Set<String>>{};

  bool holds(String id) => _headers.containsKey(id);

  MessageHeader? operator [](String? id) => _headers[id];

  Iterable<MessageHeader> get headers => _headers.values;

  int get length => _headers.length;

  /// Those that disappear at a time of their own.
  Iterable<MessageHeader> get expiring => _expiring.values;

  void hold(MessageHeader header) {
    _headers[header.id] = header;
    if (header.expiresAt != null) _expiring[header.id] = header;
    if (header.after case final after?) {
      (_followers[after] ??= {}).add(header.id);
    }
  }

  void unhold(MessageHeader header) {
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
  int orderOf(MessageHeader header) {
    final after = header.after;
    if (after == null) return header.time;
    final held = heldIdOf(after);
    final followed = held == null ? null : _headers[held];
    if (followed == null) return max(header.time, (header.afterAt ?? -1) + 1);
    if (followed.id == header.id ||
        followed.conversationId != header.conversationId) {
      return header.time;
    }
    return max(header.time, followed.order + 1);
  }

  /// Those that say they follow [header], or a version it took the place of.
  Iterable<MessageHeader> followersOf(MessageHeader header) => [
    for (final version in versionsOf(header.id, header.sender))
      for (final id in _followers[version] ?? const <String>{})
        if (id != header.id) ?_headers[id],
  ];

  /// How many times one message moves at most while others do: those that
  /// say they follow each other in a loop would move forever.
  static const _maxMoves = 64;

  /// Places [headers], then those that follow them when they moved, or when
  /// they are [fresh] and their followers waited for them. Gives the ids of
  /// the conversations where some moved.
  Set<String> place(Iterable<MessageHeader> headers, {required bool fresh}) {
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
      final order = orderOf(header);
      final isMoved = order != header.order;
      header.order = order;
      if (isMoved) moved.add(header.conversationId);
      if (isMoved || waited.remove(header.id)) {
        next.addAll(followersOf(header));
      }
    }
    return moved;
  }

  /// Those that say they follow the message [id], held or not.
  Iterable<MessageHeader> followersNaming(String id) => [
    for (final follower in _followers[id] ?? const <String>{})
      ?_headers[follower],
  ];

  void noteEdit(String id, String author, String into) {
    (_editsOf[id] ??= {})[author] = into;
    (_editedFrom[into] ??= {}).add(id);
  }

  /// Whether the message [id] of [author] gave its place to a version they
  /// made, which takes its reactions and the answers to it.
  bool isEdited(String id, String author) =>
      _editsOf[id]?.containsKey(author) == true && !isRemoved(id);

  /// The message [id] of [author], and the versions it took the place of.
  Set<String> versionsOf(String id, String author) {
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
  String? heldIdOf(String id) {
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

  void addDeleted(Iterable<String> deletions) => _deleted.addAll(deletions);

  /// Whether [deletion] is new, as [deletionOf] or [removalOf] names it.
  bool markDeleted(String deletion) => _deleted.add(deletion);

  /// Whether the user removed the message [id], whoever wrote it.
  bool isRemoved(String id) => _deleted.contains(removalOf(id));

  /// Whether its author took back the rumor [id], or the user removed it.
  bool isGone(String id, String author) =>
      _deleted.contains(deletionOf(id, author)) || isRemoved(id);

  bool hasReaction(String id) => _reactions.containsKey(id);

  Reaction? reaction(String id) => _reactions[id];

  Iterable<Reaction> get reactions => _reactions.values;

  bool addReaction(Reaction reaction) {
    if (_reactions.containsKey(reaction.id)) return false;
    _reactions[reaction.id] = reaction;
    _reactionsTo.putIfAbsent(reaction.target, () => []).add(reaction);
    return true;
  }

  void removeReaction(Reaction reaction) {
    _reactions.remove(reaction.id);
    _reactionsTo[reaction.target]?.remove(reaction);
  }

  /// Those to the message [id] of [author] and to the versions it took the
  /// place of.
  List<Reaction> reactionsTo(String id, String author) => [
    for (final version in versionsOf(id, author)) ...?_reactionsTo[version],
  ];

  /// Takes the reactions to the message [id] of [author], and to the
  /// versions it took the place of, out of memory, and gives them.
  List<Reaction> forgetReactionsTo(String id, String author) {
    final forgotten = <Reaction>[];
    for (final version in versionsOf(id, author)) {
      for (final reaction
          in _reactionsTo.remove(version) ?? const <Reaction>[]) {
        _reactions.remove(reaction.id);
        forgotten.add(reaction);
      }
    }
    return forgotten;
  }
}
