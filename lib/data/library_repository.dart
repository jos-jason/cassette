import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../domain/models.dart';
import '../sync/engine/clock.dart';
import 'database.dart';

/// Reads and writes the library. The only code that touches the database
/// tables directly; the UI and player work with domain models.
///
/// Every write is stamped with the device's [SyncClock] and recorded in the
/// change log, so the sync engine (Phase 6) has everything it needs.
/// Deletes are tombstones; reads skip deleted rows.
class LibraryRepository {
  LibraryRepository(this._db, this._clock);

  final CassetteDatabase _db;
  final SyncClock _clock;
  static const _uuid = Uuid();

  static String newId() => _uuid.v4();

  // MARK: Books

  Stream<List<Book>> watchBooks() {
    final query = _db.select(_db.books)..where((b) => b.deleted.equals(false));
    return query.watch().map((rows) => rows.map(_bookFromRow).toList());
  }

  Future<Book?> getBook(String id) async {
    final row = await (_db.select(_db.books)
          ..where((b) => b.id.equals(id) & b.deleted.equals(false)))
        .getSingleOrNull();
    return row == null ? null : _bookFromRow(row);
  }

  /// The library's copy of a book on an Audiobookshelf server, if it was
  /// started (or added) here.
  Future<Book?> findServerBook(String serverId, String itemId) async {
    final row = await (_db.select(_db.books)
          ..where((b) => b.serverId.equals(serverId) & b.serverItemId.equals(itemId) & b.deleted.equals(false))
          ..limit(1))
        .getSingleOrNull();
    return row == null ? null : _bookFromRow(row);
  }

  Future<Book?> findByFingerprint(String fingerprint) async {
    final row = await (_db.select(_db.books)
          ..where((b) => b.fingerprint.equals(fingerprint) & b.deleted.equals(false))
          ..limit(1))
        .getSingleOrNull();
    return row == null ? null : _bookFromRow(row);
  }

  /// Inserts or replaces [book].
  Future<void> saveBook(Book book) async {
    final stamp = _clock.tick().toString();
    final row = BooksCompanion.insert(
      id: book.id,
      title: book.title,
      subtitle: Value(book.subtitle),
      author: Value(book.author),
      series: Value(book.series),
      bookNumber: Value(book.bookNumber),
      genre: Value(book.genre),
      durationMs: Value(book.duration.inMilliseconds),
      dateAdded: book.dateAdded,
      lastInteracted: book.lastInteracted,
      customColorHex: Value(book.customColorHex),
      customTextColorHex: Value(book.customTextColorHex),
      boxArtPrompt: Value(book.boxArtPrompt),
      fingerprint: Value(book.fingerprint),
      audioStatus: Value(book.audioStatus.name),
      serverId: Value(book.serverId),
      serverItemId: Value(book.serverItemId),
      serverDetails: Value(book.serverDetails),
      updatedAt: stamp,
      updatedBy: _clock.deviceId,
      deleted: const Value(false),
    );
    await _db.transaction(() async {
      await _db.into(_db.books).insertOnConflictUpdate(row);
      await _log('book', book.id, stamp, {
        'title': book.title,
        'subtitle': book.subtitle,
        'author': book.author,
        'series': book.series,
        'bookNumber': book.bookNumber,
        'genre': book.genre,
        'durationMs': book.duration.inMilliseconds,
        'dateAdded': book.dateAdded.toIso8601String(),
        'lastInteracted': book.lastInteracted.toIso8601String(),
        'customColorHex': book.customColorHex,
        'customTextColorHex': book.customTextColorHex,
        'boxArtPrompt': book.boxArtPrompt,
        'fingerprint': book.fingerprint,
      });
    });
  }

  /// Gives every book in [series] these cassette colors (the Swift app's
  /// "Apply text color to series"). A null color is left as it is.
  Future<void> applyColorsToSeries(String series, {String? textColorHex, String? boxColorHex}) async {
    if (series.isEmpty) return;
    final rows = await (_db.select(_db.books)..where((b) => b.series.equals(series) & b.deleted.equals(false))).get();
    for (final r in rows) {
      final book = _bookFromRow(r);
      await saveBook(book.copyWith(
        customColorHex: boxColorHex == null ? null : () => boxColorHex,
        customTextColorHex: textColorHex == null ? null : () => textColorHex,
      ));
    }
  }

