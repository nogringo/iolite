/// The device did not read or write a file: it has no room left, or the file is
/// gone.
class LocalFileException implements Exception {
  final String details;

  const LocalFileException(this.details);

  @override
  String toString() => details;
}

/// More came than the most a file was to hold.
class FileOverLimitException implements Exception {
  const FileOverLimitException();
}
