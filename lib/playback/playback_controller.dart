import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../data/file_store.dart';
import '../data/library_repository.dart';
import '../sync/engine/change.dart';
import '../sync/engine/entities.dart' show deletedField;
import '../data/settings.dart';
import '../domain/bookmark_export.dart' show bookmarkTime;
import '../domain/models.dart';
import '../media/chapters/chapters.dart';
import '../platform/native_files.dart';
import 'book_chapters.dart';
import 'book_timeline.dart';
import 'server_playback.dart';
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
    this.server,
    this.serverSyncInterval = const Duration(seconds: 15),
  }) : _now = now ?? DateTime.now {
    _subscriptions.add(handler.playingStream.listen(_onPlayingChanged));
    // Every play/pause/seek/speed change re-broadcasts the playback state;
    // save shortly after, once things settle.
    _subscriptions.add(handler.changes.listen((_) {
      _scheduleSave();
      _followChapters();
    }));
    _lifecycle = AppLifecycleListener(onPause: saveNow, onHide: saveNow, onDetach: saveNow, onResume: () => checkServerPlace());
  }

  final BookPlayer handler;
  final LibraryRepository repo;
  final FileStore store;
  final Settings settings;
  final Duration saveInterval;
  final NativeFiles native;
  final DateTime Function() _now;

  /// Where books from Audiobookshelf servers are opened and their place
  /// kept (D9); null where there are none (tests).
  final ServerPlayback? server;

  /// How often a server book's place is sent while playing (Audiobookshelf's
  /// own apps use 15 s), besides on pause.
  final Duration serverSyncInterval;

  final _current = StreamController<Book?>.broadcast();
  final _subscriptions = <StreamSubscription<Object?>>[];
  late final AppLifecycleListener _lifecycle;
  Timer? _periodic;
  Timer? _debounce;
  Timer? _chapterTimer;
  Book? _book;
  Duration? _lastSaved;

  /// The loaded book's chapters, in book time. Empty until read (a few
  /// milliseconds after opening) and for books without any.
  final chapters = ValueNotifier<List<Chapter>>(const []);

  /// When the sleep timer will pause playback, or null when it's off.
  final sleepAt = ValueNotifier<DateTime?>(null);
  Timer? _sleepTimer;

  /// The length the running sleep timer was set to; null when it's off.
  Duration? get sleepLength => _sleepLength;
  Duration? _sleepLength;

  /// A newer place for the loaded book, from listening somewhere else
  /// (another device, through sync or the book's Audiobookshelf server);
  /// the player offers to jump there. Null when there's none.
  final newerPlace = ValueNotifier<Duration?>(null);

  /// The name of the device [newerPlace] came from, when known. Set
  /// before [newerPlace].
  String? newerPlaceFrom;

  ServerListening? _session;
  Timer? _serverTimer;
  DateTime? _serverContact;

  /// Listening time not yet reported to the server.
  Duration _listened = Duration.zero;
  DateTime? _playingSince;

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
    // A server book plays from the server unless it's downloaded.
    if (book.isFromServer && book.audioStatus != AudioStatus.local) return _openFromServer(book, play: play);
    await _closeServerSession();

    final files = [for (final f in await repo.getBookFiles(book.id)) await _locate(f)];
    final paths = [for (final f in files) store.audioFile(f)];
    if (files.isEmpty || paths.any((f) => f == null || !f.existsSync())) {
      // A download whose files went: back to streaming.
      if (book.isFromServer) {
        final streaming = book.copyWith(audioStatus: AudioStatus.remoteOnly);
        await repo.updateBook(book.id, (b) => b.copyWith(audioStatus: AudioStatus.remoteOnly));
        return _openFromServer(streaming, play: play);
      }
      throw BookUnavailableException(book.title);
    }

    var progress = await repo.getProgress(book.id);
    // A downloaded server book: the server's place, if it's newer and the
    // server can be reached.
    if (book.isFromServer && server != null) {
      try {
        await server!.sendWaitingPlaces().timeout(const Duration(seconds: 3));
        final remote = await server!.place(book).timeout(const Duration(seconds: 3));
        if (remote != null && (progress == null || remote.savedAt.isAfter(progress.listenedAt))) {
          progress = Progress(bookId: book.id, position: remote.position, listenedAt: remote.savedAt);
        }
        _serverContact = _now();
      } catch (_) {
        // Offline: this device's place.
      }
    }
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
    chapters.value = const [];
    unawaited(_loadChapters(book.id, files, paths.map((f) => f!).toList()));
    settings.lastBookId = book.id;

    // Playing a book makes it "recent", as in the Swift app.
    final now = _now();
    _book = book.copyWith(lastInteracted: now);
    await repo.updateBook(book.id, (b) => b.copyWith(lastInteracted: now));
    newerPlace.value = null;
    if (book.isFromServer) unawaited(_pullServerBookmarks(book));

    if (play) await handler.play();
    if (book.isFromServer && handler.playing) _onPlayingChanged(true);
  }

  /// Streams a book from its server. Starts at the newer of the server's
  /// place and this device's (a place saved here offline wins, and is
  /// sent).
  Future<void> _openFromServer(Book book, {required bool play}) async {
    final server = this.server;
    if (server == null) throw BookUnavailableException(book.title);
    await _closeServerSession();
    try {
      await server.sendWaitingPlaces();
    } catch (_) {}
    final session = await server.open(book);
    final local = await repo.getProgress(book.id);
    final remote = session.place;
    var start = remote?.position ?? local?.position ?? Duration.zero;
    if (local != null && (remote == null || local.listenedAt.isAfter(remote.savedAt))) start = local.position;
    final total = session.fileDurations.fold(Duration.zero, (sum, d) => sum + d);
    if (total > Duration.zero && start >= total - const Duration(seconds: 2)) start = Duration.zero;

    final art = await repo.getArt(book.id);
    final cover = art.where((a) => a.kind == ArtKind.cover).followedBy(art.where((a) => a.kind == ArtKind.embedded)).firstOrNull;
    await handler.load(
      PlayableBook(
        id: book.id,
        streams: session.streams,
        fileDurations: session.fileDurations,
        title: book.title,
        author: book.author,
        artUri: cover?.localPath == null ? null : store.artFile(cover!.localPath!).uri,
      ),
      startAt: start,
    );
    await handler.setSpeed(settings.playbackSpeed);
    _session = session;
    _serverContact = _now();
    _listened = Duration.zero;
    newerPlace.value = null;
    final now = _now();
    _book = book.copyWith(lastInteracted: now);
    _lastSaved = start;
    _current.add(_book);
    chapters.value = session.chapters;
    _followChapters();
    settings.lastBookId = book.id;
    await repo.updateBook(book.id, (b) => b.copyWith(lastInteracted: now));
    unawaited(_pullServerBookmarks(book));
    if (play) await handler.play();
    // The player can already count as playing (the last book ran to its
    // end), so starting this one isn't a change it reports; the syncing
    // starts anyway.
    if (handler.playing) _onPlayingChanged(true);
  }

  /// Adds the server's bookmarks this device doesn't have (by whole
  /// second, which is how the server knows them).
  Future<void> _pullServerBookmarks(Book book) async {
    try {
      final remote = await server!.bookmarks(book);
      final local = await repo.watchBookmarks(book.id).first;
      final have = {for (final b in local) b.time.inSeconds};
      for (final (time, title) in remote) {
        if (have.contains(time.inSeconds)) continue;
        await repo.saveBookmark(Bookmark(id: LibraryRepository.newId(), bookId: book.id, time: time, label: title.isEmpty ? bookmarkTime(time) : title));
      }
    } catch (_) {
      // Not reachable now; next time.
    }
  }

  /// Sends the server book's place, and the listening time since last.
  Future<void> _syncServer({bool close = false}) async {
    final book = _book, session = _session;
    if (book == null || !book.isFromServer || server == null || handler.currentBookId != book.id) return;
    final position = handler.position;
    if (session == null) {
      // Downloaded: the place goes straight to the account (or waits).
      _takeListened();
      await server!.savePlace(book, position, at: _now());
      return;
    }
    if (close) _session = null;
    final listened = _takeListened();
    try {
      await server!.sync(book, session, position: position, listened: listened, close: close);
      _serverContact = _now();
    } catch (_) {
      // Unreachable: the place waits to be sent (the newer place wins),
      // and the listening time goes with the next sync.
      _listened += listened;
      await server!.savePlace(book, position, at: _now());
    }
  }

  Duration _takeListened() {
    var listened = _listened;
    if (_playingSince case final since?) {
      listened += _now().difference(since);
      _playingSince = handler.playing ? _now() : null;
    }
    _listened = Duration.zero;
    return listened;
  }

  Future<void> _closeServerSession() async {
    _serverTimer?.cancel();
    _serverTimer = null;
    if (_book?.isFromServer ?? false) await _syncServer(close: true);
    _playingSince = null;
    newerPlace.value = null;
  }

  /// After the app comes back: whether the server book's place moved on
  /// elsewhere (Audiobookshelf's own app, another device). Only offered
  /// while paused, so playback is never yanked away.
  Future<void> checkServerPlace() async {
    final book = _book;
    if (server == null) return;
    try {
      await server!.sendWaitingPlaces();
    } catch (_) {}
    if (book == null || !book.isFromServer || handler.playing) return;
    try {
      final place = await server!.place(book);
      final contact = _serverContact;
      if (place == null || (contact != null && !place.savedAt.isAfter(contact))) return;
      if ((place.position - handler.position).abs() > _jumpWorthOffering) {
        newerPlaceFrom = null;
        newerPlace.value = place.position;
      }
    } catch (_) {}
  }

  /// Places closer than this to where the player is aren't offered.
  static const _jumpWorthOffering = Duration(seconds: 30);

  /// A change that arrived through sync: if it's a newer place for the
  /// loaded book, offer it. Playback is never moved by itself, playing
  /// or paused (plan §3).
  Future<void> placeArrived(Change change) async {
    final book = _book;
    if (change.entity != 'progress' || book == null || change.id != book.id || handler.currentBookId != book.id) return;
    if (change.fields[deletedField] == true) return;
    final ms = change.fields['positionMs'];
    if (ms is! int) return;
    final place = Duration(milliseconds: ms);
    if ((place - handler.position).abs() <= _jumpWorthOffering) return;
    newerPlaceFrom = await repo.deviceName(change.device);
    if (_book?.id != book.id) return;
    newerPlace.value = place;
  }

  /// Keeps the place in the player, and saves it, so it's what the other
  /// devices get.
  Future<void> stayHere() async {
    newerPlace.value = null;
    _lastSaved = null;
    await saveNow();
  }

  /// Takes the newer place offered.
  Future<void> jumpToNewerPlace() async {
    final to = newerPlace.value;
    newerPlace.value = null;
    if (to != null) await handler.seek(to);
  }

  bool get _needsFreshSession {
    final contact = _serverContact;
    return _session != null && contact != null && _now().difference(contact) >= const Duration(minutes: 30);
  }

  var _renewing = false;

  Future<void> _renewAndResume() async {
    _renewing = true;
    try {
      await handler.pause();
      await _refreshServerSession();
    } catch (_) {
      // Unreachable: play on with what's loaded; the old session may still
      // be open.
      _serverContact = _now();
    } finally {
      _renewing = false;
    }
    await handler.play();
  }

  /// Before playing a server book again after a long pause: its session
  /// may have closed (after 36 h, or when the server restarted), and its
  /// stream addresses with it, so a new one is opened at the same place.
  Future<void> _refreshServerSession() async {
    final book = _book, contact = _serverContact;
    if (book == null || _session == null || contact == null) return;
    if (_now().difference(contact) < const Duration(minutes: 30)) return;
    final at = handler.position;
    await saveNow();
    _session = null;
    final session = await server!.open(book);
    await handler.load(
      PlayableBook(id: book.id, streams: session.streams, fileDurations: session.fileDurations, title: book.title, author: book.author),
      startAt: at,
    );
    _session = session;
    _serverContact = _now();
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
    } catch (_) {
      // A server book whose server can't be reached now: it stays the
      // last book, for when it can.
    }
  }

  Future<void> _loadChapters(String bookId, List<BookFile> files, List<File> paths) async {
    final embedded = <List<Chapter>>[];
    for (final f in paths) {
      try {
        embedded.add(await readChapters(f));
      } catch (_) {
        embedded.add(const []); // a broken chapter table isn't fatal
      }
    }
    if (_book?.id != bookId) return; // another book was opened meanwhile
    chapters.value = bookChapters(
      timeline: BookTimeline([for (final f in files) f.duration]),
      fileTitles: [for (final f in files) f.title],
      embedded: embedded,
    );
    _followChapters();
  }

  /// Keeps the lock screen's chapter line right. Rather than watching
  /// the position (which would wake the app several times a second for
  /// hours in the background), it sets one timer for when the next
  /// chapter starts at the current speed, and starts over after every
  /// play, pause, seek or speed change.
  void _followChapters() {
    _chapterTimer?.cancel();
    _chapterTimer = null;
    final list = chapters.value;
    if (_book == null || handler.currentBookId != _book!.id) return;
    final position = handler.position;
    final i = chapterIndexAt(list, position);
    handler.showChapter(i == null ? null : list[i].title);
    final next = nextChapterStart(list, position);
    if (!handler.playing || next == null) return;
    final speed = handler.speed <= 0 ? 1.0 : handler.speed;
    final wait = Duration(microseconds: ((next - position).inMicroseconds / speed).round()) + const Duration(milliseconds: 100);
    _chapterTimer = Timer(wait, _followChapters);
  }

  /// Bookmarks the book where it is now (or at [at]), as the Swift app's
  /// addBookmark: an empty label becomes the time ("1:02:03").
  Future<Bookmark?> addBookmark({String label = '', BookmarkColor color = BookmarkColor.defaultColor, String note = '', Duration? at}) async {
    final book = _book;
    if (book == null) return null;
    final time = at ?? handler.position;
    final bookmark = Bookmark(
      id: LibraryRepository.newId(),
      bookId: book.id,
      time: time,
      label: label.trim().isEmpty ? bookmarkTime(time) : label.trim(),
      color: color,
      note: note.trim(),
    );
    await repo.saveBookmark(bookmark);
    if (book.isFromServer) unawaited(server?.addBookmark(book, bookmark).catchError((Object _) {}));
    return bookmark;
  }

  /// Saves a changed bookmark (label, color, note); a server book's
  /// server gets the new label.
  Future<void> updateBookmark(Bookmark bookmark) async {
    await repo.saveBookmark(bookmark);
    final book = await _bookOf(bookmark);
    if (book != null && book.isFromServer) unawaited(server?.renameBookmark(book, bookmark).catchError((Object _) {}));
  }

  Future<void> deleteBookmark(Bookmark bookmark) async {
    await repo.deleteBookmark(bookmark.id);
    final book = await _bookOf(bookmark);
    if (book != null && book.isFromServer) unawaited(server?.deleteBookmark(book, bookmark).catchError((Object _) {}));
  }

  Future<Book?> _bookOf(Bookmark b) async => _book?.id == b.bookId ? _book : await repo.getBook(b.bookId);

  Future<void> nextChapter() async {
    final to = nextChapterStart(chapters.value, handler.position);
    if (to != null) await handler.seek(to);
  }

  Future<void> previousChapter() => handler.seek(previousChapterStart(chapters.value, handler.position));

  Future<void> setSpeed(double speed) async {
    settings.playbackSpeed = speed;
    await handler.setSpeed(speed);
  }

  void setSkipSeconds(int seconds) {
    settings.skipSeconds = seconds;
    handler.skipInterval = Duration(seconds: seconds);
  }

  /// Pauses playback after [duration], as the Swift app's sleep timer.
  void startSleepTimer(Duration duration) {
    cancelSleepTimer();
    _sleepLength = duration;
    sleepAt.value = _now().add(duration);
    _sleepTimer = Timer(duration, () async {
      _sleepLength = null;
      sleepAt.value = null;
      _sleepTimer = null;
      if (handler.playing) await handler.pause();
    });
  }

  void cancelSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepLength = null;
    sleepAt.value = null;
  }

  Future<void> togglePlay() async {
    if (_book == null) return;
    if (handler.playing) return handler.pause();
    await _refreshServerSession();
    await handler.play();
  }

  bool get isPlaying => handler.playing;

  /// Moves by [offset] from here ("skip 90 seconds"), in the loaded book.
  Future<void> skipBy(Duration offset) async {
    if (_book == null) return;
    final to = handler.position + offset;
    await handler.seek(to < Duration.zero ? Duration.zero : to);
  }

  Future<void> skipForward() => handler.fastForward();
  Future<void> skipBackward() => handler.rewind();
  Future<void> seek(Duration position) => handler.seek(position);

  /// Stops and unloads [bookId] if it's the one playing (before removing it).
  Future<void> closeIfCurrent(String bookId) async {
    if (_book?.id != bookId) return;
    await _closeServerSession();
    _periodic?.cancel();
    _debounce?.cancel();
    _chapterTimer?.cancel();
    await handler.stop();
    _book = null;
    _current.add(null);
    chapters.value = const [];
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
    final save = repo.saveProgress(Progress(bookId: book.id, position: position, listenedAt: _now()));
    _saving = save;
    await save;
  }

  /// The latest save, so [dispose] can wait for it.
  Future<void>? _saving;

  void _onPlayingChanged(bool playing) {
    _followChapters();
    _periodic?.cancel();
    _periodic = playing ? Timer.periodic(saveInterval, (_) => saveNow()) : null;
    if (!playing) saveNow();
    if (!(_book?.isFromServer ?? false)) return;
    // Play from the lock screen, headphones or the car doesn't come
    // through [togglePlay]: a session that may have closed during a long
    // pause is renewed here, then playing carries on.
    if (playing && _needsFreshSession && !_renewing) {
      unawaited(_renewAndResume());
      return;
    }
    // Counts listening time, and keeps the server's place current.
    if (playing) {
      _playingSince ??= _now();
      newerPlace.value = null;
    } else if (_playingSince != null) {
      _listened += _now().difference(_playingSince!);
      _playingSince = null;
    }
    _serverTimer?.cancel();
    _serverTimer = playing ? Timer.periodic(serverSyncInterval, (_) => _syncServer()) : null;
    if (!playing) _syncServer();
  }

  void _scheduleSave() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 1), saveNow);
  }

  Future<void> dispose() async {
    // Nothing may start another save once this one is under way.
    _sleepTimer?.cancel();
    _chapterTimer?.cancel();
    _periodic?.cancel();
    _debounce?.cancel();
    _serverTimer?.cancel();
    _lifecycle.dispose();
    for (final s in _subscriptions) {
      await s.cancel();
    }
    await _saving?.catchError((Object _) {});
    await saveNow();
    await _current.close();
  }
}
