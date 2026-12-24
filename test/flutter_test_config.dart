import 'dart:async';

import 'temporary_files_io.dart'
    if (dart.library.js_interop) 'temporary_files_web.dart';

/// Gives each test file temporary files of its own: iolite deletes all those it
/// finds at some point, and several test files run at the same time.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  useOwnTemporaryFiles();
  await testMain();
}
