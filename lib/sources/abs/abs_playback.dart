import '../../data/file_store.dart';
import '../../data/library_repository.dart';
import '../../domain/models.dart';
import '../../playback/server_playback.dart';
import 'abs_client.dart';
import 'abs_models.dart';

/// [ServerPlayback] for Audiobookshelf: play sessions, their sync, and
/// bookmarks, through the server's client.
class AbsServerPlayback implements ServerPlayback {
  AbsServerPlayback({required this.client, required this.deviceId, this.clientVersion = ''});

  /// The signed-in client for a server (by Cassette's server ID).
  final Future<AbsClient> Function(String serverId) client;

  /// This install's ID, so the server keeps one session per device.
  final String deviceId;
  final String clientVersion;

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
  if (existing != null) return existing;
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
