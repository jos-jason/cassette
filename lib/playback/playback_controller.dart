import 'dart:async';

import 'package:flutter/widgets.dart';

import '../data/file_store.dart';
import '../data/library_repository.dart';
import '../data/settings.dart';
import '../domain/models.dart';
import '../platform/native_files.dart';
import 'audio_handler.dart';

/// The book's audio isn't on this device (deleted, or moved for a linked
/// file).
class BookUnavailableException implements Exception {
  BookUnavailableException(this.title);
  final String title;
  @override
  String toString() => '"$title" can\'t be played: its audio file is missing.';
}

/// Connects the player to the library: opens books at their saved
/// position and keeps that position saved.
///
/// Progress is saved every 5 s while playing (as in the Swift app), after
/// pausing or seeking (including from the lock screen or headphones), and
/// when the app goes to the background, so a crash or a killed app loses
/// a few seconds at most.
class PlaybackController {
  PlaybackController({
    required this.handler,
    required this.repo,
    required this.store,
    required this.settings,
    DateTime Function()? now,
    this.saveInterval = const Duration(seconds: 5),
    this.native = const NativeFiles(),
  }) : _now = now ?? DateTime.now {
    _subscriptions.add(handler.playingStream.listen(_onPlayingChanged));
    // Every play/pause/seek/speed change re-broadcasts the playback state;
    // save shortly after, once things settle.
    _subscriptions.add(handler.changes.listen((_) => _scheduleSave()));
    _lifecycle = AppLifecycleListener(onPause: saveNow, onHide: saveNow, onDetach: saveNow);
  }

  final BookPlayer handler;
  final LibraryRepository repo;
  final FileStore store;
  final Settings settings;
  final Duration saveInterval;
  final NativeFiles native;
  final DateTime Function() _now;

  final _current = StreamController<Book?>.broadcast();
  final _subscriptions = <StreamSubscription<Object?>>[];
  late final AppLifecycleListener _lifecycle;
  Timer? _periodic;
  Timer? _debounce;
  Book? _book;
  Duration? _lastSaved;

  /// The book in the player, if any.
  Book? get currentBook => _book;
  Stream<Book?> get currentBookStream => _current.stream;

  /// Opens [book] at its saved position, and starts it unless [play] is
  /// false. Opening the book that's already loaded just resumes it.
  Future<void> open(Book book, {bool play = true}) async {
    if (_book?.id == book.id && handler.currentBookId == book.id) {
      if (play && !handler.playing) await handler.play();
      return;
    }
    await saveNow();

    final files = [for (final f in await repo.getBookFiles(book.id)) await _locate(f)];
    final paths = [for (final f in files) store.audioFile(f)];
    if (files.isEmpty || paths.any((f) => f == null || !f.existsSync())) throw BookUnavailableException(book.title);

    final progress = await repo.getProgress(book.id);
    final total = files.fold(Duration.zero, (sum, f) => sum + f.duration);
    var start = progress?.position ?? Duration.zero;
    // A finished book starts again from the top.
    if (total > Duration.zero && start >= total - const Duration(seconds: 2)) start = Duration.zero;

    final art = await repo.getArt(book.id);
    final cover = art.where((a) => a.kind == ArtKind.cover).followedBy(art.where((a) => a.kind == ArtKind.embedded)).firstOrNull;

    await handler.load(
      PlayableBook(
        id: book.id,
        files: [for (final f in paths) f!],
        fileDurations: [for (final f in files) f.duration],
        title: book.title,
        author: book.author,
        artUri: cover?.localPath == null ? null : store.artFile(cover!.localPath!).uri,
      ),
      startAt: start,
    );
    await handler.setSpeed(settings.playbackSpeed);
    _book = book;
    _lastSaved = start;
    _current.add(book);
    settings.lastBookId = book.id;

    // Playing a book makes it "recent", as in the Swift app.
    final touched = book.copyWith(lastInteracted: _now());
    _book = touched;
    await repo.saveBook(touched);

    if (play) await handler.play();
  }

  /// For a linked file on macOS: gets sandbox access back from its
  /// bookmark, and follows the file if it was moved or renamed (saving
  /// the new path, and a fresh bookmark when the old one went stale).
  Future<BookFile> _locate(BookFile f) async {
    final bookmark = f.bookmark;
    if (f.storageMode != StorageMode.linked || bookmark == null || !native.usesBookmarks) return f;
    try {
      final r = await native.resolveBookmark(bookmark);
      if (r.path != f.localPath || r.refreshed != null) {
        await repo.updateFileLocation(f.id, r.path, bookmark: r.refreshed);
        return f.withLocation(r.path, bookmark: r.refreshed);
      }
    } catch (_) {
      // The file is gone; the existence check below reports it.
    }
    return f;
  }

  /// Reopens the last book, paused, so the mini player is there at launch.
  Future<void> restoreLast() async {
    final id = settings.lastBookId;
    if (id == null) return;
    final book = await repo.getBook(id);
    if (book == null) {
      settings.lastBookId = null;
      return;
    }
    try {
      await open(book, play: false);
    } on BookUnavailableException {
      settings.lastBookId = null;
    }
  }

  Future<void> togglePlay() async {
    if (_book == null) return;
    handler.playing ? await handler.pause() : await handler.play();
  }

  Future<void> skipForward() => handler.fastForward();
  Future<void> skipBackward() => handler.rewind();
  Future<void> seek(Duration position) => handler.seek(position);

  /// Stops and unloads [bookId] if it's the one playing (before removing it).
  Future<void> closeIfCurrent(String bookId) async {
    if (_book?.id != bookId) return;
    _periodic?.cancel();
    _debounce?.cancel();
    await handler.stop();
    _book = null;
    _current.add(null);
    settings.lastBookId = null;
  }

  /// Saves the current position now, if it moved.
  Future<void> saveNow() async {
    final book = _book;
    if (book == null || handler.currentBookId != book.id) return;
    final position = handler.position;
    final last = _lastSaved;
    if (last != null && (position - last).abs() < const Duration(milliseconds: 500)) return;
    _lastSaved = position;
    await repo.saveProgress(Progress(bookId: book.id, position: position, listenedAt: _now()));
  }

  void _onPlayingChanged(bool playing) {
    _periodic?.cancel();
    _periodic = playing ? Timer.periodic(saveInterval, (_) => saveNow()) : null;
    if (!playing) saveNow();
  }

  void _scheduleSave() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 1), saveNow);
  }

  Future<void> dispose() async {
    await saveNow();
    _periodic?.cancel();
    _debounce?.cancel();
    _lifecycle.dispose();
    for (final s in _subscriptions) {
      await s.cancel();
    }
    await _current.close();
  }
}
