import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';

/// What the player needs to know about a book to play it.
class PlayableBook {
  const PlayableBook({
    required this.id,
    required this.file,
    required this.title,
    this.author = '',
    this.artUri,
  });

  final String id;
  final File file;
  final String title;
  final String author;
  final Uri? artUri;
}

/// The one audio player in the app.
///
/// Wraps a just_audio [AudioPlayer] and reports its state to audio_service,
/// which shows it on the lock screen / notification / media overlay and
/// routes hardware media keys, headphone buttons, CarPlay-style remotes and
/// the OS media controls back here:
/// - iOS, macOS: Now Playing + remote commands (audio_service)
/// - Android: MediaSession + foreground service notification (audio_service)
/// - Windows: System Media Transport Controls (audio_service_win)
/// - Linux: MPRIS (audio_service_mpris)
///
/// The fast-moving position is deliberately **not** pushed into the main
/// app state: UI that shows the time listens to [positionStream] directly,
/// so nothing else rebuilds several times a second (lesson from the Swift
/// app's PlaybackClock).
class CassetteAudioHandler extends BaseAudioHandler with SeekHandler {
  CassetteAudioHandler._(this._player, {required this.skipInterval}) {
    _player.playbackEventStream.listen(_broadcastState, onError: _onPlaybackError);
    _player.speedStream.listen((_) => _broadcastState(_player.playbackEvent));
    _player.durationStream.listen((d) {
      final item = mediaItem.value;
      if (item != null && d != null) mediaItem.add(item.copyWith(duration: d));
    });
  }

  /// Sets up the audio session and the platform media controls, then
  /// returns the app's handler. Call once, before `runApp`.
  static Future<CassetteAudioHandler> init({Duration skipInterval = const Duration(seconds: 30)}) {
    // media_kit backs just_audio on Windows and Linux; the others use the
    // platform's own player (AVPlayer / ExoPlayer).
    JustAudioMediaKit.ensureInitialized(linux: true, windows: true);
    return AudioService.init(
      builder: () => CassetteAudioHandler._(AudioPlayer(), skipInterval: skipInterval),
      config: AudioServiceConfig(
        androidNotificationChannelId: 'com.babymechanical.cassette.playback',
        androidNotificationChannelName: 'Playback',
        androidNotificationOngoing: true,
        androidStopForegroundOnPause: true,
        fastForwardInterval: skipInterval,
        rewindInterval: skipInterval,
      ),
    ).then((handler) async {
      await handler._configureSession();
      return handler;
    });
  }

  final AudioPlayer _player;
  Duration skipInterval;
  String? _bookId;

  /// Errors the player raised, for the UI to show.
  final errors = StreamController<String>.broadcast();

  String? get currentBookId => _bookId;
  Stream<Duration> get positionStream => _player.positionStream;
  Duration get position => _player.position;
  Duration? get duration => _player.duration;
  double get speed => _player.speed;
  bool get playing => _player.playing;
  Stream<bool> get playingStream => _player.playingStream;

  /// Loads [book] and moves to [startAt]. Does not start playing.
  Future<Duration?> load(PlayableBook book, {Duration startAt = Duration.zero}) async {
    _bookId = book.id;
    mediaItem.add(MediaItem(
      id: book.id,
      title: book.title,
      artist: book.author.isEmpty ? null : book.author,
      artUri: book.artUri,
    ));
    final duration = await _player.setFilePath(book.file.path, initialPosition: startAt);
    return duration;
  }

  @override
  Future<void> play() async {
    final session = await AudioSession.instance;
    if (await session.setActive(true)) await _player.play();
  }

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> stop() async {
    await _player.stop();
    _bookId = null;
    await super.stop();
  }

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> fastForward() => _skipBy(skipInterval);

  @override
  Future<void> rewind() => _skipBy(-skipInterval);

  // Many headsets and car stereos only send "next"/"previous"; for an
  // audiobook those mean skip forward/back, not change track.
  @override
  Future<void> skipToNext() => fastForward();

  @override
  Future<void> skipToPrevious() => rewind();

  @override
  Future<void> setSpeed(double speed) => _player.setSpeed(speed);

  Future<void> _skipBy(Duration delta) {
    final total = _player.duration ?? Duration.zero;
    var target = _player.position + delta;
    if (target < Duration.zero) target = Duration.zero;
    if (total > Duration.zero && target > total) target = total;
    return _player.seek(target);
  }

  Future<void> _configureSession() async {
    final session = await AudioSession.instance;
    // Spoken audio: other apps' notifications duck us, and we pause (not
    // duck) for interruptions so nothing is missed.
    await session.configure(const AudioSessionConfiguration.speech());

    var resumeAfterInterruption = false;
    session.interruptionEventStream.listen((event) {
      if (event.begin) {
        resumeAfterInterruption = _player.playing;
        if (_player.playing) pause();
      } else if (event.type != AudioInterruptionType.unknown && resumeAfterInterruption) {
        resumeAfterInterruption = false;
        play();
      }
    });
    // Headphones unplugged: pause, like every audiobook app.
    session.becomingNoisyEventStream.listen((_) => pause());
  }

  void _broadcastState(PlaybackEvent event) {
    final playing = _player.playing;
    playbackState.add(playbackState.value.copyWith(
      controls: [
        MediaControl.rewind,
        if (playing) MediaControl.pause else MediaControl.play,
        MediaControl.fastForward,
      ],
      systemActions: const {
        MediaAction.seek,
        MediaAction.seekForward,
        MediaAction.seekBackward,
        MediaAction.fastForward,
        MediaAction.rewind,
        MediaAction.setSpeed,
      },
      androidCompactActionIndices: const [0, 1, 2],
      processingState: switch (_player.processingState) {
        ProcessingState.idle => AudioProcessingState.idle,
        ProcessingState.loading => AudioProcessingState.loading,
        ProcessingState.buffering => AudioProcessingState.buffering,
        ProcessingState.ready => AudioProcessingState.ready,
        ProcessingState.completed => AudioProcessingState.completed,
      },
      playing: playing,
      // The OS extrapolates position from these, so this is only re-sent on
      // real changes (play, pause, seek, speed), not every tick.
      updatePosition: _player.position,
      bufferedPosition: _player.bufferedPosition,
      speed: _player.speed,
    ));
  }

  void _onPlaybackError(Object error, StackTrace stack) {
    errors.add(error.toString());
  }
}
