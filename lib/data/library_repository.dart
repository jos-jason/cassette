import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../domain/models.dart';
import '../sync/engine/clock.dart';
import '../sync/engine/entities.dart';
import '../sync/engine/hlc.dart';
import '../sync/engine/records.dart';
import 'database.dart';

/// Reads and writes the library. The only code that touches the database
/// tables directly; the UI and player work with domain models.
///
/// Every write is stamped with the device's [SyncClock], and the synced
/// fields it changed go into the change log with that clock, for the
/// sync engine. Deletes are tombstones; reads skip deleted rows.
class LibraryRepository {
  LibraryRepository(this._db, this._clock) : _records = SyncRecords(_db);

  final CassetteDatabase _db;
  final SyncClock _clock;
  final SyncRecords _records;
  static const _uuid = Uuid();
  Future<void>? _clockReady;

  /// Moves the clock past every change already stored, so it never goes
  /// backwards across restarts (or when this device's time does).
  Future<void> ensureClock() => _clockReady ??= () async {
        final row = await _db.customSelect(
          'SELECT MAX(h) AS h FROM ('
          '${syncEntities.map((e) => 'SELECT MAX(updated_at) AS h FROM "${e.table}"').join(' UNION ALL ')}'
          ' UNION ALL SELECT MAX(hlc) AS h FROM field_clocks)',
        ).getSingleOrNull();
        final h = row?.data['h'] as String?;
        if (h != null && h.isNotEmpty) _clock.catchUp(Hlc.parse(h));
      }();

  Future<Hlc> _stamp() async {
    await ensureClock();
    return _clock.tick();
  }

