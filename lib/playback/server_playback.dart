import '../domain/models.dart';

/// A book from a server, opened for listening (an Audiobookshelf play
/// session): what to stream, the chapters, and the server's place.
class ServerListening {
  const ServerListening({
    required this.sessionId,
    required this.streams,
    required this.fileDurations,
    this.chapters = const [],
    this.place,
  });

  final String sessionId;
  final List<Uri> streams;
  final List<Duration> fileDurations;
  final List<Chapter> chapters;

  /// Where the server says the listener is, and when that was saved;
  /// null when they haven't started the book there.
  final ServerPlace? place;
}

class ServerPlace {
  const ServerPlace(this.position, this.savedAt);
  final Duration position;
  final DateTime savedAt;
}

/// What [PlaybackController] needs from the servers that books come from
/// (D9). Implemented for Audiobookshelf in `sources/abs/abs_playback.dart`;
/// tests use a fake.
abstract interface class ServerPlayback {
  /// Opens [book] for listening (closing this device's previous session).
  Future<ServerListening> open(Book book);

  /// Sends the place, and how long was listened since the last time; with
  /// [close], ends the session.
  Future<void> sync(Book book, ServerListening session, {required Duration position, required Duration listened, bool close = false});

  /// Saves the place without a session (a downloaded book, or a session
  /// sync that failed). When the server can't be reached it's kept and
  /// sent by [sendWaitingPlaces]. [at] is when it was listened to.
  Future<void> savePlace(Book book, Duration position, {required DateTime at});

  /// Sends places kept while the server couldn't be reached, unless the
  /// server has a newer one (from listening elsewhere since).
  Future<void> sendWaitingPlaces();

  /// The server's place now (to notice listening on another device).
  Future<ServerPlace?> place(Book book);

  /// The server's bookmarks: (time, title).
  Future<List<(Duration, String)>> bookmarks(Book book);
  Future<void> addBookmark(Book book, Bookmark bookmark);
  Future<void> renameBookmark(Book book, Bookmark bookmark);
  Future<void> deleteBookmark(Book book, Bookmark bookmark);
}
