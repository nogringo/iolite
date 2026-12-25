import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'chat/chat_service.dart';
import 'storage/local_file.dart';
import 'ui/given_file.dart';

/// What another app last shared with iolite, kept until the user says which
/// conversation it is for. Shares.kt and Shares.swift take it from the system.
class Shares extends ValueNotifier<GivenFiles?> {
  Shares() : super(null);

  static const _channel = MethodChannel('iolite/shares');

  /// How the share extension of iOS opens iolite.
  static const _scheme = 'com.nogringo.iolite:';

  /// Listens where iolite is in the share menu.
  void listen() {
    if (kIsWeb) return;
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        break;
      case TargetPlatform.iOS:
        // next to the other app on an iPad, iolite is in front already
        AppLinks().stringLinkStream
            .where((link) => link.startsWith(_scheme))
            .listen((_) => look(), onError: (_) {});
      default:
        return;
    }
    AppLifecycleListener(onResume: look);
    unawaited(look());
  }

  /// Takes what the system holds for iolite, in place of what waited.
  @visibleForTesting
  Future<void> look() async {
    final Map<String, Object?>? shared;
    try {
      shared = await _channel.invokeMapMethod<String, Object?>('take');
    } on PlatformException {
      // the other app made it wrong
      return;
    }
    if (shared == null) return;
    final folder = shared['folder'] as String?;
    final given = GivenFiles(
      [
        for (final file in shared['files']! as List)
          _fileOf((file as Map).cast<String, String>()),
      ],
      text: shared['text']! as String,
      discard: folder == null
          ? null
          : () => _channel.invokeMethod('discard', folder),
    );
    if (given.isEmpty) return given.discard();
    unawaited(value?.discard());
    value = given;
  }

  GivenFiles? take() {
    final given = value;
    value = null;
    return given;
  }

  static GivenFile _fileOf(Map<String, String> file) => GivenFile(
    file['name']!,
    () => switch (file) {
      {'uri': final uri} => _copyOf(uri),
      {'path': final path} => LocalFile.take(path),
      _ => throw PlatformException(code: 'unread'),
    },
  );

  static Future<LocalFile> _copyOf(String uri) async {
    try {
      return await LocalFile.filled(
        (path) => _channel.invokeMethod('copy', {
          'uri': uri,
          'path': path,
          'maxBytes': kMaxFileBytes,
        }),
      );
    } on PlatformException catch (e) {
      if (e.code != 'over limit') rethrow;
      throw const ChatFileException(ChatFileProblem.tooLarge);
    }
  }
}