  /// Runs [write] on one record and logs what it changed.
  Future<void> _tracked(String entity, String id, Hlc stamp, Future<void> Function() write) async {
    final e = syncEntityByName[entity]!;
    final before = await _records.read(e, id);
    await write();
    final after = await _records.read(e, id);
    if (after != null) await _records.logLocal(e, id, before, after, stamp);
  }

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
    final hlc = await _stamp();
    final stamp = hlc.toString();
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
    await _db.transaction(() => _tracked('book', book.id, hlc, () => _db.into(_db.books).insertOnConflictUpdate(row)));
  }

  /// Changes a book as it is now, rather than as some screen last read
  /// it, so a change that arrived meanwhile (from another device, or the
  /// server) isn't put back. Does nothing when the book is gone.
  Future<Book?> updateBook(String id, Book Function(Book current) change) async {
    return _db.transaction(() async {
      final current = await getBook(id);
      if (current == null) return null;
      final updated = change(current);
      await saveBook(updated);
      return updated;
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

  /// Tombstones the book and its files, pictures, bookmarks, progress
  /// and memberships, each logged so the deletion syncs record by record.
  Future<void> deleteBook(String id) async {
    final hlc = await _stamp();
    final tomb = (updatedAt: hlc.toString(), updatedBy: _clock.deviceId);
    await _db.transaction(() async {
      final live = <(String, String)>[
        for (final r in await (_db.select(_db.bookmarks)..where((b) => b.bookId.equals(id) & b.deleted.equals(false))).get()) ('bookmark', r.id),
        for (final r in await (_db.select(_db.bookFiles)..where((f) => f.bookId.equals(id) & f.deleted.equals(false))).get()) ('bookFile', r.id),
        for (final r in await (_db.select(_db.art)..where((a) => a.bookId.equals(id) & a.deleted.equals(false))).get()) ('art', '$id/${r.kind}'),
        for (final r in await (_db.select(_db.groupBooks)..where((g) => g.bookId.equals(id) & g.deleted.equals(false))).get()) ('groupBook', '${r.groupId}/$id'),
        for (final r in await (_db.select(_db.progressEntries)..where((p) => p.bookId.equals(id) & p.deleted.equals(false))).get()) ('progress', r.bookId),
      ];
      for (final (entity, childId) in live) {
        await _tracked(entity, childId, hlc, () => _tombstone(syncEntityByName[entity]!, childId, tomb));
      }
      await _tracked('book', id, hlc, () => _tombstone(syncEntityByName['book']!, id, tomb));
    });
  }

  Future<void> _tombstone(SyncEntity e, String id, ({String updatedAt, String updatedBy}) tomb) => _db.customUpdate(
        'UPDATE "${e.table}" SET deleted = 1, updated_at = ?, updated_by = ? WHERE ${e.keyColumns.map((c) => '"$c" = ?').join(' AND ')}',
        variables: [Variable<String>(tomb.updatedAt), Variable<String>(tomb.updatedBy), for (final k in e.keyOf(id)) Variable<String>(k)],
        updates: {_db.allTables.firstWhere((t) => t.actualTableName == e.table)},
      );

  // MARK: Book files

  /// Replaces [bookId]'s files with [files]. Files no longer there are
  /// tombstoned, so the change syncs.
  Future<void> saveBookFiles(String bookId, List<BookFile> files) async {
    final hlc = await _stamp();
    final stamp = hlc.toString();
    await _db.transaction(() async {
      final keep = {for (final f in files) f.id};
      final old = await (_db.select(_db.bookFiles)..where((f) => f.bookId.equals(bookId) & f.deleted.equals(false))).get();
      for (final r in old) {
        if (!keep.contains(r.id)) {
          await _tracked('bookFile', r.id, hlc, () => _tombstone(syncEntityByName['bookFile']!, r.id, (updatedAt: stamp, updatedBy: _clock.deviceId)));
        }
      }
      for (final f in files) {
        await _tracked('bookFile', f.id, hlc, () => _db.into(_db.bookFiles).insertOnConflictUpdate(BookFilesCompanion.insert(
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
            )));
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

  /// Files here that belong to books of this device's own (not an
  /// Audiobookshelf server's, whose audio stays on its server), for
  /// hashing and sending. [hashed]: those with a hash, or those without.
  Future<List<BookFile>> ownFilesHere({required bool hashed}) async {
    final server = {for (final b in await (_db.select(_db.books)..where((b) => b.deleted.equals(false) & b.serverId.isNotNull())).get()) b.id};
    final rows = await (_db.select(_db.bookFiles)
          ..where((f) => f.deleted.equals(false) & f.localPath.isNotNull() & (hashed ? f.sha256.isNotNull() : f.sha256.isNull())))
        .get();
    return [for (final r in rows) if (!server.contains(r.bookId)) _bookFileFromRow(r)];
  }

  /// Records a file's hash (synced, so the other devices can ask for it).
  Future<void> setFileHash(String fileId, String sha256) async {
    final hlc = await _stamp();
    await _db.transaction(() => _tracked('bookFile', fileId, hlc, () async {
          await (_db.update(_db.bookFiles)..where((f) => f.id.equals(fileId))).write(BookFilesCompanion(
            sha256: Value(sha256),
            updatedAt: Value(hlc.toString()),
            updatedBy: Value(_clock.deviceId),
          ));
        }));
  }

  /// A file's audio isn't on this device any more (locally only).
  Future<void> clearFileLocation(String fileId) =>
      (_db.update(_db.bookFiles)..where((f) => f.id.equals(fileId))).write(const BookFilesCompanion(localPath: Value(null), bookmark: Value(null)));

  /// Hashes of every file and picture the library knows, deleted ones
  /// too (until their records are cleared), so nothing still wanted is
  /// swept from the sync folder.
  Future<Set<String>> knownHashes() async {
    final rows = await _db.customSelect(
      'SELECT sha256 AS h FROM book_files WHERE sha256 IS NOT NULL UNION SELECT sha256 AS h FROM art WHERE sha256 != \'\'',
      readsFrom: {_db.bookFiles, _db.art},
    ).get();
    return {for (final r in rows) r.data['h'] as String};
  }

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
    final hlc = await _stamp();
    final stamp = hlc.toString();
    await _db.transaction(() => _tracked('art', '${art.bookId}/${art.kind.name}', hlc, () => _db.into(_db.art).insertOnConflictUpdate(ArtCompanion.insert(
            bookId: art.bookId,
            kind: art.kind.name,
            sha256: art.sha256,
            localPath: Value(art.localPath),
            updatedAt: stamp,
            updatedBy: _clock.deviceId,
            deleted: const Value(false),
          ))));
  }

  /// Every picture of every book that isn't a deleted one.
  Future<List<BookArt>> allArt() async {
    final rows = await (_db.select(_db.art)..where((a) => a.deleted.equals(false))).get();
    return [
      for (final r in rows)
        if (ArtKind.values.asNameMap()[r.kind] case final kind?) BookArt(bookId: r.bookId, kind: kind, sha256: r.sha256, localPath: r.localPath),
    ];
  }

  /// Where a picture that came from another device is on this one
  /// (locally only).
  Future<void> setArtLocalPath(String bookId, ArtKind kind, String? path) =>
      (_db.update(_db.art)..where((a) => a.bookId.equals(bookId) & a.kind.equals(kind.name))).write(ArtCompanion(localPath: Value(path)));

  /// Removes one of a book's pictures (a tombstone, so it syncs).
  Future<void> deleteArt(String bookId, ArtKind kind) async {
    final hlc = await _stamp();
    final id = '$bookId/${kind.name}';
    await _db.transaction(() => _tracked('art', id, hlc, () => _tombstone(syncEntityByName['art']!, id, (updatedAt: hlc.toString(), updatedBy: _clock.deviceId))));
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
    final hlc = await _stamp();
    await _db.transaction(() async {
      await (_db.delete(_db.changeLog)
            ..where((c) => c.entity.equals('progress') & c.entityId.equals(progress.bookId)))
          .go();
      await _tracked('progress', progress.bookId, hlc, () => _db.into(_db.progressEntries).insertOnConflictUpdate(ProgressEntriesCompanion.insert(
            bookId: progress.bookId,
            positionMs: progress.position.inMilliseconds,
            listenedAt: progress.listenedAt,
            updatedAt: hlc.toString(),
            updatedBy: _clock.deviceId,
            deleted: const Value(false),
          )));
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
    final hlc = await _stamp();
    final stamp = hlc.toString();
    await _db.transaction(() => _tracked('bookmark', bookmark.id, hlc, () => _db.into(_db.bookmarks).insertOnConflictUpdate(BookmarksCompanion.insert(
            id: bookmark.id,
            bookId: bookmark.bookId,
            timeMs: bookmark.time.inMilliseconds,
            label: bookmark.label,
            color: Value(bookmark.color.storageName),
            note: Value(bookmark.note),
            updatedAt: stamp,
            updatedBy: _clock.deviceId,
            deleted: const Value(false),
          ))));
  }

  Future<void> deleteBookmark(String id) async {
    final hlc = await _stamp();
    await _db.transaction(() => _tracked('bookmark', id, hlc, () => _tombstone(syncEntityByName['bookmark']!, id, (updatedAt: hlc.toString(), updatedBy: _clock.deviceId))));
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
    final hlc = await _stamp();
    await _db.transaction(() => _tracked('group', id, hlc, () => _db.into(_db.groups).insertOnConflictUpdate(GroupsCompanion.insert(
        id: id, name: name, updatedAt: hlc.toString(), updatedBy: _clock.deviceId,
        deleted: const Value(false)))));
  }

  /// Tombstones a manual collection and its memberships. The books stay.
  Future<void> deleteGroup(String id) async {
    final hlc = await _stamp();
    final tomb = (updatedAt: hlc.toString(), updatedBy: _clock.deviceId);
    await _db.transaction(() async {
      final members = await (_db.select(_db.groupBooks)..where((m) => m.groupId.equals(id) & m.deleted.equals(false))).get();
      for (final m in members) {
        final mid = '$id/${m.bookId}';
        await _tracked('groupBook', mid, hlc, () => _tombstone(syncEntityByName['groupBook']!, mid, tomb));
      }
      await _tracked('group', id, hlc, () => _tombstone(syncEntityByName['group']!, id, tomb));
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
    final hlc = await _stamp();
    await _db.transaction(() => _tracked('groupBook', '$groupId/$bookId', hlc, () => _db.into(_db.groupBooks).insertOnConflictUpdate(GroupBooksCompanion.insert(
        groupId: groupId, bookId: bookId, sortKey: Value(sortKey), updatedAt: hlc.toString(),
        updatedBy: _clock.deviceId, deleted: const Value(false)))));
  }

  Future<void> removeFromGroup(String groupId, String bookId) async {
    final hlc = await _stamp();
    final id = '$groupId/$bookId';
    await _db.transaction(() => _tracked('groupBook', id, hlc, () => _tombstone(syncEntityByName['groupBook']!, id, (updatedAt: hlc.toString(), updatedBy: _clock.deviceId))));
  }

  // MARK: Devices

  /// The names of the devices syncing this library, by device ID.
  Stream<Map<String, String>> watchDeviceNames() {
    final query = _db.select(_db.devices)..where((d) => d.deleted.equals(false));
    return query.watch().map((rows) => {for (final r in rows) r.id: r.name});
  }

  Future<String?> deviceName(String id) async {
    final row = await (_db.select(_db.devices)..where((d) => d.id.equals(id) & d.deleted.equals(false))).getSingleOrNull();
    return row?.name;
  }

  /// Names this device for the others. Logged only when it changed.
  Future<void> nameThisDevice(String name) async {
    final id = _clock.deviceId;
    if (await deviceName(id) == name) return;
    final hlc = await _stamp();
    await _db.transaction(() => _tracked('device', id, hlc, () => _db.into(_db.devices).insertOnConflictUpdate(DevicesCompanion.insert(
        id: id, name: name, updatedAt: hlc.toString(), updatedBy: _clock.deviceId, deleted: const Value(false)))));
  }

  /// Clears out deletions older than 90 days ([SyncRecords.compact]).
  Future<int> compactDeleted(DateTime now) =>
      _db.transaction(() => _records.compact(now.subtract(const Duration(days: 90))));

  /// Queues the whole library to be sent, for a new place to sync through.
  Future<void> queueEverything() => _db.transaction(_records.queueEverything);

  /// Changes waiting to be sent.
  Stream<int> watchWaitingChanges() =>
      _db.customSelect('SELECT COUNT(*) AS n FROM change_log', readsFrom: {_db.changeLog}).watch().map((rows) => rows.single.data['n'] as int);

  // MARK: Helpers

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
