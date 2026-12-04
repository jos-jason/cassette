import 'package:cassette/data/database.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/data/settings.dart';
import 'package:cassette/platform/native_files.dart';
import 'package:cassette/providers.dart';
import 'package:cassette/sync/engine/folder_backend.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:cassette/sync/sync_providers.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Stands in for the system's folder access (iOS Files, macOS sandbox).
class FakeNative implements NativeFiles {
  final opened = <String>[];
  var closed = 0;
  var lost = false;
  String pathNow = '/private/var/mobile/iCloud/Cassette Sync';
  String? freshBookmark;

  @override
  bool get picksSyncFolder => true;

  @override
  Future<ResolvedBookmark> openSyncFolder(String bookmark) async {
    opened.add(bookmark);
    if (lost) throw const SyncFolderAccessLost('gone');
    return ResolvedBookmark(pathNow, accessible: true, refreshed: freshBookmark);
  }

  @override
  Future<void> closeSyncFolder([String? folder]) async => closed++;

  @override
  Future<void> ensureLocal(String path) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Settings settings;
  late CassetteDatabase db;
  late FakeNative native;
  late ProviderContainer container;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    settings = await Settings.load();
    db = CassetteDatabase(NativeDatabase.memory());
    native = FakeNative();
    container = ProviderContainer(overrides: [
      settingsProvider.overrideWithValue(settings),
      libraryRepositoryProvider.overrideWithValue(LibraryRepository(db, SyncClock('d'))),
      nativeFilesProvider.overrideWithValue(native),
    ]);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  test('a chosen folder keeps its bookmark and name, and is asked for again at launch', () async {
    await container.read(syncFolderProvider.notifier).set('/a/b', bookmark: 'BM1', name: 'Cassette Sync');
    expect(settings.syncFolderBookmark, 'BM1');
    expect(settings.syncFolderName, 'Cassette Sync');

    // A restart: nothing in memory, only settings.
    native.pathNow = '/moved/b';
    native.freshBookmark = 'BM2';
    final again = ProviderContainer(overrides: [
      settingsProvider.overrideWithValue(settings),
      libraryRepositoryProvider.overrideWithValue(LibraryRepository(db, SyncClock('d'))),
      nativeFilesProvider.overrideWithValue(native),
    ]);
    addTearDown(again.dispose);
    await again.read(syncFolderProvider.notifier).restoreAccess();
    expect(native.opened, ['BM1']);
    expect(again.read(syncFolderProvider), '/moved/b', reason: 'the path the system gives now');
    expect(settings.syncFolder, '/moved/b');
    expect(settings.syncFolderBookmark, 'BM2', reason: 'a stale bookmark is replaced');
  });

  test('a folder the system will not give back stays chosen, so sync can say so', () async {
    await container.read(syncFolderProvider.notifier).set('/a/b', bookmark: 'BM1', name: 'x');
    native.lost = true;
    await container.read(syncFolderProvider.notifier).restoreAccess();
    expect(container.read(syncFolderProvider), '/a/b');
    expect(settings.syncFolderBookmark, 'BM1');
    final backend = container.read(syncBackendProvider);
    expect(backend, isA<FolderSyncBackend>());
    await expectLater(backend!.pull(null), throwsA(isA<SyncFolderMissing>()));
  });

  test('stopping closes the folder and forgets it; choosing another one replaces it', () async {
    final notifier = container.read(syncFolderProvider.notifier);
    await notifier.set('/a/b', bookmark: 'BM1', name: 'One');
    await notifier.set('/c/d', bookmark: 'BM3', name: 'Two');
    expect(settings.syncFolderBookmark, 'BM3');
    expect(settings.syncFolderName, 'Two');
    await notifier.set(null);
    expect(native.closed, 1);
    expect(settings.syncFolder, isNull);
    expect(settings.syncFolderBookmark, isNull);
    expect(settings.syncFolderName, isNull);
    await notifier.restoreAccess();
    expect(native.opened, isEmpty, reason: 'nothing to restore');
  });
}
