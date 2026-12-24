import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'camera_photos.dart';
import 'file_widgets.dart';
import 'given_file.dart';

/// Whether the system may end iolite while one of its screens asks the user for
/// files, see [lostFiles].
bool get mayLoseFiles =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// What the user picked or took while Android ended iolite, or only its
/// activity: [pickFiles] and [takePhoto] do not answer then. Empty when there is
/// nothing, or once [isAnswered] says that they did answer.
Future<GivenFiles> lostFiles({bool Function()? isAnswered}) async {
  // a photo comes a moment after iolite is back in front
  for (var i = 0; i < 10 && !(isAnswered?.call() ?? false); i++) {
    try {
      final lost = await lostPhoto() ?? await lostPickedFiles();
      if (lost != null) return lost;
    } on PlatformException {
      // the plugin has no activity yet
    } on MissingPluginException {
      // it has none anymore
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }
  return const GivenFiles([]);
}

/// Drops what nobody asked for, such as a picture picked for the profile, which
/// [lostFiles] would otherwise give to the next conversation.
Future<void> forgetLostFiles() async {
  await (await lostPhoto())?.discard();
  await (await lostPickedFiles())?.discard();
}
