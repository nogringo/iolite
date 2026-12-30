import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:material_ui/material_ui.dart';

import '../calls/calls.dart';
import '../named_profiles.dart';
import '../profiles.dart';
import 'l10n.dart';
import 'profile_widgets.dart';
import 'window_header.dart';

/// Shows the call going on over [child], or in a bar above it once the user
/// went back to their messages. It has no Navigator above it, so no tooltip
/// nor dialog.
class CallLayer extends StatefulWidget {
  final Calls calls;
  final Profiles profiles;

  /// Whether the device keeps several identities: a call says for which one.
  final bool Function() hasSeveralIdentities;
  final void Function(Call call, {required bool withCamera}) onAnswer;

  /// Whether the user may leave the call for their messages.
  final Future<bool> Function() mayLeave;

  /// Whether the sound may go to the ear, and the camera turn around.
  final bool isPhone;
  final Widget child;

  const CallLayer({
    super.key,
    required this.calls,
    required this.profiles,
    required this.hasSeveralIdentities,
    required this.onAnswer,
    required this.mayLeave,
    required this.isPhone,
    required this.child,
  });

  @override
  State<CallLayer> createState() => _CallLayerState();
}

class _CallLayerState extends State<CallLayer> {
  /// The call the user left for their messages.
  String? _left;

  Future<void> _leave(Call call) async {
    if (await widget.mayLeave() && mounted) setState(() => _left = call.id);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.calls,
    builder: (context, _) {
      final call = widget.calls.current;
      final isBar = call != null && call.id == _left;
      final isFull = call != null && !isBar;
      final profiles = call == null
          ? widget.profiles
          : NamedProfiles(widget.profiles, call.nameGivenTo);
      return Stack(
        children: [
          Column(
            // the bar is on top, and painted last: a page hides from screen
            // readers what comes before it
            verticalDirection: VerticalDirection.up,
            children: [
              Expanded(
                child: MediaQuery.removePadding(
                  context: context,
                  removeTop: isBar,
                  child: WindowButtons(
                    width: isBar ? 0 : WindowButtons.widthOf(context),
                    child: ExcludeFocus(
                      excluding: isFull,
                      child: ExcludeSemantics(
                        excluding: isFull,
                        child: widget.child,
                      ),
                    ),
                  ),
                ),
              ),
              if (isBar)
                _CallBar(
                  calls: widget.calls,
                  call: call,
                  profiles: profiles,
                  onOpen: () => setState(() => _left = null),
                ),
            ],
          ),
          if (isFull)
            Positioned.fill(
              child: _CallScreen(
                calls: widget.calls,
                call: call,
                profiles: profiles,
                forIdentity: widget.hasSeveralIdentities(),
                isPhone: widget.isPhone,
                onAnswer: widget.onAnswer,
                onLeave: () => _leave(call),
              ),
            ),
        ],
      );
    },
  );
}

class _CallScreen extends StatelessWidget {
  final Calls calls;
  final Call call;
  final Profiles profiles;
  final bool forIdentity;
  final bool isPhone;
  final void Function(Call call, {required bool withCamera}) onAnswer;
  final VoidCallback onLeave;

