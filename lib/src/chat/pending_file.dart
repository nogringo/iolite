import 'models.dart';

/// A file the user sent that no server has yet, encrypted already.
class PendingFile {
  final String id;
  final Set<String> others;

  /// What the message will say of the file, but for where it is.
  final ChatFile file;

  /// The tag that names the message it answers.
  final List<String>? replyTag;
  final int createdAt;

  /// Why it will not be tried again on its own: what the servers or the
  /// signer answered. Null while it waits for a server to answer.
  Object? refusal;

  PendingFile({
    required this.id,
    required this.others,
    required this.file,
    required this.createdAt,
    this.replyTag,
  });

  Map<String, Object?> toMap() => {
    'id': id,
    'others': others.toList(),
    'tags': file.toTags(),
    'replyTag': replyTag,
    'createdAt': createdAt,
  };

  factory PendingFile.fromMap(Map<String, Object?> map) => PendingFile(
    id: map['id']! as String,
    others: (map['others']! as List).cast<String>().toSet(),
    file: ChatFile.fromTags([
      for (final tag in map['tags']! as List) (tag as List).cast<String>(),
    ])!,
    replyTag: (map['replyTag'] as List?)?.cast<String>(),
    createdAt: map['createdAt']! as int,
  );
}
