import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:unifiedpush_android/unifiedpush_android.dart';
import 'package:unifiedpush_platform_interface/data/failed_reason.dart';

/// Where a push server writes to reach this device, and the keys it encrypts
/// to (RFC 8291).
typedef PushEndpoint = ({String url, String p256dh, String auth});

/// What the system says of [instance], one subscription of this device.
sealed class PushDeviceEvent {
  final String instance;
  const PushDeviceEvent(this.instance);
}

final class EndpointGiven extends PushDeviceEvent {
  final PushEndpoint endpoint;
  const EndpointGiven(super.instance, this.endpoint);
}

final class EndpointRefused extends PushDeviceEvent {
  final String reason;
  const EndpointRefused(super.instance, this.reason);
}

/// The app that delivers the pushes ended the subscription, or was removed.
final class EndpointGone extends PushDeviceEvent {
  const EndpointGone(super.instance);
}

final class PushReceived extends PushDeviceEvent {
  final Uint8List content;
  const PushReceived(super.instance, this.content);
}

/// How the pushes reach this device.
abstract interface class PushDevice {
  /// Whether a browser delivers them: it asks the user only right after a
  /// tap, and has no settings an app can open.
  bool get isBrowser;

  /// Also gives what came while nothing listened.
  Future<void> listen(void Function(PushDeviceEvent event) onEvent);

  /// Settles on the app that delivers the pushes, which the user picks when
  /// there are several. False when there is none.
  Future<bool> pickDistributor();

  /// The app that delivers the pushes, null when it is gone.
  Future<String?> distributor();

  /// Asks for an endpoint, which comes as an event. Asking again gives the
  /// same one.
  Future<void> register(String instance, {required String vapid});

  Future<void> unregister(String instance);

  /// Whether the user lets the app show notifications. With [asks], the system
  /// asks them when it can.
  Future<bool> mayNotify({bool asks = false});

  Future<void> openSettings();
}

/// Android, through the distributor the user installed (UnifiedPush).
class UnifiedPushDevice implements PushDevice {
  final _push = UnifiedPushAndroid();
  final _notifications = AndroidFlutterLocalNotificationsPlugin();

  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  bool get isBrowser => false;

  @override
  Future<void> listen(void Function(PushDeviceEvent event) onEvent) =>
      _push.initializeCallback(
        onNewEndpoint: (endpoint, instance) {
          final keys = endpoint.pubKeySet;
          if (keys == null) {
            return onEvent(EndpointRefused(instance, 'no Web Push keys'));
          }
          onEvent(
            EndpointGiven(instance, (
              url: endpoint.url,
              p256dh: keys.pubKey,
              auth: keys.auth,
            )),
          );
        },
        onRegistrationFailed: (reason, instance) => onEvent(
          EndpointRefused(instance, switch (reason) {
            FailedReason.network => 'no network',
            FailedReason.actionRequired => 'it needs you to open it',
            FailedReason.vapidRequired => 'it needs a VAPID key',
            FailedReason.internalError => 'it failed',
          }),
        ),
        onUnregistered: (instance) => onEvent(EndpointGone(instance)),
        onMessage: (message, instance) {
          if (!message.decrypted) return;
          onEvent(PushReceived(instance, message.content));
        },
      );

  @override
  Future<bool> pickDistributor() => _push.tryUseCurrentOrDefaultDistributor();

  @override
  Future<String?> distributor() => _push.getDistributor();

  @override
  Future<void> register(String instance, {required String vapid}) =>
      _push.register(instance, const [], null, vapid);

  @override
  Future<void> unregister(String instance) => _push.unregister(instance);

  @override
  Future<bool> mayNotify({bool asks = false}) async =>
      await _notifications.areNotificationsEnabled() == true ||
      asks && await _notifications.requestNotificationsPermission() == true;

  @override
  Future<void> openSettings() => _notifications.openAppNotificationSettings();
}
