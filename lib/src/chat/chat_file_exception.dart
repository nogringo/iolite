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

class ChatFileException implements Exception {
  final ChatFileProblem problem;

  /// What the servers answered, when they did, or the device.
  final String? details;

  const ChatFileException(this.problem, [this.details]);

  @override
  String toString() =>
      'ChatFileException: ${problem.name}${details == null ? '' : ', $details'}';
}