  /// Tombstones the book and its bookmarks, progress and memberships.
  Future<void> deleteBook(String id) async {
    final stamp = _clock.tick().toString();
    final tomb = (updatedAt: stamp, updatedBy: _clock.deviceId);
    await _db.transaction(() async {
      await (_db.update(_db.books)..where((b) => b.id.equals(id))).write(BooksCompanion(
          deleted: const Value(true),
          updatedAt: Value(tomb.updatedAt),
          updatedBy: Value(tomb.updatedBy)));
      await (_db.update(_db.bookmarks)..where((b) => b.bookId.equals(id))).write(
          BookmarksCompanion(
              deleted: const Value(true),
              updatedAt: Value(tomb.updatedAt),
              updatedBy: Value(tomb.updatedBy)));
      await (_db.update(_db.bookFiles)..where((f) => f.bookId.equals(id))).write(BookFilesCompanion(
          deleted: const Value(true), updatedAt: Value(tomb.updatedAt), updatedBy: Value(tomb.updatedBy)));
      await (_db.update(_db.art)..where((a) => a.bookId.equals(id))).write(ArtCompanion(
          deleted: const Value(true), updatedAt: Value(tomb.updatedAt), updatedBy: Value(tomb.updatedBy)));
      await (_db.update(_db.groupBooks)..where((g) => g.bookId.equals(id))).write(
          GroupBooksCompanion(
              deleted: const Value(true),
              updatedAt: Value(tomb.updatedAt),
              updatedBy: Value(tomb.updatedBy)));
      await _log('book', id, stamp, {'deleted': true});
    });
  }

  // MARK: Book files

  /// Replaces [bookId]'s files with [files].
  Future<void> saveBookFiles(String bookId, List<BookFile> files) async {
    final stamp = _clock.tick().toString();
    await _db.transaction(() async {
      await (_db.delete(_db.bookFiles)..where((f) => f.bookId.equals(bookId))).go();
      for (final f in files) {
        await _db.into(_db.bookFiles).insert(BookFilesCompanion.insert(
              id: f.id,
              bookId: bookId,
              ordinal: f.ordinal,
              sizeBytes: f.sizeBytes,
              durationMs: Value(f.duration.inMilliseconds),
              sha256: Value(f.sha256),
              fileName: f.fileName,
              title: Value(f.title),
              localPath: Value(f.localPath),
              storageMode: Value(f.storageMode.name),
              bookmark: Value(f.bookmark),
              updatedAt: stamp,
              updatedBy: _clock.deviceId,
              deleted: const Value(false),
            ));
        await _log('bookFile', f.id, stamp, {
          'bookId': bookId,
          'ordinal': f.ordinal,
          'sizeBytes': f.sizeBytes,
          'durationMs': f.duration.inMilliseconds,
          'sha256': f.sha256,
          'fileName': f.fileName,
          'title': f.title,
        });
      }
    });
  }

  /// Updates where a linked file is (it was moved) or its bookmark,
  /// locally only: these never sync.
  Future<void> updateFileLocation(String fileId, String path, {String? bookmark}) =>
      (_db.update(_db.bookFiles)..where((f) => f.id.equals(fileId))).write(BookFilesCompanion(
        localPath: Value(path),
        bookmark: bookmark == null ? const Value.absent() : Value(bookmark),
      ));

  Future<List<BookFile>> getBookFiles(String bookId) async {
    final rows = await (_db.select(_db.bookFiles)
          ..where((f) => f.bookId.equals(bookId) & f.deleted.equals(false))
          ..orderBy([(f) => OrderingTerm.asc(f.ordinal)]))
        .get();
    return rows.map(_bookFileFromRow).toList();
  }

