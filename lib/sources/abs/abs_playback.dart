import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../data/file_store.dart';
import '../../data/library_repository.dart';
import '../../domain/models.dart';
import '../../playback/server_playback.dart';
import 'abs_client.dart';
import 'abs_models.dart';
import 'server_details.dart';

/// [ServerPlayback] for Audiobookshelf: play sessions, their sync, and
/// bookmarks, through the server's client.
class AbsServerPlayback implements ServerPlayback {
  AbsServerPlayback({required this.client, required this.deviceId, this.clientVersion = '', this.prefs});

  /// The signed-in client for a server (by Cassette's server ID).
  final Future<AbsClient> Function(String serverId) client;

  /// This install's ID, so the server keeps one session per device.
  final String deviceId;
  final String clientVersion;

  /// Where places waiting to be sent are kept (`abs_waiting_places`);
  /// memory only without it.
  final SharedPreferences? prefs;
  static const _waitingKey = 'abs_waiting_places';
  Map<String, Object?> _memory = {};

  Map<String, Object?> _waiting() {
    final s = prefs?.getString(_waitingKey);
    if (s == null) return prefs == null ? _memory : {};
    try {
      return Map<String, Object?>.from(jsonDecode(s) as Map);
    } catch (_) {
      return {};
    }
  }

  Future<void> _saveWaiting(Map<String, Object?> w) async {
    if (prefs == null) {
      _memory = w;
    } else if (w.isEmpty) {
      await prefs!.remove(_waitingKey);
    } else {
      await prefs!.setString(_waitingKey, jsonEncode(w));
    }
  }

  /// Places waiting to be sent, by book ID (for tests and Settings).
  Map<String, Object?> get waiting => _waiting();

  @override
  Future<void> savePlace(Book book, Duration position, {required DateTime at}) async {
    try {
      await (await _clientFor(book)).setPlace(book.serverItemId!, position, duration: book.duration);
      final w = _waiting();
      if (w.remove(book.id) != null) await _saveWaiting(w);
    } catch (_) {
      final w = _waiting()
        ..[book.id] = {
          'serverId': book.serverId,
          'itemId': book.serverItemId,
          'positionMs': position.inMilliseconds,
          'at': at.toUtc().millisecondsSinceEpoch,
          'durationMs': book.duration.inMilliseconds,
        };
      await _saveWaiting(w);
    }
  }

  @override
  Future<void> sendWaitingPlaces() async {
    final w = _waiting();
    if (w.isEmpty) return;
    for (final MapEntry(key: bookId, value: v) in w.entries.toList()) {
      if (v is! Map) {
        w.remove(bookId);
        continue;
      }
      try {
        final c = await client(v['serverId'] as String);
        final itemId = v['itemId'] as String;
        final at = DateTime.fromMillisecondsSinceEpoch(v['at'] as int, isUtc: true);
        final now = await c.progress(itemId);
        // Listening elsewhere since then wins.
        if (now == null || !now.updatedAt.isAfter(at)) {
          await c.setPlace(itemId, Duration(milliseconds: v['positionMs'] as int), duration: Duration(milliseconds: v['durationMs'] as int? ?? 0));
        }
        w.remove(bookId);
      } on AbsException catch (e) {
        if (e is AbsUnreachableException || e is AbsAuthException) continue; // later
        w.remove(bookId); // the book's gone from the server, say
      } catch (_) {
        continue;
      }
    }
    await _saveWaiting(w);
  }

  Future<AbsClient> _clientFor(Book book) => client(book.serverId!);

  @override
  Future<ServerListening> open(Book book) async {
    final c = await _clientFor(book);
    final session = await c.play(book.serverItemId!, deviceId: deviceId, clientVersion: clientVersion);
    // The session's own place has no date; the account's progress does.
    AbsProgress? progress;
    try {
      progress = await c.progress(book.serverItemId!);
    } catch (_) {}
    return ServerListening(
      sessionId: session.id,
      streams: session.tracks,
      fileDurations: session.trackDurations,
      chapters: [for (final (title, start) in session.chapters) Chapter(title: title, start: start)],
      place: progress == null || progress.finished ? null : ServerPlace(progress.position, progress.updatedAt),
    );
  }

