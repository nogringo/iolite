import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void useOwnTemporaryFiles() {
  final folder = Directory.systemTemp.createTempSync('iolite_tests_');
  IOOverrides.global = _TemporaryFiles(folder);
  tearDownAll(() {
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException {
      // something was still writing there
    }
  });
}

base class _TemporaryFiles extends IOOverrides {
  final Directory folder;

  _TemporaryFiles(this.folder);

  @override
  Directory getSystemTempDirectory() => folder;
}
