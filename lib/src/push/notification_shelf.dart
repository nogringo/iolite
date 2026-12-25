import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../../l10n/app_localizations.dart';

/// One message a notification quotes.
typedef QuotedMessage = ({
  String sender,
  String senderKey,
  String text,
  DateTime at,
});

/// What a notification says, whatever shows it.
class NotificationContent {
  /// Tells it from the others: a new one with the same tag replaces it.
  final String tag;
  final String title;
  final String? body;

  /// What a tap gives back.
  final String payload;

  /// About the messages of strangers, which ring once until the user looks.
  final bool isRequest;
  final bool alerts;
  final DateTime? at;

  /// How long it may stay, null for as long as the user leaves it.
  final Duration? lasts;

  /// The name of the identity it is for, null when the device has one.
  final String? identity;

  /// What it quotes, the last one last.
  final List<QuotedMessage> messages;

  /// The name of the group it is about, null between two.
  final String? group;

  const NotificationContent({
    required this.tag,
    required this.title,
    required this.payload,
    required this.alerts,
    this.body,
    this.isRequest = false,
    this.at,
    this.lasts,
    this.identity,
    this.messages = const [],
    this.group,
  });
}

/// What a notification that shows one line says under its title: the last
/// message it quotes, with who wrote it in a group.
String? singleLineOf(NotificationContent content) =>
    switch (content.messages.lastOrNull) {
      final last? when content.group != null => '${last.sender}: ${last.text}',
      final last? => last.text,
      null => content.body,
    };

/// What shows the notifications of this device.
abstract interface class NotificationShelf {
  /// [onTap] gets the payload of the one the user tapped.
  Future<void> open(void Function(String? payload) onTap);

  /// The payload of the one whose tap started the app, null when none did.
  Future<String?> launchPayload();

  Future<void> post(NotificationContent content);

  Future<void> cancel(String tag);

  /// The tags of those still shown, as far as this device tells.
  Future<Set<String>> shown();

  /// Takes away what the system showed for a push before iolite looked at
  /// it, once iolite opened all it brought.
  Future<void> settle();
}

/// Android tells notifications apart by their tags, under one id.
class AndroidShelf implements NotificationShelf {
  final AppLocalizations Function() l10n;

  static const _messages = 'messages';
  static const _requests = 'requests';
  static const _id = 0;

  final _plugin = AndroidFlutterLocalNotificationsPlugin();

  AndroidShelf(this.l10n);

  @override
  Future<void> open(void Function(String? payload) onTap) => _plugin.initialize(
    settings: const AndroidInitializationSettings('ic_notification'),
    onDidReceiveNotificationResponse: (response) => onTap(response.payload),
  );

  @override
  Future<String?> launchPayload() async {
    final launch = await _plugin.getNotificationAppLaunchDetails();
    if (launch == null || !launch.didNotificationLaunchApp) return null;
    return launch.notificationResponse?.payload;
  }

  @override
  Future<void> post(NotificationContent content) {
    final l10n = this.l10n();
    final isRequest = content.isRequest;
    final group = content.group;
    return _plugin.show(
      id: _id,
      title: content.title,
      body: content.body,
      notificationDetails: AndroidNotificationDetails(
        isRequest ? _requests : _messages,
        isRequest ? l10n.messageRequests : l10n.messages,
        tag: content.tag,
        importance: isRequest ? Importance.defaultImportance : Importance.high,
        priority: isRequest ? Priority.defaultPriority : Priority.high,
        category: AndroidNotificationCategory.message,
        visibility: NotificationVisibility.private,
        styleInformation: content.messages.isEmpty
            ? null
            : MessagingStyleInformation(
                Person(name: l10n.you),
                conversationTitle: group,
                groupConversation: group != null,
                messages: [
                  for (final message in content.messages)
                    Message(
                      message.text,
                      message.at,
                      Person(name: message.sender, key: message.senderKey),
                    ),
                ],
              ),
        silent: !content.alerts,
        onlyAlertOnce: isRequest,
        when: content.at?.millisecondsSinceEpoch,
        timeoutAfter: content.lasts?.inMilliseconds,
        subText: content.identity,
      ),
      payload: content.payload,
    );
  }

  @override
  Future<void> cancel(String tag) => _plugin.cancel(id: _id, tag: tag);

  @override
  Future<Set<String>> shown() async => {
    for (final notification in await _plugin.getActiveNotifications())
      ?notification.tag,
  };

  @override
  Future<void> settle() async {}
}

/// macOS, Linux and Windows, which tell notifications apart by their ids
/// alone, and which iolite reaches only while it runs.
class DesktopShelf implements NotificationShelf {
  final AppLocalizations Function() l10n;

  final _plugin = FlutterLocalNotificationsPlugin();
  final _ids = <String, int>{};
  final _random = Random();

  DesktopShelf(this.l10n);

  static bool get isSupported =>
      !kIsWeb &&
      switch (defaultTargetPlatform) {
        TargetPlatform.macOS ||
        TargetPlatform.linux ||
        TargetPlatform.windows => true,
        _ => false,
      };

  @override
  Future<void> open(void Function(String? payload) onTap) async {
    await _plugin.initialize(
      settings: InitializationSettings(
        // asked once there is an identity to notify for
        macOS: const DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        ),
        linux: LinuxInitializationSettings(
          defaultActionName: l10n().openNotification,
        ),
        windows: const WindowsInitializationSettings(
          appName: 'iolite',
          appUserModelId: 'Nogringo.Iolite',
          guid: '6f0cf1c0-49a8-4b0e-9d43-5b0d61a3a2e4',
          // what cancels one, outside of an MSIX package
          groupName: 'iolite',
        ),
      ),
      onDidReceiveNotificationResponse: (response) => onTap(response.payload),
    );
  }

  /// Asks the user to let iolite show notifications, where the system asks.
  Future<void> askToNotify() async {
    await _plugin
        .resolvePlatformSpecificImplementation<
          MacOSFlutterLocalNotificationsPlugin
        >()
        ?.requestPermissions(alert: true, sound: true);
  }

  @override
  Future<String?> launchPayload() async {
    // the plugin throws there
    if (defaultTargetPlatform == TargetPlatform.linux) return null;
    final launch = await _plugin.getNotificationAppLaunchDetails();
    if (launch == null || !launch.didNotificationLaunchApp) return null;
    return launch.notificationResponse?.payload;
  }

  @override
  Future<void> post(NotificationContent content) {
    final id = _ids[content.tag] ??= _random.nextInt(1 << 31);
    return _plugin.show(
      id: id,
      title: content.title,
      body: singleLineOf(content),
      notificationDetails: NotificationDetails(
        macOS: DarwinNotificationDetails(
          presentSound: content.alerts,
          subtitle: content.identity,
          threadIdentifier: content.tag,
        ),
        linux: LinuxNotificationDetails(
          category: LinuxNotificationCategory.imReceived,
          suppressSound: !content.alerts,
        ),
        windows: WindowsNotificationDetails(
          audio: content.alerts ? null : WindowsNotificationAudio.silent(),
        ),
      ),
      payload: content.payload,
    );
  }

  @override
  Future<void> cancel(String tag) async {
    final id = _ids.remove(tag);
    if (id != null) await _plugin.cancel(id: id);
  }

  @override
  Future<Set<String>> shown() async => {..._ids.keys};

  @override
  Future<void> settle() async {}
}
