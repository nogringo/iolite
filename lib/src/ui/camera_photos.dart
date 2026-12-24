import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' show extension;

import '../storage/local_file.dart';
import 'given_file.dart';

/// Whether the system may end iolite while the camera is open, see [lostPhoto].
bool get mayLosePhotos =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// Has the user take a photo. Empty when they take none.
Future<GivenFiles> takePhoto() async => _given(
  await ImagePicker().pickImage(
    source: ImageSource.camera,
    requestFullMetadata: false,
  ),
);

/// The photo the user took while Android ended iolite, or only its activity:
/// [takePhoto] does not answer then. Empty when there is none, or once
/// [isAnswered] says that it did answer.
Future<GivenFiles> lostPhoto({bool Function()? isAnswered}) async {
  // the photo comes a moment after iolite is back in front
  for (var i = 0; i < 10 && !(isAnswered?.call() ?? false); i++) {
    try {
      final lost = await ImagePicker().retrieveLostData();
      if (!lost.isEmpty) return _given(lost.files?.firstOrNull);
    } on PlatformException {
      // the plugin has no activity yet
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }
  return const GivenFiles([]);
}

GivenFiles _given(XFile? photo) {
  if (photo == null) return const GivenFiles([]);
  var isTaken = false;
  Future<LocalFile> take() {
    isTaken = true;
    return LocalFile.take(photo.path);
  }

  return GivenFiles(
    // its own name is a long random one
    [GivenFile('photo${extension(photo.path)}', take)],
    discard: () async {
      if (!isTaken) await (await take()).discard();
    },
  );
}
