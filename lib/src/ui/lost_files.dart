import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../storage/asked_files.dart';
import 'camera_photos.dart';
import 'file_widgets.dart';
import 'given_file.dart';

/// Whether the system may end iolite while one of its screens asks the user for
/// files, see [lostFiles].
bool get mayLoseFiles =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// What the user picked or took while Android ended iolite, or only its
/// activity: [pickFiles], [pickImage] and [takePhoto] do not answer then. Empty
/// when there is nothing, or once [isAnswered] says that they did answer.
Future<GivenFiles> lostFiles({bool Function()? isAnswered}) async {
  // a photo comes a moment after iolite is back in front
  for (var tries = 0; tries < 10 && !(isAnswered?.call() ?? false); tries++) {
    // Android may start iolite again under the picker, a sheet for images
    if (!_isInFront) {
      await _untilInFront();
      tries = -1;
      continue;
    }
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

bool get _isInFront => switch (WidgetsBinding.instance.lifecycleState) {
  null || AppLifecycleState.resumed => true,
  _ => false,
};

Future<void> _untilInFront() {
  final isBack = Completer<void>();
  late final AppLifecycleListener listener;
  listener = AppLifecycleListener(
    onResume: () {
      listener.dispose();
      isBack.complete();
    },
  );
  return isBack.future;
}

/// Drops what nobody looked for, which [lostFiles] would otherwise give to the
/// next who asks.
Future<void> _forgetLostFiles() async {
  await (await lostPhoto())?.discard();
  await (await lostPickedFiles())?.discard();
}

/// Asks the user for files on a screen of the system. Android may end the
/// activity of iolite meanwhile: whoever asks then looks for them with [lost]
/// each time iolite is back in front.
class FilesRequest {
  final AskedFiles _asked;

  FilesRequest(this._asked);

  /// The one whose screen of the system is open.
  static FilesRequest? _open;

  static bool get isAnyOpen => _open != null;

  bool get _isOpen => identical(_open, this);

  /// What the user gives with [source], for [purpose].
  Future<GivenFiles> ask(
    Future<GivenFiles> Function() source, {
    required FilesPurpose purpose,
  }) async {
    _open = this;
    try {
      if (mayLoseFiles) {
        await _forgetLostFiles();
        await _asked.put(purpose);
      }
      return await source();
    } finally {
      await _close();
    }
  }

  /// What the user gave while [ask] could not answer. Empty when there is
  /// nothing.
  Future<GivenFiles> lost() async {
    const nothing = GivenFiles([]);
    if (!mayLoseFiles || !_isOpen) return nothing;
    final lost = await lostFiles(isAnswered: () => !_isOpen);
    // iolite is also in front between the permission and the camera
    if (!_isOpen || lost.files.isEmpty) return nothing;
    await _close();
    return lost;
  }

  Future<void> _close() async {
    if (!_isOpen) return;
    _open = null;
    if (mayLoseFiles) await _asked.put(null);
  }
}