  const _CallScreen({
    required this.calls,
    required this.call,
    required this.profiles,
    required this.forIdentity,
    required this.isPhone,
    required this.onAnswer,
    required this.onLeave,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final remote = call.remoteView;
    final local = call.localView;
    final isOverPicture = remote != null && call.connectedAt != null;
    // over a picture, whatever its colors
    final scheme = isOverPicture
        ? ColorScheme.fromSeed(
            seedColor: theme.colorScheme.primary,
            brightness: Brightness.dark,
          )
        : theme.colorScheme;
    final texts = theme.textTheme.apply(
      bodyColor: scheme.onSurface,
      displayColor: scheme.onSurface,
    );
    final who = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: isOverPicture
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: [
        if (!isOverPicture) ...[
          Avatar(profiles: profiles, pubkey: call.peer, radius: 56),
          const SizedBox(height: 24),
        ],
        Semantics(
          header: true,
          child: ProfileName(
            profiles: profiles,
            pubkey: call.peer,
            style: isOverPicture ? texts.titleMedium : texts.headlineMedium,
          ),
        ),
        if (!isOverPicture) const SizedBox(height: 8),
        _CallStatus(call: call, style: texts.bodyLarge),
        if (forIdentity && call.phase == CallPhase.ringing) ...[
          const SizedBox(height: 4),
          ProfileName(
            profiles: profiles,
            pubkey: call.me,
            style: texts.bodyMedium,
            sentence: l10n.callFor,
          ),
        ],
        if (call.cameraRefused && !call.isOver) ...[
          const SizedBox(height: 12),
          Text(
            l10n.cameraRefused,
            style: texts.bodyMedium,
            textAlign: isOverPicture ? TextAlign.start : TextAlign.center,
          ),
        ],
      ],
    );
    final isDark = scheme.brightness == Brightness.dark;
    return AnnotatedRegion(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        // the one of the bar for iOS, of its icons for Android
        statusBarBrightness: scheme.brightness,
        statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      ),
      child: Theme(
        data: theme.copyWith(colorScheme: scheme, textTheme: texts),
        child: Material(
          color: isOverPicture ? Colors.black : scheme.surface,
          child: Stack(
            children: [
              // in the tree as soon as there is one, for the browsers
              if (remote != null)
                Positioned.fill(
                  child: Offstage(offstage: !isOverPicture, child: remote),
                ),
              if (isOverPicture) ...const [
                _Veil(alignment: Alignment.topCenter),
                _Veil(alignment: Alignment.bottomCenter),
              ],
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: max(
                                0,
                                WindowButtons.widthOf(context) - 16,
                              ),
                            ),
                            if (!call.isOver && call.phase != CallPhase.ringing)
                              IconButton(
                                onPressed: onLeave,
                                icon: Icon(
                                  Icons.keyboard_arrow_down,
                                  color: scheme.onSurface,
                                  semanticLabel: l10n.shrinkCall,
                                ),
                              ),
                            if (isOverPicture) ...[
                              const SizedBox(width: 8),
                              Expanded(child: who),
                              // the picture of the user
                              if (local != null) const SizedBox(width: 124),
                            ],
                          ],
                        ),
                      ),
                      Expanded(
                        child: isOverPicture
                            ? const SizedBox.shrink()
                            : Center(
                                child: SingleChildScrollView(
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 420,
                                    ),
                                    child: who,
                                  ),
                                ),
                              ),
                      ),
                      const SizedBox(height: 16),
                      _actions(context),
                    ],
                  ),
                ),
              ),
              if (local != null && !call.isOver)
                Positioned(
                  right: 16,
                  top: 16,
                  child: SafeArea(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: SizedBox(width: 108, height: 144, child: local),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _actions(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final List<Widget> actions;
    if (call.isOver) {
      actions = [
        _CallAction(
          icon: Icons.close,
          label: l10n.close,
          onPressed: () => calls.dismiss(call),
        ),
      ];
    } else if (call.phase == CallPhase.ringing) {
      actions = [
        _CallAction(
          icon: Icons.call_end,
          label: l10n.declineCall,
          background: scheme.error,
          foreground: scheme.onError,
          onPressed: () => unawaited(calls.hangUp(call)),
        ),
        if (call.isVideo)
          _CallAction(
            icon: Icons.videocam_off_outlined,
            label: l10n.answerWithoutCamera,
            onPressed: () => onAnswer(call, withCamera: false),
          ),
        _CallAction(
          icon: call.isVideo ? Icons.videocam : Icons.call,
          label: l10n.answerCall,
          background: scheme.primary,
          foreground: scheme.onPrimary,
          onPressed: () => onAnswer(call, withCamera: true),
        ),
      ];
    } else {
      final isConnected = call.connectedAt != null;
      actions = [
        _CallAction(
          icon: call.microphoneOn ? Icons.mic : Icons.mic_off,
          label: l10n.microphone,
          isOn: call.microphoneOn,
          onPressed: () => calls.setMicrophone(call, !call.microphoneOn),
        ),
        _CallAction(
          icon: call.cameraOn ? Icons.videocam : Icons.videocam_off,
          label: l10n.camera,
          isOn: call.cameraOn,
          onPressed: isConnected
              ? () => unawaited(calls.setCamera(call, !call.cameraOn))
              : null,
        ),
        if (isPhone && call.cameraOn)
          _CallAction(
            icon: Icons.cameraswitch_outlined,
            label: l10n.turnCamera,
            onPressed: () => unawaited(calls.switchCamera(call)),
          ),
        if (isPhone)
          _CallAction(
            icon: call.speakerOn ? Icons.volume_up : Icons.volume_off,
            label: l10n.speaker,
            isOn: call.speakerOn,
            onPressed: () => unawaited(calls.setSpeaker(call, !call.speakerOn)),
          ),
        _CallAction(
          icon: Icons.call_end,
          label: l10n.hangUp,
          background: scheme.error,
          foreground: scheme.onError,
          onPressed: () => unawaited(calls.hangUp(call)),
        ),
      ];
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [for (final action in actions) Expanded(child: action)],
      ),
    );
  }
}

/// Keeps what is written over a picture readable.
class _Veil extends StatelessWidget {
  final Alignment alignment;

  const _Veil({required this.alignment});

  @override
  Widget build(BuildContext context) => Align(
    alignment: alignment,
    child: IgnorePointer(
      child: Container(
        height: 180,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: alignment,
            end: -alignment,
            colors: const [Colors.black54, Colors.transparent],
          ),
        ),
      ),
    ),
  );
}

