import 'package:dostr_core/dostr_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../chat/chat_service.dart';
import '../config.dart';
import '../push/apple_push.dart';
import '../push/push_subscriptions.dart';
import 'l10n.dart';

const _distributors = 'https://unifiedpush.org/users/distributors/';

/// Turns on and off the notifications of the identity of [chat] on this
/// device. With [turnsOn], it starts at once.
Future<void> showNotificationsDialog(
  BuildContext context,
  ChatService chat,
  PushSubscriptions push, {
  bool turnsOn = false,
}) => showDialog<void>(
  context: context,
  builder: (_) =>
      _NotificationsDialog(chat: chat, push: push, turnsOn: turnsOn),
);

class _NotificationsDialog extends StatefulWidget {
  final ChatService chat;
  final PushSubscriptions push;
  final bool turnsOn;

  const _NotificationsDialog({
    required this.chat,
    required this.push,
    required this.turnsOn,
  });

  @override
  State<_NotificationsDialog> createState() => _NotificationsDialogState();
}

class _NotificationsDialogState extends State<_NotificationsDialog> {
  PushException? _failure;
  var _isWorking = false;

  /// Whether iolite would listen to the message relays by itself, null until
  /// it is known.
  bool? _wouldConnect;

  PushSubscriptions get _push => widget.push;
  String get _me => widget.chat.me;

  @override
  void initState() {
    super.initState();
    if (widget.turnsOn) {
      _turnOn();
    } else if (_push.isOn(_me)) {
      _checkAllowed();
    }
    _push.wouldConnect().then((wouldConnect) {
      if (mounted) setState(() => _wouldConnect = wouldConnect);
    });
  }

  Future<void> _checkAllowed() async {
    if (await _push.device.mayNotify() || !mounted) return;
    setState(() => _failure = const PushException(PushProblem.notAllowed));
  }

  Future<void> _do(Future<void> Function() action) async {
    setState(() {
      _isWorking = true;
      _failure = null;
    });
    PushException? problem;
    try {
      await action();
    } on PushException catch (e) {
      problem = e;
    } on SignerRequestException catch (e) {
      problem = PushException(PushProblem.notSigned, '$e');
    }
    if (!mounted) return;
    setState(() {
      _isWorking = false;
      _failure = problem;
    });
  }

  Future<void> _turnOn() => _do(() => _push.turnOn(widget.chat.identity));

  Future<void> _turnOff() => _do(() async {
    await _push.turnOff(_me);
    await _push.decline(_me);
  });

  Future<void> _addRelay() => _do(() async {
    await widget.chat.publishDmRelays([
      ...widget.chat.identityRelays,
      inboxRelay,
    ]);
    await _push.turnOn(widget.chat.identity);
  });

  /// What to solve, null once what was late came.
  PushException? get _problem =>
      _push.isOn(_me) && _failure?.problem != PushProblem.notAllowed
      ? null
      : _failure;

  /// Whether the relay of iolite would do what the others cannot.
  bool get _hasRelayToAdd => inboxRelay != '';

  bool get _inBrowser => _push.device.isBrowser;

  bool get _onApple => _push.device is ApplePush;

  String _textOf(AppLocalizations l10n, PushException problem) =>
      switch (problem.problem) {
        PushProblem.notAllowed =>
          _inBrowser
              ? l10n.pushNotAllowedBrowser
              : _onApple
              ? l10n.pushNotAllowedApple
              : l10n.pushNotAllowed,
        PushProblem.noDistributor => l10n.pushNoDistributor,
        PushProblem.distributorFailed =>
          _inBrowser
              ? l10n.pushDistributorFailedBrowser
              : _onApple
              ? l10n.pushDistributorFailedApple
              : l10n.pushDistributorFailed,
        PushProblem.serverFailed => l10n.pushServerFailed(problem.detail),
        PushProblem.nothingCame =>
          _inBrowser
              ? l10n.pushNothingCameBrowser
              : _onApple
              ? l10n.pushNothingCameApple
              : l10n.pushNothingCame,
        PushProblem.noRelay =>
          _hasRelayToAdd
              ? l10n.pushNoRelayButOne(Uri.parse(inboxRelay).host)
              : l10n.pushNoRelay,
        PushProblem.relaysSilent => l10n.pushRelaysSilent,
        PushProblem.relaysRefused => l10n.pushRelaysRefused(problem.detail),
        PushProblem.notSigned => l10n.signerDidNotAnswer(problem.detail),
      };

