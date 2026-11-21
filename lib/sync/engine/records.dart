import 'dart:convert';

import 'package:drift/drift.dart';

import '../../data/database.dart';
import 'change.dart';
import 'entities.dart';
import 'hlc.dart';

/// Field-by-field reading, logging and merging of synced records, on
/// any [SyncEntity]. Runs inside the caller's transaction.
class SyncRecords {
  SyncRecords(this._db);

  final CassetteDatabase _db;

  TableInfo _table(SyncEntity e) => _db.allTables.firstWhere((t) => t.actualTableName == e.table);

  String _where(SyncEntity e) => e.keyColumns.map((c) => '"$c" = ?').join(' AND ');

  List<Variable> _keyVars(SyncEntity e, String id) => [for (final k in e.keyOf(id)) Variable<String>(k)];

  /// The record's synced fields and `deleted`, or null when there's no row.
  Future<Map<String, Object?>?> read(SyncEntity e, String id) async {
    final cols = [for (final f in e.fields) '"${f.column}"', '"deleted"'].join(', ');
    final row = await _db
        .customSelect('SELECT $cols FROM "${e.table}" WHERE ${_where(e)}', variables: _keyVars(e, id), readsFrom: {_table(e)})
        .getSingleOrNull();
    if (row == null) return null;
    return {
      for (final f in e.fields) f.name: row.data[f.column],
      deletedField: row.data['deleted'] == 1 || row.data['deleted'] == true,
    };
  }

  /// Records a change made on this device: the fields that differ
  /// between [before] (null for a new record) and [after] go into the
  /// change log at [hlc], and take [hlc] as their clock. Nothing is
  /// logged when nothing synced changed.
  Future<Change?> logLocal(SyncEntity e, String id, Map<String, Object?>? before, Map<String, Object?> after, Hlc hlc) async {
    final changed = <String, Object?>{
      for (final MapEntry(:key, :value) in after.entries)
        if (before == null || !before.containsKey(key) || before[key] != value)
          if (key == deletedField || e.field(key) != null) key: value,
    };
    if (changed.isEmpty) return null;
    // A record brought back after it was deleted goes out whole: a
    // device that already cleared the old deletion has nothing of it.
    final revived = before != null && before[deletedField] == true && after[deletedField] != true;
    if (e.wholeRecord || revived) {
      for (final MapEntry(:key, :value) in after.entries) {
        if (key == deletedField || e.field(key) != null) changed[key] = value;
      }
    }
    for (final f in e.fields) {
      if (f.alwaysSent && after.containsKey(f.name)) changed[f.name] = after[f.name];
    }
    final change = Change(entity: e.name, id: id, hlc: hlc, fields: changed);
    await _db.into(_db.changeLog).insert(ChangeLogCompanion.insert(
        entity: e.name, entityId: id, payload: jsonEncode(changed), hlc: hlc.toString()));
    await _setClocks(e, id, hlc, changed);
    return change;
  }

  Future<void> _setClocks(SyncEntity e, String id, Hlc hlc, Map<String, Object?> fields) async {
    for (final MapEntry(:key, :value) in fields.entries) {
      await _db.into(_db.fieldClocks).insertOnConflictUpdate(FieldClocksCompanion.insert(
            entity: e.name,
            entityId: id,
            field: key,
            hlc: hlc.toString(),
            value: Value(key == deletedField ? (value == true ? '1' : '0') : null),
          ));
    }
  }

  /// Every field clock of a record.
  Future<Map<String, FieldClockRow>> clocks(String entity, String id) async {
    final rows = await (_db.select(_db.fieldClocks)..where((c) => c.entity.equals(entity) & c.entityId.equals(id))).get();
    return {for (final r in rows) r.field: r};
  }

  /// Merges a change from another device (or this one, coming back):
  /// each field it carries is taken only if its clock is newer than the
  /// field's here, so every device ends with the same values whatever
  /// order changes arrive in. Returns whether anything changed.
  Future<bool> apply(Change c) async {
    final e = syncEntityByName[c.entity];
    if (e == null) return false; // From a newer Cassette.
    if (e.keptByServer && await isKeptByServer(e, c.id, c.fields)) return false;

    await _ensureParents(e, c.id, c.fields);
    if (await read(e, c.id) == null) await _placeholder(e, c.id, c.fields);

    final have = await clocks(e.name, c.id);
    final taken = <String, Object?>{
      for (final MapEntry(:key, :value) in c.fields.entries)
        if (key == deletedField || e.field(key) != null)
          if (have[key] == null || c.hlc > Hlc.parse(have[key]!.hlc)) key: value,
    };
    if (taken.isEmpty) return false;

    final sets = [for (final k in taken.keys) if (k != deletedField) e.field(k)!];
    if (sets.isNotEmpty) {
      await _db.customUpdate(
        'UPDATE "${e.table}" SET ${sets.map((f) => '"${f.column}" = ?').join(', ')} WHERE ${_where(e)}',
        variables: [for (final f in sets) _variable(taken[f.name]), ..._keyVars(e, c.id)],
        updates: {_table(e)},
      );
    }
    await _setClocks(e, c.id, c.hlc, taken);
    await _settle(e, c.id, c.hlc);
    return true;
  }

