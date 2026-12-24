import 'dart:async';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/generated/libmpv/bindings.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// libmpv under video_player, for the platforms it has nothing for.
///
/// video_player_media_kit does the same, but it says nothing of a file that
/// does not open, gives a film to turn the wrong shape, and lets a file name
/// addresses for mpv to fetch, which tells its sender who opened it.
class MpvVideoPlayer extends VideoPlayerPlatform {
  final _films = <int, _Film>{};
  int _lastId = 0;

  /// False when this device has no libmpv.
  static bool register() {
    try {
      MediaKit.ensureInitialized();
    } on Exception {
      return false;
    }
    VideoPlayerPlatform.instance = MpvVideoPlayer();
    return true;
  }

  @override
  Future<void> init() async {
    for (final id in [..._films.keys]) {
      await dispose(id);
    }
  }

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = ++_lastId;
    final film = _films[id] = _Film();
    await film.open(options.dataSource.uri!);
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) =>
      _films[playerId]!.events.stream;

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => Video(
    controller: _films[options.playerId]!.picture,
    controls: NoVideoControls,
    // video_player does it
    pauseUponEnteringBackgroundMode: false,
  );

  @override
  Future<void> play(int playerId) => _films[playerId]!.player.play();

  @override
  Future<void> pause(int playerId) => _films[playerId]!.player.pause();

  @override
  Future<void> seekTo(int playerId, Duration position) =>
      _films[playerId]!.player.seek(position);

  @override
  Future<Duration> getPosition(int playerId) async =>
      _films[playerId]!.player.state.position;

  @override
  Future<void> setLooping(int playerId, bool looping) => _films[playerId]!
      .player
      .setPlaylistMode(looping ? PlaylistMode.single : PlaylistMode.none);

  @override
  Future<void> setVolume(int playerId, double volume) =>
      _films[playerId]!.player.setVolume(volume * 100);

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) =>
      _films[playerId]!.player.setRate(speed);

  @override
  Future<void> dispose(int playerId) async => _films.remove(playerId)?.close();
}

class _Film {
  final player = Player(
    configuration: const PlayerConfiguration(protocolWhitelist: []),
  );
  late final picture = VideoController(player);

  /// Keeps what comes before video_player listens.
  final events = StreamController<VideoEvent>();
  final _subscriptions = <StreamSubscription<Object?>>[];
  final _ended = Completer<void>();
  bool _isReady = false;

  NativePlayer get _mpv => player.platform! as NativePlayer;

  Future<void> open(String uri) async {
    // before the file, or there is only its sound
    picture;
    _subscriptions.addAll([
      player.stream.playing.listen(
        (isPlaying) => _tell(
          VideoEvent(
            eventType: VideoEventType.isPlayingStateUpdate,
            isPlaying: isPlaying,
          ),
        ),
      ),
      player.stream.completed.listen((isCompleted) {
        if (isCompleted) _tell(VideoEvent(eventType: VideoEventType.completed));
      }),
    ]);
    await _mpv.setProperty('cache-on-disk', 'no');
    // the others follow the addresses a file names
    await _mpv.setProperty('demuxer', 'lavf');
    // without a GPU, mpv stops the app on a film to turn: video_player turns it
    await _mpv.setProperty('video-rotate', 'no');
    await _mpv.observeEvent(mpv_event_id.MPV_EVENT_PLAYBACK_RESTART, _onReady);
    await _mpv.observeEvent(mpv_event_id.MPV_EVENT_END_FILE, _onEnd);
    if (Platform.isLinux) {
      _subscriptions.add(player.stream.videoParams.listen(_fit));
    }
    await player.open(Media(uri), play: false);
  }

  /// On Linux, media_kit draws without the GPU (media-kit#1404), in 1920x1080 at
  /// most. It cuts each side on its own, which leaves a tall film small.
  Future<void> _fit(VideoParams params) async {
    final (width, height) = (params.dw ?? 0, params.dh ?? 0);
    if (width == 0 || height == 0) return;
    final scale = min(1920 / width, 1080 / height);
    if (scale >= 1) return;
    // after media_kit, which sets its own size on the same event
    await Future<void>.delayed(Duration.zero);
    if (events.isClosed) return;
    await picture.setSize(
      width: (width * scale).round(),
      height: (height * scale).round(),
    );
  }

  Future<void> _onReady(Pointer<mpv_event> _) async {
    // it also comes after each seek
    if (_isReady) return;
    _isReady = true;
    Future<int> number(String name) async =>
        int.tryParse(await _mpv.getProperty(name)) ?? 0;
    final width = await number('video-params/dw');
    final height = await number('video-params/dh');
    if (width == 0 || height == 0) return _fail('no picture');
    // other angles than quarter turns are rare, and video_player refuses them
    final rotation = await number('current-tracks/video/demux-rotation');
    final turns = rotation % 90 == 0 ? rotation ~/ 90 : 0;
    final seconds = double.tryParse(await _mpv.getProperty('duration')) ?? 0;
    _tell(
      VideoEvent(
        eventType: VideoEventType.initialized,
        size: turns.isOdd
            ? Size(height.toDouble(), width.toDouble())
            : Size(width.toDouble(), height.toDouble()),
        rotationCorrection: turns * 90,
        duration: Duration(microseconds: (seconds * 1000000).round()),
      ),
    );
  }

  Future<void> _onEnd(Pointer<mpv_event> event) async {
    final end = event.ref.data.cast<mpv_event_end_file>().ref;
    if (!_ended.isCompleted) _ended.complete();
    if (end.reason == mpv_end_file_reason.MPV_END_FILE_REASON_ERROR) {
      _fail('mpv error ${end.error}');
    }
  }

  void _tell(VideoEvent event) {
    if (!events.isClosed) events.add(event);
  }

  void _fail(String message) {
    if (events.isClosed) return;
    events.addError(PlatformException(code: 'not_played', message: message));
  }

  Future<void> close() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    unawaited(events.close());
    await player.stop();
    // Windows does not delete a file that is still open
    await _ended.future.timeout(const Duration(seconds: 2), onTimeout: () {});
    await player.dispose();
  }
}
