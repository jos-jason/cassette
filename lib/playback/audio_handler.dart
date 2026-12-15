import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';

import 'book_timeline.dart';

/// What the player needs to know about a book to play it.
class PlayableBook {
  PlayableBook({
    required this.id,
    this.files = const [],
    this.streams,
    List<Duration>? fileDurations,
    required this.title,
    this.author = '',
    this.artUri,
  }) : fileDurations = fileDurations ?? List.filled(streams?.length ?? files.length, Duration.zero);

  /// A single-file book.
  PlayableBook.single({required String id, required File file, required String title, String author = '', Uri? artUri})
      : this(id: id, files: [file], title: title, author: author, artUri: artUri);

  final String id;

  /// In play order; played back to back without a gap.
  final List<File> files;

  /// Instead of [files]: addresses to stream from (a book on an
  /// Audiobookshelf server), in play order.
  final List<Uri>? streams;

  /// Each file's length (from import), so positions can be given for the
  /// whole book before the player has opened every file.
  final List<Duration> fileDurations;
  final String title;
  final String author;
  final Uri? artUri;
}

/// What [PlaybackController] needs from the player. The audio handler
/// implements it; tests use a fake.
abstract interface class BookPlayer {
  String? get currentBookId;
  bool get playing;
  Stream<bool> get playingStream;

  /// Fires on every play, pause, seek and speed change.
  Stream<Object?> get changes;
  Duration get position;
  Future<Duration?> load(PlayableBook book, {Duration startAt});
  /// Returns once playing has started, not when it ends.
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> fastForward();
  Future<void> rewind();
  Future<void> setSpeed(double speed);

  /// How far the skip buttons (and headphone next/previous) jump.
  set skipInterval(Duration interval);

  double get speed;

  /// Shows [chapter] under the book title on the lock screen and in the
  /// notification (null: the author, for books without chapters).
  void showChapter(String? chapter);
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
class CassetteAudioHandler extends BaseAudioHandler with SeekHandler implements BookPlayer {
  CassetteAudioHandler._(this._player, {required this.skipInterval}) {
    _player.playbackEventStream.listen(_broadcastState, onError: _onPlaybackError);
    _player.speedStream.listen((_) => _broadcastState(_player.playbackEvent));
    // Follows the player into the next file when one ends and the next
    // begins. Seeks set the file themselves (see [seek]): the player's
    // own index reports can arrive late and stale after a seek into
    // another file, so only an auto-advance is trusted.
    _player.positionDiscontinuityStream.listen((d) {
      if (d.reason == PositionDiscontinuityReason.autoAdvance && d.event.currentIndex != null) {
        _index = d.event.currentIndex!;
        _announcePosition();
      }
    });
    _player.durationStream.listen((d) {
      final item = mediaItem.value;
      final total = duration;
      if (item != null && total != null && item.duration != total) mediaItem.add(item.copyWith(duration: total));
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
  @override
  Duration skipInterval;
  String? _bookId;
  BookTimeline _timeline = BookTimeline(const []);

  /// The file playing. Kept here rather than read from the player because
  /// the player's index lags a seek into another file, sometimes by a
  /// stale report after the seek has finished, and positions would then
  /// be measured from the wrong file.
  int _index = 0;

  /// Errors the player raised, for the UI to show.
  final errors = StreamController<String>.broadcast();

  @override
  String? get currentBookId => _bookId;
  String _author = '';
  String? _chapter;

  @override
  Stream<Object?> get changes => playbackState;

  /// Position in the whole book (across files), updated a few times a
  /// second while playing, and after every seek or move to the next file.
  ///
  /// just_audio's own stream reports the position within the current
  /// file and drops repeats, so a jump from 0:00 of one file to 0:00 of
  /// another would never be reported. It's only listened to while
  /// something (the UI) listens here, so background playback doesn't
  /// wake up for it.
  Stream<Duration> get positionStream => _positions.stream.distinct();
  late final StreamController<Duration> _positions = StreamController<Duration>.broadcast(
    onListen: () {
      _positionSub = _player.positionStream.listen((p) => _positions.add(_inBook(p)));
      _positions.add(position);
    },
    onCancel: () {
      _positionSub?.cancel();
      _positionSub = null;
    },
  );
  StreamSubscription<Duration>? _positionSub;

  void _announcePosition() {
    if (_positions.hasListener) _positions.add(position);
  }
  @override
  Duration get position => _inBook(_player.position);

  /// The whole book's length: the files' lengths from import when known,
  /// else what the player reports.
  Duration? get duration => _timeline.total > Duration.zero ? _timeline.total : _player.duration;
  Stream<ProcessingState> get processingStateStream => _player.processingStateStream;
  @override
  double get speed => _player.speed;
  @override
  bool get playing => _player.playing;
  @override
  Stream<bool> get playingStream => _player.playingStream;

  @override
  void showChapter(String? chapter) {
    final item = mediaItem.value;
    if (item == null || chapter == _chapter) return;
    _chapter = chapter;
    // Title stays the book; the line under it is the chapter. The author
    // moves to the album field (CarPlay, some Android versions show it).
    mediaItem.add(item.copyWith(
      artist: chapter ?? (_author.isEmpty ? null : _author),
      album: _author.isEmpty ? null : _author,
    ));
  }

  Duration _inBook(Duration filePosition) => _timeline.toBook(_index, filePosition);

  /// Loads [book] and moves to [startAt] (a position in the whole book).
  /// Does not start playing. Returns the book's length.
  @override
  Future<Duration?> load(PlayableBook book, {Duration startAt = Duration.zero}) async {
    _bookId = book.id;
    _author = book.author;
    _chapter = null;
    _timeline = BookTimeline(book.fileDurations);
    final (index, offset) = _timeline.toFile(startAt);
    _index = index;
    mediaItem.add(MediaItem(
      id: book.id,
      title: book.title,
      artist: book.author.isEmpty ? null : book.author,
      artUri: book.artUri,
      duration: _timeline.total > Duration.zero ? _timeline.total : null,
    ));
    await _player.setAudioSources(
      [
        if (book.streams case final streams?)
          for (final u in streams) AudioSource.uri(u)
        else
          for (final f in book.files) AudioSource.file(f.path),
      ],
      initialIndex: index,
      initialPosition: offset,
    );
    _announcePosition();
    return duration;
  }

  @override
  Future<void> play() async {
    final session = await AudioSession.instance;
    if (!await session.setActive(true)) return;
    // Not awaited: the player's play() finishes only when playback next
    // stops, and callers wait for it to have started.
    unawaited(_player.play().catchError(_onPlaybackError));
  }

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> stop() async {
    await _player.stop();
    _bookId = null;
    await super.stop();
  }

  /// Seeks to [position] in the whole book.
  @override
  Future<void> seek(Duration position) async {
    final (index, offset) = _timeline.toFile(position);
    if (_timeline.fileCount <= 1) {
      await _player.seek(offset);
    } else {
      _index = index;
      await _player.seek(offset, index: index);
    }
    _announcePosition();
  }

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
    final total = duration ?? Duration.zero;
    var target = position + delta;
    if (target < Duration.zero) target = Duration.zero;
    if (total > Duration.zero && target > total) target = total;
    return seek(target);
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
      updatePosition: position,
      bufferedPosition: _player.bufferedPosition,
      speed: _player.speed,
    ));
  }

  void _onPlaybackError(Object error, StackTrace stack) {
    errors.add(error.toString());
  }
}
