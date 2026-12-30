import 'dart:async';

import 'package:dostr_core/dostr_core.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../services.dart';
import 'copy_button.dart';
import 'l10n.dart';
import 'theme.dart';
import 'window_header.dart';

/// What waits for the user in their signers: the requests of the identity
/// and of the data keys, and the page where a bunker asks for approval. The
/// cards float over [child], which only the setup moves out of their way.
class PendingRequests extends StatefulWidget {
  final Services services;
  final Widget child;

  const PendingRequests({
    super.key,
    required this.services,
    required this.child,
  });

  @override
  State<PendingRequests> createState() => _PendingRequestsState();
}

class _PendingRequestsState extends State<PendingRequests> {
  static const _gap = 8.0;

  /// A signer that approves on its own answers before that, even through slow
  /// relays.
  static const _patience = Duration(seconds: 5);

  /// The user has to approve what the setup asks for.
  static const _setupPatience = Duration(seconds: 1);

  final _room = ValueNotifier(0.0);
  late final StreamSubscription<String> _authUrls;
  String? _authUrl;

  @override
  void initState() {
    super.initState();
    _authUrls = widget.services.bunkerAuthUrls.listen(
      (url) => setState(() => _authUrl = url),
    );
  }

  @override
  void dispose() {
    _authUrls.cancel();
    _room.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _RequestsRoom(
    notifier: _room,
    child: Stack(children: [widget.child, _cards()]),
  );

  Widget _cards() => ValueListenableBuilder(
    valueListenable: widget.services.session,
    builder: (context, session, _) {
      if (session == null) return const SizedBox.shrink();
      return ListenableBuilder(
        listenable: session,
        // under the toolbar: at the bottom it would cover the composer
        builder: (context, _) => Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, headerHeight + _gap, 16, 0),
              child: Align(
                alignment: Alignment.topRight,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 380),
                  child: _HeightReporter(
                    onHeight: (height) =>
                        _room.value = height == 0 ? 0 : height + _gap,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_authUrl != null) _authCard(_authUrl!),
                        _Waiting(
                          signer: session.account,
                          axis: KeyAxis.identity,
                          patience: _patienceOf(session),
                        ),
                        for (final signer
                            in session.dataSigners?.all ??
                                const <NostrSigner>[])
                          _Waiting(
                            signer: signer,
                            axis: KeyAxis.data,
                            patience: _patienceOf(session),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );

  static Duration _patienceOf(Session session) => switch (session.status) {
    SessionStatus.needsDataKey ||
    SessionStatus.needsDataRelays => _setupPatience,
    _ => _patience,
  };

  Widget _authCard(String url) => Card(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(context.l10n.bunkerAsksApproval),
          ),
          SelectableText(url, maxLines: 2),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => setState(() => _authUrl = null),
                child: Text(context.l10n.dismiss),
              ),
              CopyTextButton(text: url, label: context.l10n.copyAddress),
            ],
          ),
        ],
      ),
    ),
  );
}

/// Starts the body of a screen of the setup under the cards of
/// [PendingRequests], which would cover its title. Any other screen stays
/// still.
class BelowRequests extends StatelessWidget {
  final Widget child;

  const BelowRequests({super.key, required this.child});

  @override
  Widget build(BuildContext context) => AnimatedPadding(
    duration: kThemeAnimationDuration,
    curve: Curves.easeOut,
    padding: EdgeInsets.only(top: _RequestsRoom.of(context)),
    child: child,
  );
}

/// The height the cards take under the toolbar.
class _RequestsRoom extends InheritedNotifier<ValueNotifier<double>> {
  const _RequestsRoom({required super.notifier, required super.child});

  static double of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_RequestsRoom>()
          ?.notifier
          ?.value ??
      0;
}

class _HeightReporter extends SingleChildRenderObjectWidget {
  final ValueChanged<double> onHeight;

  const _HeightReporter({required this.onHeight, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHeightReporter(onHeight);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderHeightReporter renderObject,
  ) => renderObject.onHeight = onHeight;
}

class _RenderHeightReporter extends RenderProxyBox {
  ValueChanged<double> onHeight;
  double? _reported;

  _RenderHeightReporter(this.onHeight);

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    if (height == _reported) return;
    _reported = height;
    // nothing may be rebuilt during a layout
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (attached) onHeight(height);
    });
  }
}

class _Waiting extends StatefulWidget {
  final NostrSigner signer;
  final KeyAxis axis;

  /// How long a request waits before the user is told about it.
  final Duration patience;

  _Waiting({required this.signer, required this.axis, required this.patience})
    : super(key: ValueKey((axis, signer)));

  @override
  State<_Waiting> createState() => _WaitingState();
}

class _WaitingState extends State<_Waiting> {
  late final StreamSubscription<List<PendingSignerRequest>> _changes;

  /// By request, what runs until the user is told about it.
  final _timers = <String, Timer>{};

  @override
  void initState() {
    super.initState();
    _follow(widget.signer.pendingRequests);
    _changes = widget.signer.pendingRequestsStream.listen(
      (requests) => setState(() => _follow(requests)),
    );
  }

  @override
  void dispose() {
    _changes.cancel();
    for (final timer in _timers.values) {
      timer.cancel();
    }
    super.dispose();
  }

  void _follow(List<PendingSignerRequest> requests) {
    final ids = {for (final request in requests) request.id};
    _timers.removeWhere((id, timer) {
      if (ids.contains(id)) return false;
      timer.cancel();
      return true;
    });
    for (final id in ids) {
      _timers.putIfAbsent(
        id,
        () => Timer(widget.patience, () => setState(() {})),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final _Waiting(:signer, :axis) = widget;
    final waiting = [
      for (final MapEntry(key: id, value: timer) in _timers.entries)
        if (!timer.isActive) id,
    ];
    if (waiting.isEmpty) return const SizedBox.shrink();
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
        child: Row(
          children: [
            KeyMark(axis),
            const SizedBox(width: 12),
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Text(
                  axis == KeyAxis.identity
                      ? context.l10n.identitySignerWaiting(waiting.length)
                      : context.l10n.dataSignerWaiting(waiting.length),
                ),
              ),
            ),
            TextButton(
              onPressed: () => waiting.forEach(signer.cancelRequest),
              child: Text(context.l10n.cancel),
            ),
          ],
        ),
      ),
    );
  }
}
