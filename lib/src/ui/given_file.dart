import '../chat/chat_service.dart';
import '../storage/local_file.dart';

/// A file the user picked, pasted, dropped or took, which iolite did not copy
/// yet.
class GivenFile {
  final String name;

  /// Makes a temporary file of it. Throws a [ChatFileException] for a file over
  /// [kMaxFileBytes], before it is copied when its size is known.
  final Future<LocalFile> Function() copy;

  const GivenFile(this.name, this.copy);
}

/// What the user gave at once, in order.
class GivenFiles {
  final List<GivenFile> files;

  /// What goes to the message field with them.
  final String text;
  final Future<void> Function()? _discard;

  const GivenFiles(this.files, {this.text = '', this._discard});

  bool get isEmpty => files.isEmpty && text.isEmpty;

  /// Deletes what the system or a plugin wrote to give them, once iolite is done
  /// with them.
  Future<void> discard() async => _discard?.call();
}
