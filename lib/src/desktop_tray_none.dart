/// What the tray menu says, in the language of the app.
typedef TrayLabels = ({String open, String startAtLogin, String quit});

/// Only Linux and Windows have one.
abstract class DesktopTray {
  static Future<DesktopTray?> start(List<String> args) async => null;

  set labels(TrayLabels labels);

  void showWindow();
}
