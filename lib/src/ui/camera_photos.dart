import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' show extension;

import '../storage/local_file.dart';
import 'given_file.dart';

/// Has the user take a photo. Empty when they take none.
Future<GivenFiles> takePhoto() async => _given(
  await ImagePicker().pickImage(
    source: ImageSource.camera,
    requestFullMetadata: false,
  ),
);

/// The photo [takePhoto] could not give, once. Null when there is none.
Future<GivenFiles?> lostPhoto() async {
  final lost = await ImagePicker().retrieveLostData();
  return lost.isEmpty ? null : _given(lost.files?.firstOrNull);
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