  /// Every book's files, in play order, by book ID. Updates whenever a
  /// file is added, relinked or removed.
  Stream<Map<String, List<BookFile>>> watchAllBookFiles() {
    final query = _db.select(_db.bookFiles)
      ..where((f) => f.deleted.equals(false))
      ..orderBy([(f) => OrderingTerm.asc(f.bookId), (f) => OrderingTerm.asc(f.ordinal)]);
    return query.watch().map((rows) {
      final byBook = <String, List<BookFile>>{};
      for (final r in rows) {
        byBook.putIfAbsent(r.bookId, () => []).add(_bookFileFromRow(r));
      }
      return byBook;
    });
  }

  // MARK: Art

  Future<void> saveArt(BookArt art) async {
    final stamp = _clock.tick().toString();
    await _db.transaction(() async {
      await _db.into(_db.art).insertOnConflictUpdate(ArtCompanion.insert(
            bookId: art.bookId,
            kind: art.kind.name,
            sha256: art.sha256,
            localPath: Value(art.localPath),
            updatedAt: stamp,
            updatedBy: _clock.deviceId,
            deleted: const Value(false),
          ));
      await _log('art', '${art.bookId}/${art.kind.name}', stamp, {'sha256': art.sha256});
    });
  }

  /// Removes one of a book's pictures (a tombstone, so it syncs).
  Future<void> deleteArt(String bookId, ArtKind kind) async {
    final stamp = _clock.tick().toString();
    await _db.transaction(() async {
      await (_db.update(_db.art)..where((a) => a.bookId.equals(bookId) & a.kind.equals(kind.name))).write(
          ArtCompanion(deleted: const Value(true), updatedAt: Value(stamp), updatedBy: Value(_clock.deviceId)));
      await _log('art', '$bookId/${kind.name}', stamp, {'deleted': true});
    });
  }

  /// The art files any picture still points at (removed pictures and
  /// removed books don't count).
  Future<Set<String>> usedArtPaths() async {
    final rows = await (_db.select(_db.art)..where((a) => a.deleted.equals(false) & a.localPath.isNotNull())).get();
    return {for (final r in rows) r.localPath!};
  }

  /// Every book's pictures, by book id.
  Stream<Map<String, List<BookArt>>> watchArt() {
    final query = _db.select(_db.art)..where((a) => a.deleted.equals(false));
    return query.watch().map((rows) {
      final out = <String, List<BookArt>>{};
      for (final r in rows) {
        final kind = ArtKind.values.asNameMap()[r.kind];
        if (kind == null) continue;
        out.putIfAbsent(r.bookId, () => []).add(BookArt(bookId: r.bookId, kind: kind, sha256: r.sha256, localPath: r.localPath));
      }
      return out;
    });
  }

  Future<List<BookArt>> getArt(String bookId) async {
    final rows = await (_db.select(_db.art)..where((a) => a.bookId.equals(bookId) & a.deleted.equals(false))).get();
    return [
      for (final r in rows)
        if (ArtKind.values.asNameMap()[r.kind] case final kind?)
          BookArt(bookId: r.bookId, kind: kind, sha256: r.sha256, localPath: r.localPath),
    ];
  }

  // MARK: Progress

  Stream<Progress?> watchProgress(String bookId) {
    final query = _db.select(_db.progressEntries)
      ..where((p) => p.bookId.equals(bookId) & p.deleted.equals(false));
    return query.watchSingleOrNull().map((r) => r == null ? null : _progressFromRow(r));
  }

  Future<Progress?> getProgress(String bookId) async {
    final row = await (_db.select(_db.progressEntries)
          ..where((p) => p.bookId.equals(bookId) & p.deleted.equals(false)))
        .getSingleOrNull();
    return row == null ? null : _progressFromRow(row);
  }

  /// Saves the listening position. Called every few seconds while playing,
  /// so it replaces this book's earlier unsent progress entry in the
  /// change log instead of adding one each time: only the latest
  /// position needs to sync.
  Future<void> saveProgress(Progress progress) async {
    final stamp = _clock.tick().toString();
    await _db.transaction(() async {
      await (_db.delete(_db.changeLog)
            ..where((c) => c.entity.equals('progress') & c.entityId.equals(progress.bookId)))
          .go();
      await _db.into(_db.progressEntries).insertOnConflictUpdate(ProgressEntriesCompanion.insert(
            bookId: progress.bookId,
            positionMs: progress.position.inMilliseconds,
            listenedAt: progress.listenedAt,
            updatedAt: stamp,
            updatedBy: _clock.deviceId,
            deleted: const Value(false),
          ));
      await _log('progress', progress.bookId, stamp, {
        'positionMs': progress.position.inMilliseconds,
        'listenedAt': progress.listenedAt.toIso8601String(),
      });
    });
  }