  @override
  Future<void> sync(Book book, ServerListening session, {required Duration position, required Duration listened, bool close = false}) async {
    final c = await _clientFor(book);
    close
        ? await c.closeSession(session.sessionId, position: position, listened: listened)
        : await c.syncSession(session.sessionId, position: position, listened: listened);
  }

  @override
  Future<ServerPlace?> place(Book book) async {
    final p = await (await _clientFor(book)).progress(book.serverItemId!);
    return p == null ? null : ServerPlace(p.position, p.updatedAt);
  }

  @override
  Future<List<(Duration, String)>> bookmarks(Book book) async =>
      [for (final b in await (await _clientFor(book)).bookmarks(book.serverItemId!)) (b.time, b.title)];

  @override
  Future<void> addBookmark(Book book, Bookmark bookmark) async =>
      (await _clientFor(book)).addBookmark(book.serverItemId!, bookmark.time, bookmark.label);

  @override
  Future<void> renameBookmark(Book book, Bookmark bookmark) async =>
      (await _clientFor(book)).renameBookmark(book.serverItemId!, bookmark.time, bookmark.label);

  @override
  Future<void> deleteBookmark(Book book, Bookmark bookmark) async =>
      (await _clientFor(book)).deleteBookmark(book.serverItemId!, bookmark.time);
}

/// The library's copy of a server book: found, or made when it's first
/// started. It's a normal book in the library (collections, colors,
/// pictures), whose audio and place are on the server.
Future<Book> serverBookInLibrary(LibraryRepository repo, FileStore store, AbsClient client, String serverId, AbsBook b,
    {DateTime Function()? now}) async {
  final existing = await repo.findServerBook(serverId, b.id);
  if (existing != null) {
    final updated = followServer(existing, b);
    if (_changed(existing, updated)) await repo.saveBook(updated);
    return updated;
  }
  final at = (now ?? DateTime.now)();
  final book = Book(
    id: LibraryRepository.newId(),
    title: b.title,
    subtitle: b.subtitle,
    author: b.author,
    series: b.series,
    bookNumber: b.seriesNumber,
    genre: b.genres.firstOrNull ?? '',
    duration: b.duration,
    dateAdded: at,
    lastInteracted: at,
    audioStatus: AudioStatus.remoteOnly,
    serverId: serverId,
    serverItemId: b.id,
    serverDetails: encodeServerDetails(detailsFromServer(b)),
  );
  await repo.saveBook(book);
  // Its cover, as the picture found with the book.
  if (b.hasCover) {
    try {
      final bytes = await client.cover(b.id, width: 1200);
      if (bytes != null) {
        final (hash, path) = await store.saveArt(bytes);
        await repo.saveArt(BookArt(bookId: book.id, kind: ArtKind.embedded, sha256: hash, localPath: path));
      }
    } catch (_) {}
  }
  return book;
}

/// Brings the library's copies of [books] (from one server) up to date
/// with it: unedited details, lengths. Returns how many changed.
Future<int> followServerBooks(LibraryRepository repo, String serverId, List<AbsBook> books) async {
  final byItem = {for (final b in books) b.id: b};
  var changed = 0;
  for (final book in await repo.watchBooks().first) {
    if (book.serverId != serverId) continue;
    final latest = byItem[book.serverItemId];
    if (latest == null) continue;
    final updated = followServer(book, latest);
    if (_changed(book, updated)) {
      await repo.saveBook(updated);
      changed++;
    }
  }
  return changed;
}

bool _changed(Book a, Book b) =>
    a.serverDetails != b.serverDetails ||
    a.title != b.title ||
    a.subtitle != b.subtitle ||
    a.author != b.author ||
    a.series != b.series ||
    a.bookNumber != b.bookNumber ||
    a.genre != b.genre ||
    a.duration != b.duration;
