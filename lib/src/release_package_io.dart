import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:path/path.dart' as p;

/// How the name of the package that updates this iolite ends in a release,
/// null when no package does. See .github/workflows/release.yml.
String? get releasePackage => switch (Abi.current()) {
  Abi.androidArm64 => '-android-arm64.apk',
  Abi.androidArm || Abi.androidX64 => '-android.apk',
  Abi.macosArm64 || Abi.macosX64 => '-macos.dmg',
  Abi.windowsX64 =>
    _isBesideUninstaller ? '-windows-x64-setup.exe' : '-windows-x64.zip',
  Abi.linuxX64 =>
    Platform.environment.containsKey('APPIMAGE')
        ? '-linux-x64.AppImage'
        : Platform.resolvedExecutable.startsWith('/opt/iolite/')
        ? '-linux-x64.deb'
        : '-linux-x64.tar.gz',
  _ => null,
};

/// What the Windows installer leaves beside iolite.
bool get _isBesideUninstaller =>
    File(p.join(p.dirname(Platform.resolvedExecutable), 'unins000.exe'))
        .existsSync();