  // MARK: Bookmarks

  Stream<List<Bookmark>> watchBookmarks(String bookId) {
    final query = _db.select(_db.bookmarks)
      ..where((b) => b.bookId.equals(bookId) & b.deleted.equals(false))
      ..orderBy([(b) => OrderingTerm.asc(b.timeMs)]);
    return query.watch().map((rows) => rows.map(_bookmarkFromRow).toList());
  }

  Future<void> saveBookmark(Bookmark bookmark) async {
    final stamp = _clock.tick().toString();
    await _db.transaction(() async {
      await _db.into(_db.bookmarks).insertOnConflictUpdate(BookmarksCompanion.insert(
            id: bookmark.id,
            bookId: bookmark.bookId,
            timeMs: bookmark.time.inMilliseconds,
            label: bookmark.label,
            color: Value(bookmark.color.storageName),
            note: Value(bookmark.note),
            updatedAt: stamp,
            updatedBy: _clock.deviceId,
            deleted: const Value(false),
          ));
      await _log('bookmark', bookmark.id, stamp, {
        'bookId': bookmark.bookId,
        'timeMs': bookmark.time.inMilliseconds,
        'label': bookmark.label,
        'color': bookmark.color.storageName,
        'note': bookmark.note,
      });
    });
  }

  Future<void> deleteBookmark(String id) async {
    final stamp = _clock.tick().toString();
    await _db.transaction(() async {
      await (_db.update(_db.bookmarks)..where((b) => b.id.equals(id))).write(BookmarksCompanion(
          deleted: const Value(true),
          updatedAt: Value(stamp),
          updatedBy: Value(_clock.deviceId)));
      await _log('bookmark', id, stamp, {'deleted': true});
    });
  }

  // MARK: Manual collections

  Stream<List<BookGroup>> watchGroups() {
    // A join, so the stream updates when either groups or memberships change.
    final query = _db.select(_db.groups).join([
      leftOuterJoin(
        _db.groupBooks,
        _db.groupBooks.groupId.equalsExp(_db.groups.id) & _db.groupBooks.deleted.equals(false),
      ),
    ])
      ..where(_db.groups.deleted.equals(false))
      ..orderBy([OrderingTerm.asc(_db.groups.name), OrderingTerm.asc(_db.groupBooks.sortKey)]);
    return query.watch().map((rows) {
      final names = <String, String>{};
      final members = <String, List<String>>{};
      for (final row in rows) {
        final g = row.readTable(_db.groups);
        names[g.id] = g.name;
        final m = row.readTableOrNull(_db.groupBooks);
        members.putIfAbsent(g.id, () => []);
        if (m != null) members[g.id]!.add(m.bookId);
      }
      return [
        for (final id in names.keys) BookGroup(id: id, name: names[id]!, bookIds: members[id]!),
      ];
    });
  }

  Future<void> saveGroup(String id, String name) async {
    final stamp = _clock.tick().toString();
    await _db.transaction(() async {
      await _db.into(_db.groups).insertOnConflictUpdate(GroupsCompanion.insert(
          id: id, name: name, updatedAt: stamp, updatedBy: _clock.deviceId,
          deleted: const Value(false)));
      await _log('group', id, stamp, {'name': name});
    });
  }

  /// Tombstones a manual collection and its memberships. The books stay.
  Future<void> deleteGroup(String id) async {
    final stamp = _clock.tick().toString();
    await _db.transaction(() async {
      await (_db.update(_db.groups)..where((g) => g.id.equals(id))).write(
          GroupsCompanion(deleted: const Value(true), updatedAt: Value(stamp), updatedBy: Value(_clock.deviceId)));
      await (_db.update(_db.groupBooks)..where((m) => m.groupId.equals(id))).write(
          GroupBooksCompanion(deleted: const Value(true), updatedAt: Value(stamp), updatedBy: Value(_clock.deviceId)));
      await _log('group', id, stamp, {'deleted': true});
    });
  }

