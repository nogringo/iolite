import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import 'l10n.dart';
import 'media_types.dart';
import 'playable_media.dart';

/// A sound one plays where it is. What [load] gives is only asked for once
/// the user presses play.
class AudioPlayerBar extends StatefulWidget {
  final String mimeType;

  /// Null when the sound could not be opened, which the caller explains.
  final Future<Uint8List?> Function() load;
  final Color foreground;

  /// What stands in the place of the position before it plays.
  final Widget description;

  const AudioPlayerBar({
    super.key,
    required this.mimeType,
    required this.load,
    required this.foreground,
    required this.description,
  });

  @override
  State<AudioPlayerBar> createState() => _AudioPlayerBarState();
}

class _AudioPlayerBarState extends State<AudioPlayerBar>
    with AutomaticKeepAliveClientMixin {
  /// The last one asked to play, since two at once are noise.
  static _AudioPlayerBarState? _playing;

  AudioPlayer? _player;
  PlayableMedia? _media;
  final _subscriptions = <StreamSubscription<Object?>>[];
  final _position = ValueNotifier(Duration.zero);
  Duration _duration = Duration.zero;
  bool _isPlaying = false;
  bool _opening = false;
  bool _failed = false;

  /// It goes on when the list scrolls past it.
  @override
  bool get wantKeepAlive => _isPlaying;

  @override
  void dispose() {
    if (identical(_playing, this)) _playing = null;
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _position.dispose();
    _release();
    super.dispose();
  }

  Future<void> _release() async {
    final (player, media) = (_player, _media);
    _player = null;
    _media = null;
    await player?.dispose();
    await media?.dispose();
  }

  void _setPlaying(bool isPlaying) {
    if (!mounted || isPlaying == _isPlaying) return;
    setState(() => _isPlaying = isPlaying);
    updateKeepAlive();
  }

  Future<void> _toggle() async {
    if (_opening) return;
    if (_isPlaying) return _player?.pause();
    final other = _playing;
    if (!identical(other, this)) await other?._player?.pause();
    _playing = this;
    setState(() => _failed = false);
    try {
      if (_player case final player?) {
        await player.resume();
      } else {
        await _open();
      }
    } on Exception {
      await _release();
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _open() async {
    setState(() => _opening = true);
    final bytes = await widget.load();
    if (bytes == null || !mounted || !identical(_playing, this)) return;
    final media = _media = await PlayableMedia.of(bytes, widget.mimeType);
    final player = _player = AudioPlayer();
    // left the screen meanwhile
    if (!mounted) return _release();
    _subscriptions.addAll([
      player.onDurationChanged.listen((duration) {
        if (mounted) setState(() => _duration = duration);
      }),
      player.onPositionChanged.listen((position) => _position.value = position),
      player.onPlayerComplete.listen((_) => _position.value = Duration.zero),
      player.onPlayerStateChanged.listen(
        (state) => _setPlaying(state == PlayerState.playing),
      ),
    ]);
    // the default one forgets the sound once it was heard
    await player.setReleaseMode(ReleaseMode.stop);
    await player.play(media.audio);
    if (!identical(_playing, this)) await player.pause();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l10n = context.l10n;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: _isPlaying ? l10n.pause : l10n.play,
          color: widget.foreground,
          onPressed: _toggle,
          icon: _opening
              ? SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: widget.foreground,
                    semanticsLabel: l10n.loading,
                  ),
                )
              : Icon(_isPlaying ? Icons.pause : Icons.play_arrow, size: 28),
        ),
        const SizedBox(width: 4),
        Flexible(
          child: _failed
              ? Text(
                  l10n.mediaNotPlayed,
                  style: TextStyle(color: widget.foreground, fontSize: 13),
                )
              : _player == null || _duration == Duration.zero
              ? widget.description
              : ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 260),
                  child: ValueListenableBuilder(
                    valueListenable: _position,
                    builder: (context, position, _) => PlaybackPosition(
                      position: position,
                      duration: _duration,
                      foreground: widget.foreground,
                      onSeek: (position) {
                        _position.value = position;
                        _player?.seek(position);
                      },
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

/// How far a sound or a film is, which the user drags to go elsewhere.
class PlaybackPosition extends StatelessWidget {
  final Duration position, duration;
  final Color foreground;
  final void Function(Duration position) onSeek;

  const PlaybackPosition({
    super.key,
    required this.position,
    required this.duration,
    required this.foreground,
    required this.onSeek,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final length = duration.inMilliseconds;
    String at(Duration position) =>
        l10n.playPosition(formatDuration(position), formatDuration(duration));
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: SliderTheme(
            data: SliderThemeData(
              trackHeight: 3,
              activeTrackColor: foreground,
              inactiveTrackColor: foreground.withValues(alpha: 0.3),
              thumbColor: foreground,
              overlayColor: foreground.withValues(alpha: 0.12),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            ),
            child: Slider(
              max: length.toDouble(),
              value: position.inMilliseconds.clamp(0, length).toDouble(),
              semanticFormatterCallback: (value) =>
                  at(Duration(milliseconds: value.round())),
              onChanged: (value) =>
                  onSeek(Duration(milliseconds: value.round())),
            ),
          ),
        ),
        ExcludeSemantics(
          child: Text(
            '${formatDuration(position)} / ${formatDuration(duration)}',
            style: TextStyle(
              color: foreground,
              fontSize: 12,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

/// A film on the whole screen. It starts by itself, since the user asked for
/// it.
class VideoViewer extends StatefulWidget {
  final Uint8List bytes;
  final String mimeType;
  final VoidCallback onSave;

  const VideoViewer({
    super.key,
    required this.bytes,
    required this.mimeType,
    required this.onSave,
  });

  @override
  State<VideoViewer> createState() => _VideoViewerState();
}

class _VideoViewerState extends State<VideoViewer> {
  PlayableMedia? _media;
  VideoPlayerController? _controller;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _open();
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  Future<void> _release() async {
    final (controller, media) = (_controller, _media);
    _controller = null;
    _media = null;
    await controller?.dispose();
    await media?.dispose();
  }

  Future<void> _open() async {
    try {
      final media = _media = await PlayableMedia.of(
        widget.bytes,
        widget.mimeType,
      );
      if (!mounted) {
        await _release();
        return;
      }
      final controller = _controller = media.video();
      await controller.initialize();
      if (!mounted) return;
      setState(() {});
      await controller.play();
    } on Exception {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _toggle() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (controller.value.isPlaying) {
      await controller.pause();
      return;
    }
    if (controller.value.isCompleted) await controller.seekTo(Duration.zero);
    await controller.play();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final controller = _controller;
    final isOpen = controller != null && controller.value.isInitialized;
    final style = IconButton.styleFrom(
      backgroundColor: Colors.black54,
      foregroundColor: Colors.white,
    );
    return Dialog.fullscreen(
      backgroundColor: Colors.black,
      child: Stack(
        children: [
          Positioned.fill(
            child: Center(
              child: _failed || (isOpen && controller.value.hasError)
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          l10n.mediaNotPlayed,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white),
                        ),
                      ),
                    )
                  : !isOpen
                  ? CircularProgressIndicator(
                      color: Colors.white,
                      semanticsLabel: l10n.loading,
                    )
                  : GestureDetector(
                      excludeFromSemantics: true,
                      onTap: _toggle,
                      child: AspectRatio(
                        aspectRatio: controller.value.aspectRatio,
                        child: VideoPlayer(controller),
                      ),
                    ),
            ),
          ),
          if (isOpen)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: ColoredBox(
                color: Colors.black54,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 4, 16, 4),
                    child: ValueListenableBuilder(
                      valueListenable: controller,
                      builder: (context, value, _) => Row(
                        children: [
                          IconButton(
                            autofocus: true,
                            color: Colors.white,
                            tooltip: value.isPlaying ? l10n.pause : l10n.play,
                            onPressed: _toggle,
                            icon: Icon(
                              value.isPlaying ? Icons.pause : Icons.play_arrow,
                            ),
                          ),
                          Expanded(
                            child: PlaybackPosition(
                              position: value.position,
                              duration: value.duration,
                              foreground: Colors.white,
                              onSeek: controller.seekTo,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          Positioned(
            top: 8,
            right: 8,
            child: SafeArea(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    style: style,
                    tooltip: l10n.save,
                    icon: const Icon(Icons.download_outlined),
                    onPressed: widget.onSave,
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    style: style,
                    tooltip: l10n.close,
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
