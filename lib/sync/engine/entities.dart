/// What syncs, table by table (plan §2–3).
///
/// Each record is merged field by field: every synced field keeps the
/// clock of the change that last set it (the `field_clocks` table), and a
/// change only takes a field whose clock is newer. Columns not listed here
/// stay on the device: where its files are, whether its audio is
/// downloaded, what an Audiobookshelf server last said about a book.
///
/// Values travel exactly as SQLite stores them (dates as Unix seconds,
/// booleans as 0/1), so applying a change never converts anything.
library;

/// A synced column.
class SyncField {
  const SyncField(this.name, this.column, this.initial, {this.alwaysSent = false});

  /// The name in a change's payload.
  final String name;
  final String column;

  /// The value a row made from a change starts with, until the change
  /// that sets this field arrives.
  final Object? initial;

  /// Sent with every change of the record, changed or not: the parent a
  /// record belongs to, so a change can always be placed even when it
  /// arrives before the one that made the record.
  final bool alwaysSent;
}

/// A record's parent, which must exist before the record can (the
/// database checks foreign keys).
class SyncParent {
  const SyncParent(this.entity, this.column);
  final String entity;
  final String column;
}

class SyncEntity {
  const SyncEntity({
    required this.name,
    required this.table,
    required this.keyColumns,
    required this.fields,
    this.localDefaults = const {},
    this.parents = const [],
    this.keptByServer = false,
    this.wholeRecord = false,
  });

  /// The name in the change log (`book`, `groupBook`, …).
  final String name;
  final String table;

  /// The primary key's columns. A record's ID is their values joined
  /// with `/` (only memberships and art have two).
  final List<String> keyColumns;
  final List<SyncField> fields;

  /// Device-only columns of a row made from a change.
  final Map<String, Object?> localDefaults;
  final List<SyncParent> parents;

  /// Kept by the Audiobookshelf server for its books, so never synced
  /// for them (D9): positions, bookmarks and downloaded files.
  final bool keptByServer;

  /// Every change carries all fields and `deleted`, so an unsent change
  /// can be replaced by a newer one without losing anything (progress,
  /// saved every few seconds while playing).
  final bool wholeRecord;

  /// The key column values for [id].
  List<String> keyOf(String id) => keyColumns.length == 1 ? [id] : id.split('/');

  String idOf(List<Object?> key) => key.join('/');

  SyncField? field(String name) => fields.where((f) => f.name == name).firstOrNull;

  /// The column holding [parent]'s ID.
  String? parentId(SyncParent parent, String id, Map<String, Object?> payload) {
    final k = keyColumns.indexOf(parent.column);
    if (k >= 0) return keyOf(id)[k];
    final f = fields.where((f) => f.column == parent.column).firstOrNull;
    return f == null ? null : payload[f.name] as String?;
  }
}

/// A change's tombstone field. Merged like any other field, with one
/// rule on top: a deletion holds only while no other field has changed
/// since, so an edit made after a deletion brings the record back.
const deletedField = 'deleted';

const syncEntities = <SyncEntity>[
  SyncEntity(
    name: 'book',
    table: 'books',
    keyColumns: ['id'],
    fields: [
      SyncField('title', 'title', ''),
      SyncField('subtitle', 'subtitle', ''),
      SyncField('author', 'author', ''),
      SyncField('series', 'series', ''),
      SyncField('bookNumber', 'book_number', ''),
      SyncField('genre', 'genre', ''),
      SyncField('durationMs', 'duration_ms', 0),
      SyncField('dateAdded', 'date_added', 0),
      SyncField('lastInteracted', 'last_interacted', 0),
      SyncField('customColorHex', 'custom_color_hex', null),
      SyncField('customTextColorHex', 'custom_text_color_hex', null),
      SyncField('boxArtPrompt', 'box_art_prompt', ''),
      SyncField('fingerprint', 'fingerprint', null),
      SyncField('serverId', 'server_id', null),
      SyncField('serverItemId', 'server_item_id', null),
    ],
    // A book from another device has no audio here until it's downloaded.
    localDefaults: {'audio_status': 'remoteOnly', 'server_details': null},
  ),
  SyncEntity(
    name: 'bookFile',
    table: 'book_files',
    keyColumns: ['id'],
    fields: [
      SyncField('bookId', 'book_id', '', alwaysSent: true),
      SyncField('ordinal', 'ordinal', 0),
      SyncField('sizeBytes', 'size_bytes', 0),
      SyncField('durationMs', 'duration_ms', 0),
      SyncField('sha256', 'sha256', null),
      SyncField('fileName', 'file_name', ''),
      SyncField('title', 'title', ''),
    ],
    localDefaults: {'local_path': null, 'storage_mode': 'managed', 'bookmark': null},
    parents: [SyncParent('book', 'book_id')],
    keptByServer: true,
  ),
  SyncEntity(
    name: 'progress',
    table: 'progress_entries',
    keyColumns: ['book_id'],
    // Sent together, so a position always arrives with its time: the
    // most recently saved one wins, and it's saved while listening.
    fields: [
      SyncField('positionMs', 'position_ms', 0, alwaysSent: true),
      SyncField('listenedAt', 'listened_at', 0, alwaysSent: true),
    ],
    parents: [SyncParent('book', 'book_id')],
    keptByServer: true,
    wholeRecord: true,
  ),
  SyncEntity(
    name: 'bookmark',
    table: 'bookmarks',
    keyColumns: ['id'],
    fields: [
      SyncField('bookId', 'book_id', '', alwaysSent: true),
      SyncField('timeMs', 'time_ms', 0),
      SyncField('label', 'label', ''),
      SyncField('color', 'color', 'default'),
      SyncField('note', 'note', ''),
    ],
    parents: [SyncParent('book', 'book_id')],
    keptByServer: true,
  ),
  SyncEntity(
    name: 'group',
    table: 'groups',
    keyColumns: ['id'],
    fields: [SyncField('name', 'name', '')],
  ),
  SyncEntity(
    name: 'groupBook',
    table: 'group_books',
    keyColumns: ['group_id', 'book_id'],
    fields: [SyncField('sortKey', 'sort_key', 0.0)],
    parents: [SyncParent('group', 'group_id'), SyncParent('book', 'book_id')],
  ),
  SyncEntity(
    name: 'art',
    table: 'art',
    keyColumns: ['book_id', 'kind'],
    fields: [SyncField('sha256', 'sha256', '')],
    localDefaults: {'local_path': null},
    parents: [SyncParent('book', 'book_id')],
  ),
  SyncEntity(
    name: 'device',
    table: 'devices',
    keyColumns: ['id'],
    fields: [SyncField('name', 'name', '')],
  ),
];

final syncEntityByName = {for (final e in syncEntities) e.name: e};
