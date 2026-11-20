import 'package:cassette/data/database.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/sync/engine/backend.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:cassette/sync/engine/entities.dart';
import 'package:cassette/sync/engine/sync_engine.dart';
import 'package:drift/native.dart';

/// One device in a test: its own database, clock and engine, sharing a
/// backend with the others. Its wall clock is [skew] off the test's.
class Device {
  Device(this.name, this.backend, {this.skew = Duration.zero, required DateTime Function() now, CassetteDatabase? db})
      : db = db ?? CassetteDatabase(NativeDatabase.memory()) {
    clock = SyncClock(name, now: () => now().add(skew));
    repo = LibraryRepository(this.db, clock);
    engine = SyncEngine(db: this.db, repo: repo, clock: clock, backend: backend);
  }

  final String name;
  final SyncBackend backend;
  final Duration skew;
  final CassetteDatabase db;
  late final SyncClock clock;
  late final LibraryRepository repo;
  late final SyncEngine engine;

  Future<SyncReport> sync() => engine.sync();

  Future<void> close() => db.close();

  /// Everything that syncs and isn't deleted, as text, for comparing
  /// devices: each entity's live records with their synced fields.
  Future<Map<String, List<String>>> synced() => dumpSynced(db);
}

Future<Map<String, List<String>>> dumpSynced(CassetteDatabase db) async {
  final out = <String, List<String>>{};
  for (final e in syncEntities) {
    final cols = [...e.keyColumns, for (final f in e.fields) f.column].map((c) => '"$c"').join(', ');
    final rows = await db.customSelect('SELECT $cols FROM "${e.table}" WHERE deleted = 0 ORDER BY ${e.keyColumns.map((c) => '"$c"').join(', ')}').get();
    out[e.name] = [for (final r in rows) r.data.toString()];
  }
  return out;
}

Book book(String id, {String title = 'Dune', String author = 'Frank Herbert', String? serverId, String? serverItemId}) => Book(
      id: id,
      title: title,
      author: author,
      duration: const Duration(hours: 21),
      dateAdded: DateTime.utc(2026, 1, 1),
      lastInteracted: DateTime.utc(2026, 1, 2),
      serverId: serverId,
      serverItemId: serverItemId,
    );
