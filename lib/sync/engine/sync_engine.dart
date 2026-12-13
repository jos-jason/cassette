import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../../data/database.dart';
import '../../data/library_repository.dart';
import 'backend.dart';
import 'change.dart';
import 'clock.dart';
import 'entities.dart';
import 'hlc.dart';
import 'log_compaction.dart';
import 'records.dart';

/// What one [SyncEngine.sync] did.
class SyncReport {
  const SyncReport({required this.sent, required this.received, required this.applied, this.cleared = 0});

  /// Changes sent from this device.
  final int sent;

  /// Changes fetched, this device's own included.
  final int received;

  /// Fetched changes that changed something here.
  final int applied;

  /// Deleted records, more than 90 days old, that were cleared out.
  final int cleared;

  @override
  String toString() => 'SyncReport(sent $sent, received $received, applied $applied, cleared $cleared)';
}

/// Sends this device's changes and merges everyone else's (plan §3).
/// [SyncService] decides when.
class SyncEngine {
  SyncEngine({required CassetteDatabase db, required this.repo, required this.clock, required this.backend})
      : _db = db,
        _records = SyncRecords(db);

  final CassetteDatabase _db;
  final LibraryRepository repo;
  final SyncClock clock;
  final SyncRecords _records;
  final SyncBackend backend;

  static const _batch = 500;
  final _arrived = StreamController<Change>.broadcast();

  /// Changes from other devices that changed something here, once
  /// they're stored (the player offers a newer place from these).
  Stream<Change> get arrived => _arrived.stream;
  Future<SyncReport>? _running;

  /// Pushes, then pulls. Calls made while one is running share it.
  Future<SyncReport> sync() => _running ??= _sync().whenComplete(() => _running = null);

  Future<void> dispose() => _arrived.close();

  Future<SyncReport> _sync() async {
    await repo.ensureClock();
    final sent = await _push();
    final (received, applied) = await _pull();
    // Once everything here has been sent, deletions old enough to be
    // known everywhere can go (plan §3: tombstones last 90 days).
    final waiting = await (_db.select(_db.changeLog)..limit(1)).get();
    final cleared = waiting.isEmpty ? await repo.compactDeleted(clock.now) : 0;
    // Nothing waiting here, so this device's own log can be tidied.
    final log = backend is CompactsLog ? backend as CompactsLog : null;
    if (waiting.isEmpty && log != null) {
      try {
        await log.compactOwnLog(now: clock.now);
      } catch (e) {
        debugPrint('Could not compact the change log: $e');
      }
    }
    return SyncReport(sent: sent, received: received, applied: applied, cleared: cleared);
  }

  /// The change log's changes as they'll be sent: only synced fields, and
  /// nothing the Audiobookshelf server keeps for its books (D9).
  Future<List<Change>> outgoing(List<ChangeRow> rows) async {
    final out = <Change>[];
    for (final r in rows) {
      final e = syncEntityByName[r.entity];
      if (e == null) continue;
      final payload = jsonDecode(r.payload) as Map<String, Object?>;
      final fields = {
        for (final MapEntry(:key, :value) in payload.entries)
          if (key == deletedField || e.field(key) != null) key: value,
      };
      if (fields.isEmpty) continue;
      if (e.keptByServer && await _records.isKeptByServer(e, r.entityId, fields)) continue;
      out.add(Change(entity: r.entity, id: r.entityId, hlc: Hlc.parse(r.hlc), fields: fields));
    }
    return out;
  }

  Future<int> _push() async {
    var sent = 0;
    while (true) {
      final rows = await (_db.select(_db.changeLog)
            ..orderBy([(c) => OrderingTerm.asc(c.seq)])
            ..limit(_batch))
          .get();
      if (rows.isEmpty) return sent;
      final changes = await outgoing(rows);
      if (changes.isNotEmpty) await backend.push(changes);
      sent += changes.length;
      // Only what was sent: anything logged meanwhile has a later seq.
      await (_db.delete(_db.changeLog)..where((c) => c.seq.isSmallerOrEqualValue(rows.last.seq))).go();
    }
  }

  String get _cursorKey => 'pull:${backend.id}';

  Future<(int, int)> _pull() async {
    var received = 0, applied = 0;
    var cursor = (await (_db.select(_db.syncState)..where((s) => s.key.equals(_cursorKey))).getSingleOrNull())?.value;
    while (true) {
      final page = await backend.pull(cursor, limit: _batch);
      final took = <Change>[];
      await _db.transaction(() async {
        for (final c in page.changes) {
          try {
            clock.observe(c.hlc);
          } on ClockDriftException {
            // Another device's clock is far ahead: still merge its change
            // (it sorts by its own time), but don't follow that clock.
          }
          if (await _records.apply(c)) {
            applied++;
            if (c.device != clock.deviceId) took.add(c);
          }
        }
        if (page.cursor case final next?) {
          await _db.into(_db.syncState).insertOnConflictUpdate(SyncStateCompanion.insert(key: _cursorKey, value: next));
        }
      });
      took.forEach(_arrived.add);
      received += page.changes.length;
      cursor = page.cursor;
      if (!page.more) return (received, applied);
    }
  }
}
