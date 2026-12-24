import 'file_transfer.dart';
import 'models.dart';

/// A file the user sends that no server has yet, encrypted already.
class PendingFile {
  final String id;
  final Set<String> others;

  /// What the message will say of the file, but for where it is.
  final ChatFile file;

  /// The tag that names the message it answers.
  final List<String>? replyTag;
  final int createdAt;

  /// The private key made to upload it, the same at each try.
  final String fileKey;

  /// Why it will not be tried again on its own: what the servers or the
  /// signer answered. Null while it waits for a server to answer.
  Object? refusal;

  /// Not null while it is on its way to the servers.
  FileTransfer? transfer;

  PendingFile({
    required this.id,
    required this.others,
    required this.file,
    required this.createdAt,
    required this.fileKey,
    this.replyTag,
    this.transfer,
  });

  Map<String, Object?> toMap() => {
    'id': id,
    'others': others.toList(),
    'tags': file.toTags(),
    'replyTag': replyTag,
    'createdAt': createdAt,
    'fileKey': fileKey,
  };

  /// One kept before files had a key of their own gets one.
  factory PendingFile.fromMap(
    Map<String, Object?> map, {
    required String Function() newKey,
  }) => PendingFile(
    id: map['id']! as String,
    others: (map['others']! as List).cast<String>().toSet(),
    file: ChatFile.fromTags([
      for (final tag in map['tags']! as List) (tag as List).cast<String>(),
    ])!,
    replyTag: (map['replyTag'] as List?)?.cast<String>(),
    createdAt: map['createdAt']! as int,
    fileKey: map['fileKey'] as String? ?? newKey(),
  );
}
