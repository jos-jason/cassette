import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:path_provider/path_provider.dart';

import '../sync/engine/records.dart';

part 'database.g.dart';

/// Columns every synced table carries (plan §2).
mixin Syncable on Table {
  /// Hybrid logical clock of the last change, as a sortable string.
  TextColumn get updatedAt => text()();

  /// Device that made the last change.
  TextColumn get updatedBy => text()();

  /// Tombstone: deleted records stay until compaction so deletes sync.
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
}

@DataClassName('BookRow')
class Books extends Table with Syncable {
  TextColumn get id => text()();
  TextColumn get title => text()();
  TextColumn get subtitle => text().withDefault(const Constant(''))();
  TextColumn get author => text().withDefault(const Constant(''))();
  TextColumn get series => text().withDefault(const Constant(''))();
  TextColumn get bookNumber => text().withDefault(const Constant(''))();
  TextColumn get genre => text().withDefault(const Constant(''))();
  IntColumn get durationMs => integer().withDefault(const Constant(0))();
  DateTimeColumn get dateAdded => dateTime()();
  DateTimeColumn get lastInteracted => dateTime()();
  TextColumn get customColorHex => text().nullable()();
  TextColumn get customTextColorHex => text().nullable()();
  TextColumn get boxArtPrompt => text().withDefault(const Constant(''))();
  TextColumn get fingerprint => text().nullable()();

  /// [AudioStatus] name. Local to this device: not synced.
  TextColumn get audioStatus => text().withDefault(const Constant('local'))();

  /// For a book from an Audiobookshelf server (D9): Cassette's ID for the
  /// server, and the book's ID there. Null for the device's own books.
  TextColumn get serverId => text().nullable()();
  TextColumn get serverItemId => text().nullable()();

  /// The server's own details for the book (JSON), as last seen; a field
  /// that differs from it was changed here, and keeps that change.
  TextColumn get serverDetails => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// The audio files that make up a book, in play order. One row for most
/// books; several for a folder imported as one book (D3).
@DataClassName('BookFileRow')
class BookFiles extends Table with Syncable {
  TextColumn get id => text()();
  TextColumn get bookId => text().references(Books, #id)();
  IntColumn get ordinal => integer()();
  IntColumn get sizeBytes => integer()();
  IntColumn get durationMs => integer().withDefault(const Constant(0))();

  /// Full-file SHA-256, filled in the background; identifies the blob on
  /// the sync server.
  TextColumn get sha256 => text().nullable()();

  /// Original file name, for display and export.
  TextColumn get fileName => text()();

  /// The file's title tag: the chapter name in a multi-file book.
  TextColumn get title => text().withDefault(const Constant(''))();

  /// Where the file is on this device: a path inside the managed library
  /// folder, or the user's own path when linked (D1). Not synced.
  TextColumn get localPath => text().nullable()();

  /// [StorageMode] name. Not synced.
  TextColumn get storageMode => text().withDefault(const Constant('managed'))();

  /// macOS security-scoped bookmark for a linked file, so the sandboxed
  /// app can read it after a restart (base64). Not synced.
  TextColumn get bookmark => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('ProgressRow')
class ProgressEntries extends Table with Syncable {
  TextColumn get bookId => text().references(Books, #id)();
  IntColumn get positionMs => integer()();

  /// When this position was listened to; sync keeps the most recent (§3).
  DateTimeColumn get listenedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {bookId};
}

@DataClassName('BookmarkRow')
class Bookmarks extends Table with Syncable {
  TextColumn get id => text()();
  TextColumn get bookId => text().references(Books, #id)();
  IntColumn get timeMs => integer()();
  TextColumn get label => text()();
  TextColumn get color => text().withDefault(const Constant('default'))();
  TextColumn get note => text().withDefault(const Constant(''))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Manual collections only; series/author collections are computed.
@DataClassName('GroupRow')
class Groups extends Table with Syncable {
  TextColumn get id => text()();
  TextColumn get name => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Collection membership as rows, so adding books to a collection on two
/// devices at once merges cleanly.
@DataClassName('GroupBookRow')
class GroupBooks extends Table with Syncable {
  TextColumn get groupId => text().references(Groups, #id)();
  TextColumn get bookId => text().references(Books, #id)();

  /// Position within the collection.
  RealColumn get sortKey => real().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {groupId, bookId};
}

/// Images attached to a book.
@DataClassName('ArtRow')
class Art extends Table with Syncable {
  TextColumn get bookId => text().references(Books, #id)();

  /// `embedded`, `cover`, `cassetteCover` or `boxArt`.
  TextColumn get kind => text()();
  TextColumn get sha256 => text()();

  /// Path on this device, relative to the art folder. Not synced.
  TextColumn get localPath => text().nullable()();

  @override
  Set<Column> get primaryKey => {bookId, kind};
}

/// The devices syncing this library, so a place from another one can say
/// where it's from ("from your iPhone"). Each device writes only its own.
@DataClassName('DeviceRow')
class Devices extends Table with Syncable {
  TextColumn get id => text()();
  TextColumn get name => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Local changes not yet pushed to a sync backend.
@DataClassName('ChangeRow')
class ChangeLog extends Table {
  IntColumn get seq => integer().autoIncrement()();
  TextColumn get entity => text()();
  TextColumn get entityId => text()();

  /// JSON of the changed fields.
  TextColumn get payload => text()();
  TextColumn get hlc => text()();
}

/// The clock of the change that last set each synced field of each
/// record, so changes merge field by field (plan §3). For `deleted`,
/// [value] keeps what that change said ('1' or '0'): whether a record is
/// deleted also depends on what changed after.
@DataClassName('FieldClockRow')
class FieldClocks extends Table {
  TextColumn get entity => text()();
  TextColumn get entityId => text()();
  TextColumn get field => text()();
  TextColumn get hlc => text()();
  TextColumn get value => text().nullable()();

  @override
  Set<Column> get primaryKey => {entity, entityId, field};
}

/// The sync engine's own notes (where each backend's pull got to).
@DataClassName('SyncStateRow')
class SyncState extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

@DriftDatabase(tables: [Books, BookFiles, ProgressEntries, Bookmarks, Groups, GroupBooks, Art, Devices, ChangeLog, FieldClocks, SyncState])
class CassetteDatabase extends _$CassetteDatabase {
  CassetteDatabase([QueryExecutor? executor]) : super(executor ?? _openDefault());

  @override
  int get schemaVersion => 7;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onUpgrade: (m, from, to) async {
          if (from < 2) await m.addColumn(bookFiles, bookFiles.title);
          if (from < 3) await m.addColumn(bookFiles, bookFiles.bookmark);
          if (from < 4) {
            await m.addColumn(books, books.serverId);
            await m.addColumn(books, books.serverItemId);
          }
          if (from < 5) await m.addColumn(books, books.serverDetails);
          // Before 6's rebuild of the change log, which reads every synced table.
          if (from < 7) await m.createTable(devices);
          if (from < 6) {
            await m.createTable(fieldClocks);
            await m.createTable(syncState);
            // Nothing was ever sent, and the old log held whole records
            // with dates in another form: start it again from what's here.
            await SyncRecords(this).rebuildLog();
          }
        },
        beforeOpen: (details) async {
          await customStatement('PRAGMA foreign_keys = ON');
        },
      );

  /// Application Support rather than Documents, which iOS can expose in the
  /// Files app.
  static QueryExecutor _openDefault() => driftDatabase(
        name: 'cassette',
        native: const DriftNativeOptions(databaseDirectory: getApplicationSupportDirectory),
      );
}