  /// Adds [bookId] at the end of [groupId] (books keep the order they were
  /// added in, as in the Swift app). Adding a book that's already there
  /// does nothing.
  Future<void> appendToGroup(String groupId, String bookId) async {
    final existing = await (_db.select(_db.groupBooks)..where((m) => m.groupId.equals(groupId) & m.deleted.equals(false))).get();
    if (existing.any((m) => m.bookId == bookId)) return;
    final last = existing.fold<double>(0, (max, m) => m.sortKey > max ? m.sortKey : max);
    await addToGroup(groupId, bookId, sortKey: last + 1);
  }

  Future<void> addToGroup(String groupId, String bookId, {double sortKey = 0}) async {
    final stamp = _clock.tick().toString();
    await _db.transaction(() async {
      await _db.into(_db.groupBooks).insertOnConflictUpdate(GroupBooksCompanion.insert(
          groupId: groupId, bookId: bookId, sortKey: Value(sortKey), updatedAt: stamp,
          updatedBy: _clock.deviceId, deleted: const Value(false)));
      await _log('groupBook', '$groupId/$bookId', stamp, {'sortKey': sortKey});
    });
  }

  Future<void> removeFromGroup(String groupId, String bookId) async {
    final stamp = _clock.tick().toString();
    await _db.transaction(() async {
      await (_db.update(_db.groupBooks)
            ..where((m) => m.groupId.equals(groupId) & m.bookId.equals(bookId)))
          .write(GroupBooksCompanion(
              deleted: const Value(true),
              updatedAt: Value(stamp),
              updatedBy: Value(_clock.deviceId)));
      await _log('groupBook', '$groupId/$bookId', stamp, {'deleted': true});
    });
  }

  // MARK: Helpers

  Future<void> _log(String entity, String id, String hlc, Map<String, Object?> payload) {
    return _db.into(_db.changeLog).insert(ChangeLogCompanion.insert(
        entity: entity, entityId: id, payload: jsonEncode(payload), hlc: hlc));
  }

  static Book _bookFromRow(BookRow r) => Book(
        id: r.id,
        title: r.title,
        subtitle: r.subtitle,
        author: r.author,
        series: r.series,
        bookNumber: r.bookNumber,
        genre: r.genre,
        duration: Duration(milliseconds: r.durationMs),
        dateAdded: r.dateAdded,
        lastInteracted: r.lastInteracted,
        customColorHex: r.customColorHex,
        customTextColorHex: r.customTextColorHex,
        boxArtPrompt: r.boxArtPrompt,
        fingerprint: r.fingerprint,
        audioStatus: AudioStatus.values.asNameMap()[r.audioStatus] ?? AudioStatus.local,
        serverId: r.serverId,
        serverItemId: r.serverItemId,
        serverDetails: r.serverDetails,
      );

  static BookFile _bookFileFromRow(BookFileRow r) => BookFile(
        id: r.id,
        bookId: r.bookId,
        ordinal: r.ordinal,
        fileName: r.fileName,
        title: r.title,
        sizeBytes: r.sizeBytes,
        duration: Duration(milliseconds: r.durationMs),
        sha256: r.sha256,
        localPath: r.localPath,
        storageMode: StorageMode.values.asNameMap()[r.storageMode] ?? StorageMode.managed,
        bookmark: r.bookmark,
      );

  static Progress _progressFromRow(ProgressRow r) => Progress(
      bookId: r.bookId, position: Duration(milliseconds: r.positionMs), listenedAt: r.listenedAt);

  static Bookmark _bookmarkFromRow(BookmarkRow r) => Bookmark(
        id: r.id,
        bookId: r.bookId,
        time: Duration(milliseconds: r.timeMs),
        label: r.label,
        color: BookmarkColor.fromStorageName(r.color),
        note: r.note,
      );
}