  /// Whether [id] belongs to a book from an Audiobookshelf server, whose
  /// server keeps this record instead (D9).
  Future<bool> isKeptByServer(SyncEntity e, String id, Map<String, Object?> payload) async {
    final parent = e.parents.where((p) => p.entity == 'book').firstOrNull;
    final bookId = parent == null ? null : e.parentId(parent, id, payload) ?? await _storedParent(e, id, parent);
    if (bookId == null) return false;
    final row = await _db
        .customSelect('SELECT server_id FROM books WHERE id = ?', variables: [Variable<String>(bookId)], readsFrom: {_db.books})
        .getSingleOrNull();
    return row?.data['server_id'] != null;
  }

  Future<String?> _storedParent(SyncEntity e, String id, SyncParent p) async {
    final row = await _db
        .customSelect('SELECT "${p.column}" AS p FROM "${e.table}" WHERE ${_where(e)}', variables: _keyVars(e, id), readsFrom: {_table(e)})
        .getSingleOrNull();
    return row?.data['p'] as String?;
  }

  /// A change can arrive before the one that made its parent (the
  /// database insists the parent exists): stand one in until it does.
  Future<void> _ensureParents(SyncEntity e, String id, Map<String, Object?> payload) async {
    for (final p in e.parents) {
      final parentId = e.parentId(p, id, payload) ?? await _storedParent(e, id, p);
      if (parentId == null || parentId.isEmpty) continue;
      final pe = syncEntityByName[p.entity]!;
      if (await read(pe, parentId) == null) {
        await _ensureParents(pe, parentId, const {});
        await _placeholder(pe, parentId, const {});
      }
    }
  }

  /// An empty row, hidden (deleted) until a change gives it fields. Its
  /// parent comes from [payload].
  Future<void> _placeholder(SyncEntity e, String id, Map<String, Object?> payload) async {
    final cols = <String, Object?>{
      for (final (i, k) in e.keyColumns.indexed) k: e.keyOf(id)[i],
      for (final f in e.fields) f.column: f.alwaysSent && payload.containsKey(f.name) ? payload[f.name] : f.initial,
      ...e.localDefaults,
      'updated_at': '',
      'updated_by': '',
      'deleted': 1,
    };
    await _db.customInsert(
      'INSERT INTO "${e.table}" (${cols.keys.map((c) => '"$c"').join(', ')}) VALUES (${cols.keys.map((_) => '?').join(', ')})',
      variables: [for (final v in cols.values) _variable(v)],
      updates: {_table(e)},
    );
  }

  /// Works out whether the record is deleted from its clocks, and stamps
  /// the row with its newest change.
  Future<void> _settle(SyncEntity e, String id, Hlc hlc) async {
    final have = await clocks(e.name, id);
    final del = have[deletedField];
    Hlc? newestOther;
    for (final MapEntry(:key, :value) in have.entries) {
      if (key == deletedField) continue;
      final h = Hlc.parse(value.hlc);
      if (newestOther == null || h > newestOther) newestOther = h;
    }
    final dead = have.isEmpty ||
        (del != null && del.value == '1' && (newestOther == null || Hlc.parse(del.hlc).compareTo(newestOther) >= 0));
    var newest = newestOther ?? hlc;
    if (del != null && Hlc.parse(del.hlc) > newest) newest = Hlc.parse(del.hlc);
    await _db.customUpdate(
      'UPDATE "${e.table}" SET deleted = ?, updated_at = ?, updated_by = ? WHERE ${_where(e)}',
      variables: [Variable<bool>(dead), Variable<String>(newest.toString()), Variable<String>(newest.nodeId), ..._keyVars(e, id)],
      updates: {_table(e)},
    );
  }

