import 'dart:async';
import 'dart:io';

import 'package:android_file_picker/android_file_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;

/// Takes the place of the file picker of Android.
class FakePicker extends FilePickerAndroid {
  /// The paths of the files picked.
  List<String> answer = [];

  /// What it could not hand over while Android had no activity for iolite.
  LostFilePickerResult? lost;

  /// While there is one, the picker stays open.
  Completer<void>? open;

  FileType? asked;

  static List<PlatformFile> files(List<String> paths) => [
    for (final path in paths)
      AndroidPlatformFile(
        name: p.basename(path),
        uri: Uri.file(path),
        bytesLength: File(path).lengthSync(),
      ),
  ];

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const FilePickerAndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => (await pickFiles(type: type)).firstOrNull;

  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const FilePickerAndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    asked = type;
    await open?.future;
    return files(answer);
  }

  @override
  Future<LostFilePickerResult?> retrieveLostData() async {
    final result = lost;
    lost = null;
    return result;
  }

  @override
  Future<void> clearTemporaryFiles() async {}
}
