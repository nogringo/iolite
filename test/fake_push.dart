import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iolite/src/push/background_run.dart';
import 'package:iolite/src/push/push_device.dart';
import 'package:iolite/src/push/push_server.dart';

/// A phone with a distributor.
class FakeDevice implements PushDevice {
  String? installed = 'ntfy';
  var isAllowed = true;

  /// Says nothing when asked for an endpoint.
  var isSilent = false;
  String? refusal;

  /// The key each instance asked an endpoint for.
  final instances = <String, String>{};
  var registrations = 0;

  /// The distributor counts once it gave an endpoint.
  var _hasAnswered = false;
  late void Function(PushDeviceEvent event) _onEvent;

  @override
  var isBrowser = false;

  var ringsForCalls = false;

  @override
  bool ringsFor(String pubkey) => ringsForCalls;

  /// Gives Apple device tokens, whose callback comes in the answer of the server.
  var isApple = false;

  /// The keys an Apple device gives with its token, none before iolite had them.
  ({String p256dh, String auth})? appleKeys;

  void say(PushDeviceEvent event) => _onEvent(event);

  void push(String instance, Object? json) =>
      say(PushReceived(instance, utf8.encode(jsonEncode(json))));

  static PushEndpoint endpointOf(String instance, [String change = '']) =>
      WebPushEndpoint(
        url: 'https://ntfy.example/$instance$change',
        p256dh: 'p',
        auth: 'a',
      );

  @override
  Future<void> listen(void Function(PushDeviceEvent event) onEvent) async =>
      _onEvent = onEvent;

  @override
  Future<bool> hasDistributor() async => installed != null;

  @override
  Future<bool> pickDistributor() async => installed != null;

  @override
  Future<String?> distributor() async => _hasAnswered ? installed : null;

  @override
  Future<void> register(String instance, {required String vapid}) async {
    registrations++;
    instances[instance] = vapid;
    if (isSilent) return;
    Future.delayed(const Duration(milliseconds: 10), () {
      if (refusal case final refusal?) {
        return say(EndpointRefused(instance, refusal));
      }
      _hasAnswered = true;
      say(
        EndpointGiven(
          instance,
          isApple
              ? ApnsEndpoint(
                  token: instance,
                  topic: 'app',
                  sandbox: false,
                  p256dh: appleKeys?.p256dh,
                  auth: appleKeys?.auth,
                )
              : endpointOf(instance),
        ),
      );
    });
  }

  @override
  Future<void> unregister(String instance) async {
    instances.remove(instance);
    if (instances.isEmpty) _hasAnswered = false;
  }

  @override
  Future<bool> mayNotify({bool asks = false}) async => isAllowed;

  @override
  Future<void> openSettings() async {}
}

/// A push server that reaches [device].
class FakePushServer {
  static const url = 'https://iolite.example/push';

  final FakeDevice device;
  var vapid = 'vapid';
  var isDown = false;

  /// Sends no callback.
  var isMute = false;
  final callbacks = <String>{};

  /// What the devices asked, the last one last.
  final asked = <Map<Object?, Object?>>[];

  /// Runs before a device gets its answer.
  void Function()? onAsked;
  var _given = 0;

  FakePushServer(this.device);

  late final server = PushServer(url, client: MockClient(_answer));

  Future<http.Response> _answer(http.Request request) async {
    if (isDown) throw http.ClientException('no route');
    if (request.url.path.endsWith('/v1/info')) {
      return http.Response(jsonEncode({'vapid': vapid}), 200);
    }
    if (request.url.path.endsWith('/v1/subscriptions')) {
      final body = jsonDecode(request.body) as Map;
      asked.add(body);
      onAsked?.call();
      final callback = '$url/n/${_given++}';
      callbacks.add(callback);
      if (body.containsKey('apns')) {
        return http.Response(jsonEncode({'callback': callback}), 200);
      }
      final endpoint = body['endpoint'] as String;
      final instance = Uri.parse(endpoint).pathSegments.last.split('~').first;
      if (!isMute) {
        Future.microtask(() => device.push(instance, {'callback': callback}));
      }
      return http.Response('', 202);
    }
    final callback = request.url.replace(query: '').toString();
    return callbacks.contains(callback.replaceAll('?', ''))
        ? http.Response(request.url.queryParameters['challenge']!, 200)
        : http.Response('', 404);
  }
}

/// An Android that lets iolite run once closed.
class FakeBackground implements BackgroundRun {
  var isKept = false;

  @override
  Future<void> keep() async => isKept = true;

  @override
  Future<void> stop() async => isKept = false;

  @override
  Future<void> whileAwake(Future<void> Function() action) => action();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