  /// Replaces the change log with one change per record, holding all its
  /// synced fields at the record's own clock, and gives every field that
  /// clock. For libraries from before fields had clocks.
  Future<void> rebuildLog() async {
    await _db.delete(_db.changeLog).go();
    await _db.delete(_db.fieldClocks).go();
    for (final e in syncEntities) {
      final rows = await _db.customSelect('SELECT * FROM "${e.table}"', readsFrom: {_table(e)}).get();
      for (final r in rows) {
        final Hlc hlc;
        try {
          hlc = Hlc.parse(r.data['updated_at'] as String);
        } on FormatException {
          continue;
        }
        final id = e.idOf([for (final k in e.keyColumns) r.data[k]]);
        await logLocal(e, id, null, {
          for (final f in e.fields) f.name: r.data[f.column],
          deletedField: r.data['deleted'] == 1,
        }, hlc);
      }
    }
  }

  /// What must be gone before a record can be: its children.
  static const _children = {
    'book': [('book_files', 'book_id'), ('progress_entries', 'book_id'), ('bookmarks', 'book_id'), ('art', 'book_id'), ('group_books', 'book_id')],
    'group': [('group_books', 'group_id')],
  };

  /// Drops records deleted before [olderThan], with their field clocks:
  /// nothing changed them since, and nothing still belongs to them. A
  /// device that was away longer than this, and still holds an edit of
  /// one, can bring it back. Children first. Returns how many went.
  Future<int> compact(DateTime olderThan) async {
    final cutoff = olderThan.millisecondsSinceEpoch;
    var removed = 0;
    for (final name in const ['groupBook', 'bookmark', 'progress', 'bookFile', 'art', 'book', 'group']) {
      final e = syncEntityByName[name]!;
      final marks = await (_db.select(_db.fieldClocks)
            ..where((c) => c.entity.equals(name) & c.field.equals(deletedField) & c.value.equals('1')))
          .get();
      for (final m in marks) {
        if (Hlc.parse(m.hlc).millis >= cutoff) continue;
        final row = await _db.customSelect(
          'SELECT deleted, updated_at FROM "${e.table}" WHERE ${_where(e)}',
          variables: _keyVars(e, m.entityId),
          readsFrom: {_table(e)},
        ).getSingleOrNull();
        if (row != null) {
          if (row.data['deleted'] != 1) continue;
          try {
            if (Hlc.parse(row.data['updated_at'] as String).millis >= cutoff) continue;
          } on FormatException {
            continue;
          }
          var hasChildren = false;
          for (final (table, column) in _children[name] ?? const <(String, String)>[]) {
            final any = await _db.customSelect('SELECT 1 FROM "$table" WHERE "$column" = ? LIMIT 1',
                variables: [Variable<String>(m.entityId)], readsFrom: {_db.allTables.firstWhere((t) => t.actualTableName == table)}).get();
            if (any.isNotEmpty) hasChildren = true;
          }
          if (hasChildren) continue;
          await _db.customUpdate('DELETE FROM "${e.table}" WHERE ${_where(e)}', variables: _keyVars(e, m.entityId), updates: {_table(e)});
        }
        await (_db.delete(_db.fieldClocks)..where((c) => c.entity.equals(name) & c.entityId.equals(m.entityId))).go();
        removed++;
      }
    }
    return removed;
  }

  /// Queues every record to be sent again, each field at its own clock
  /// (unlike [rebuildLog], nothing's clock moves): for a new place to sync
  /// through, which hasn't had what was sent before.
  Future<void> queueEverything() async {
    for (final e in syncEntities) {
      final byRecord = <String, Map<String, List<FieldClockRow>>>{};
      final rows = await (_db.select(_db.fieldClocks)..where((c) => c.entity.equals(e.name))).get();
      for (final r in rows) {
        ((byRecord[r.entityId] ??= {})[r.hlc] ??= []).add(r);
      }
      for (final MapEntry(key: id, value: byClock) in byRecord.entries) {
        final now = await read(e, id);
        if (now == null) continue;
        for (final MapEntry(key: hlc, value: fields) in byClock.entries) {
          final payload = <String, Object?>{
            for (final f in fields)
              if (f.field == deletedField) deletedField: f.value == '1' else if (e.field(f.field) != null) f.field: now[f.field],
          };
          for (final f in e.fields) {
            if (f.alwaysSent) payload[f.name] = now[f.name];
          }
          await _db.into(_db.changeLog).insert(ChangeLogCompanion.insert(entity: e.name, entityId: id, payload: jsonEncode(payload), hlc: hlc));
        }
      }
    }
  }

  static Variable _variable(Object? v) => switch (v) {
        null => const Variable<String>(null),
        final String s => Variable<String>(s),
        final int i => Variable<int>(i),
        final double d => Variable<double>(d),
        final bool b => Variable<bool>(b),
        _ => Variable<String>(v.toString()),
      };
}