  List<Widget> _content(AppLocalizations l10n) {
    if (_isWorking || _push.isSettling(_me)) {
      return [
        Center(
          child: CircularProgressIndicator(
            semanticsLabel: l10n.notificationsTurningOn,
          ),
        ),
      ];
    }
    if (_problem case final problem?) {
      return [
        Text(_textOf(l10n, problem)),
        if (problem.problem == PushProblem.notAllowed && !_inBrowser)
          _help(l10n.openSettings, _push.device.openSettings)
        else if (problem.problem == PushProblem.noDistributor)
          _seeDistributors(l10n),
      ];
    }
    if (_push.isConnected(_me)) {
      return [
        Text(l10n.notificationsOnConnected),
        _help(l10n.openSettings, _push.device.openSettings),
        const SizedBox(height: 24),
        Text(l10n.connectionCostOn),
        _seeDistributors(l10n),
      ];
    }
    if (_push.isOn(_me)) return [Text(l10n.notificationsOn)];
    if (_wouldConnect == null) return const [];
    if (_wouldConnect! && !_push.isWanted(_me)) {
      return [
        Text(l10n.notificationsOffConnected),
        const SizedBox(height: 12),
        Text(l10n.connectionCostOff),
        _seeDistributors(l10n),
      ];
    }
    final server = Uri.parse(_push.server.url).host;
    return [
      Text(
        _push.isWanted(_me)
            ? l10n.notificationsBroken
            : _inBrowser
            ? l10n.notificationsOffBrowser
            : _onApple
            ? l10n.notificationsOffApple
            : l10n.notificationsOff,
      ),
      const SizedBox(height: 12),
      Text(
        _inBrowser
            ? l10n.notificationsPrivacyBrowser(server)
            : _onApple
            ? l10n.notificationsPrivacyApple(server)
            : l10n.notificationsPrivacy(server),
      ),
    ];
  }

  Widget _seeDistributors(AppLocalizations l10n) => _help(
    l10n.seeDistributors,
    () => launchUrl(
      Uri.parse(_distributors),
      mode: LaunchMode.externalApplication,
    ),
  );

  Widget _help(String label, VoidCallback onPressed) => Padding(
    padding: const EdgeInsets.only(top: 16),
    child: OutlinedButton(onPressed: onPressed, child: Text(label)),
  );

  List<Widget> _actions(AppLocalizations l10n) {
    if (_isWorking || _push.isSettling(_me)) return const [];
    final problem = _problem?.problem;
    final isOn = _push.isOn(_me);
    return [
      if (_push.isWanted(_me))
        TextButton(onPressed: _turnOff, child: Text(l10n.turnOff)),
      if (problem == PushProblem.noRelay && _hasRelayToAdd)
        FilledButton(
          onPressed: _addRelay,
          child: Text(l10n.addThisRelay(Uri.parse(inboxRelay).host)),
        )
      else if (problem != PushProblem.noRelay && (problem != null || !isOn))
        FilledButton(
          onPressed: _turnOn,
          child: Text(
            problem != null || _push.isWanted(_me)
                ? l10n.tryAgain
                : l10n.turnOn,
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _push,
    builder: (context, _) {
      final l10n = context.l10n;
      return AlertDialog(
        title: Text(l10n.notifications),
        scrollable: true,
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: _content(l10n),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.close),
          ),
          ..._actions(l10n),
        ],
      );
    },
  );
}
