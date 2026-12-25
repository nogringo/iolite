import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:tray_manager/tray_manager.dart' as tray;
import 'package:window_manager/window_manager.dart';

/// What the tray menu says, in the language of the app.
typedef TrayLabels = ({String open, String startAtLogin, String quit});

/// Linux and Windows: closing the window leaves iolite in the tray, where it
/// keeps its relay connections and notifies what comes.
class DesktopTray {
  /// Given by the entry that starts iolite at login: the runners then leave
  /// the window in the tray.
  static const _hidden = '--hidden';

  /// What a second launch says to the iolite that runs.
  static const _show = 'show';

  final Window _window;
  final tray.TrayIcon _icon;
  final LaunchAtLogin? _launch;
  late final tray.MenuItem _open, _atLogin, _quit;
  var _isQuitting = false;

  DesktopTray._(this._window, this._icon, this._launch) {
    _open = _item(tray.MenuItemType.normal, showWindow);
    _atLogin = _item(tray.MenuItemType.checkbox, _toggleAtLogin);
    _quit = _item(tray.MenuItemType.normal, _quitApp);
    final menu = tray.Menu.create()!
      ..addItem(_open)
      ..addItem(_atLogin)
      ..addSeparator()
      ..addItem(_quit);
    _atLogin.state = _launch?.isEnabled ?? false
        ? tray.MenuItemState.checked
        : tray.MenuItemState.unchecked;
    _atLogin.isEnabled = _launch != null;
    _icon
      ..icon = tray.ImageAsset.fromAsset('assets/tray/iolite.png')
      ..setTooltip('iolite')
      ..setContextMenu(menu)
      ..setContextMenuTrigger(tray.ContextMenuTrigger.rightClicked)
      ..addListener((event) {
        // Linux leaves the clicks to the panel, which opens the menu
        if (event is tray.TrayIconClickedEvent) showWindow();
      })
      ..setVisible(true);
    _window.addListener((event) {
      if (event is! WindowCloseRequestedEvent || _isQuitting) return;
      event.request.cancel();
      _window.hide();
    });
  }

  /// Null where iolite has no tray. Ends this process when iolite already
  /// runs, after showing its window.
  static Future<DesktopTray?> start(List<String> args) async {
    if (!Platform.isLinux && !Platform.isWindows) return null;
    final address = File(
      p.join((await getApplicationSupportDirectory()).path, 'instance'),
    );
    if (await _wakeRunning(address)) exit(0);
    await _listen(address);
    final window = WindowManager.instance.getCurrent();
    final icon = tray.TrayIcon.create();
    if (window == null || icon == null) return null;
    final launch = LaunchAtLogin.createWithIdAndDisplayName(
      'com.nogringo.iolite',
      'iolite',
    )?..setProgram(_program, [_hidden]);
    return _running = DesktopTray._(window, icon, launch);
  }

  static DesktopTray? _running;

  /// An AppImage runs from a folder that is gone once it quits.
  static String get _program =>
      Platform.environment['APPIMAGE'] ?? Platform.resolvedExecutable;

  /// Whether an iolite that runs answered at the port [address] names.
  static Future<bool> _wakeRunning(File address) async {
    try {
      final port = int.parse(await address.readAsString());
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: const Duration(seconds: 1),
      );
      socket.writeln(_show);
      final answer = await utf8.decoder
          .bind(socket)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 2));
      socket.destroy();
      return answer == 'iolite';
    } catch (_) {
      // none runs, or it left a stale port behind
      return false;
    }
  }

  static Future<void> _listen(File address) async {
    try {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      await address.writeAsString('${server.port}', flush: true);
      server.listen((socket) async {
        try {
          final line = await utf8.decoder
              .bind(socket)
              .transform(const LineSplitter())
              .first
              .timeout(const Duration(seconds: 2));
          if (line == _show) {
            _running?.showWindow();
            socket.writeln('iolite');
          }
          await socket.close();
        } catch (_) {
          socket.destroy();
        }
      });
    } on Exception {
      // a second launch starts a second iolite
    }
  }

  tray.MenuItem _item(tray.MenuItemType type, void Function() onClick) =>
      tray.MenuItem.createWithLabelAndType('', type)!..addListener((event) {
        if (event is tray.MenuItemClickedEvent) onClick();
      });

  set labels(TrayLabels labels) {
    _open.label = labels.open;
    _atLogin.label = labels.startAtLogin;
    _quit.label = labels.quit;
  }

  void showWindow() {
    _window
      ..show()
      ..focus();
    if (_window.isMinimized) _window.restore();
  }

  void _toggleAtLogin() {
    final launch = _launch;
    if (launch == null) return;
    final isOn = launch.isEnabled ? !launch.disable() : launch.enable();
    _atLogin.state = isOn
        ? tray.MenuItemState.checked
        : tray.MenuItemState.unchecked;
  }

  void _quitApp() {
    _isQuitting = true;
    _icon.dispose();
    if (!_window.close()) exit(0);
  }
}