/// A round button above what it does. With [isOn], it turns something on and
/// off.
class _CallAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool? isOn;
  final Color? background;
  final Color? foreground;
  final VoidCallback? onPressed;

  const _CallAction({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.isOn,
    this.background,
    this.foreground,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isOff = isOn == false;
    final isEnabled = onPressed != null;
    final background =
        this.background ??
        (isOff ? scheme.surfaceContainerHighest : scheme.secondaryContainer);
    final foreground =
        this.foreground ??
        (isOff ? scheme.onSurfaceVariant : scheme.onSecondaryContainer);
    return Semantics(
      button: true,
      enabled: isEnabled,
      toggled: isOn,
      label: label,
      excludeSemantics: true,
      onTap: onPressed,
      child: Opacity(
        opacity: isEnabled ? 1 : 0.4,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          // the label too
          onTap: onPressed,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Material(
                color: background,
                shape: const CircleBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: onPressed,
                  child: SizedBox.square(
                    dimension: 56,
                    child: Icon(icon, color: foreground),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                label,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: scheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Where the call is, or for how long it goes on.
class _CallStatus extends StatefulWidget {
  final Call call;
  final TextStyle? style;

  const _CallStatus({required this.call, this.style});

  @override
  State<_CallStatus> createState() => _CallStatusState();
}

class _CallStatusState extends State<_CallStatus> {
  late final Timer _ticks;

  @override
  void initState() {
    super.initState();
    _ticks = Timer.periodic(const Duration(seconds: 1), (_) {
      if (widget.call.phase == CallPhase.connected) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticks.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final call = widget.call;
    final isCounting = call.phase == CallPhase.connected && !call.isInterrupted;
    return Semantics(
      // a clock read out each second would cover the voices
      liveRegion: !isCounting,
      child: Text(
        isCounting
            ? _clockOf(DateTime.now().difference(call.connectedAt!))
            : statusOf(context.l10n, call),
        style: widget.style?.copyWith(
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
        textAlign: TextAlign.center,
      ),
    );
  }

  static String _clockOf(Duration time) {
    String two(int number) => number.toString().padLeft(2, '0');
    final minutes = time.inMinutes.remainder(60);
    final seconds = two(time.inSeconds.remainder(60));
    return time.inHours == 0
        ? '$minutes:$seconds'
        : '${time.inHours}:${two(minutes)}:$seconds';
  }
}

/// What [call] waits for, or how it ended.
String statusOf(AppLocalizations l10n, Call call) => switch (call.phase) {
  CallPhase.ringing => call.isVideo ? l10n.videoCall : l10n.voiceCall,
  CallPhase.offering => l10n.calling,
  CallPhase.connecting => l10n.callConnecting,
  CallPhase.connected => l10n.callReconnecting,
  CallPhase.ended => switch (call.end!) {
    CallEnd.hungUp => l10n.callEnded,
    CallEnd.missed => l10n.missedCall,
    CallEnd.declined => l10n.callDeclined,
    CallEnd.busy => l10n.callBusy,
    CallEnd.noAnswer => l10n.callNoAnswer,
    CallEnd.answeredElsewhere => l10n.callAnsweredElsewhere,
    CallEnd.declinedElsewhere => l10n.callDeclinedElsewhere,
    CallEnd.unreachable => l10n.callUnreachable,
    CallEnd.takesNoCalls => l10n.callsNotTaken,
    CallEnd.answerRefused => l10n.callAnswerRefused,
    CallEnd.noWayBack => l10n.callWithoutWayBack,
    CallEnd.notDelivered => l10n.callNotDelivered,
    CallEnd.noMicrophone => l10n.microphoneRefused,
    CallEnd.exposed => l10n.callExposed,
    CallEnd.noRelay => l10n.callWithoutRelay,
    CallEnd.lost when call.connectedAt == null =>
      call.isOnVpn ? l10n.callNotThroughVpn : l10n.callNotConnected,
    CallEnd.lost => l10n.callLost,
  },
};

/// The call, while the user reads their messages.
class _CallBar extends StatelessWidget {
  final Calls calls;
  final Call call;
  final Profiles profiles;
  final VoidCallback onOpen;

  const _CallBar({
    required this.calls,
    required this.call,
    required this.profiles,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final style = theme.textTheme.bodyMedium?.copyWith(
      color: scheme.onPrimaryContainer,
    );
    return Material(
      color: scheme.primaryContainer,
      child: SafeArea(
        bottom: false,
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                button: true,
                hint: l10n.openCall,
                child: InkWell(
                  onTap: onOpen,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      16 + WindowButtons.widthOf(context),
                      8,
                      8,
                      8,
                    ),
                    child: Row(
                      children: [
                        Avatar(
                          profiles: profiles,
                          pubkey: call.peer,
                          radius: 14,
                        ),
                        const SizedBox(width: 12),
                        Flexible(
                          child: ProfileName(
                            profiles: profiles,
                            pubkey: call.peer,
                            style: style?.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Flexible(
                          child: _CallStatus(call: call, style: style),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (!call.isOver)
              IconButton(
                onPressed: () => unawaited(calls.hangUp(call)),
                icon: Icon(
                  Icons.call_end,
                  color: scheme.error,
                  semanticLabel: l10n.hangUp,
                ),
              ),
            const SizedBox(width: 8),
          ],
        ),
      ),
    );
  }
}
