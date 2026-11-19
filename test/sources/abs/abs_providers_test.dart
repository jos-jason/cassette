import 'dart:io';

import 'package:cassette/data/database.dart';
import 'package:cassette/data/file_store.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/data/settings.dart';
import 'package:cassette/providers.dart';
import 'package:cassette/sources/abs/abs_client.dart';
import 'package:cassette/sources/abs/abs_models.dart';
import 'package:cassette/sources/abs/abs_playback.dart';
import 'package:cassette/sources/abs/abs_providers.dart';
import 'package:cassette/sources/abs/abs_store.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cassette/sync/engine/clock.dart';

import 'abs_test.dart' show FakeAbs;

void main() {
  late Directory tmp;
  late FakeAbs fake;
  late MemoryTokenVault vault;
  late ProviderContainer container;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('abs_providers');
    fake = FakeAbs(bookCount: 3);
    await fake.start();
    vault = MemoryTokenVault();
    SharedPreferences.setMockInitialValues({});
    final settings = Settings(await SharedPreferences.getInstance());
    container = ProviderContainer(overrides: [
      settingsProvider.overrideWithValue(settings),
      fileStoreProvider.overrideWithValue(FileStore(tmp)),
      tokenVaultProvider.overrideWithValue(vault),
      databaseProvider.overrideWith((ref) {
        final db = CassetteDatabase(NativeDatabase.memory());
        ref.onDispose(db.close);
        return db;
      }),
    ]);
  });
  tearDown(() async {
    container.dispose();
    await fake.stop();
    await tmp.delete(recursive: true);
  });

  Future<List<AbsLoad<List<AbsBook>>>> loads((String, String) key) async {
    final seen = <AbsLoad<List<AbsBook>>>[];
    // While reloading, Riverpod still offers the previous value; only
    // what this load gives counts.
    final sub = container.listen(absBooksProvider(key), (_, next) {
      if (!next.isLoading && next.value != null) seen.add(next.value!);
    }, fireImmediately: true);
    for (var i = 0; i < 100 && (seen.isEmpty || seen.last.loading); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    sub.close();
    return seen;
  }

  test('signing in, a shelf saved then fresh, the saved one when the server is off, and signing out', () async {
    final server = await container.read(absServersProvider.notifier).signIn(fake.url, 'reader', 'secret');
    expect(container.read(absServersProvider).single.id, server.id);
    expect(vault.tokens[server.id]!.access, fake.access);

    // First time: nothing saved, then the server's books.
    var seen = await loads((server.id, 'lib'));
    expect(seen.first.value, isNull);
    expect(seen.last.value!.map((b) => b.title), ['Book 0', 'Book 1', 'Book 2']);
    expect(seen.last.error, isNull);

    // Shown as books, with the cover fetched once and kept.
    final id = serverBookId(server.id, 'book-0');
    expect(container.read(absBookIndexProvider)[id]!.title, 'Book 0');
    final cover = await container.read(absCoverProvider((server.id, 'book-0', container.read(absBookIndexProvider)[id]!.updatedAt.millisecondsSinceEpoch)).future);
    expect(cover!.readAsBytesSync(), [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);
    final book = bookFromServer(server.id, container.read(absBookIndexProvider)[id]!);
    expect((book.series, book.bookNumber), ('Keepers', '1'));
    expect(parseServerBookId(book.id), (server.id, 'book-0'));

    // The server goes away: the saved shelf, and why it's not fresh.
    await fake.stop();
    container.invalidate(absBooksProvider((server.id, 'lib')));
    seen = await loads((server.id, 'lib'));
    expect(seen.first.value!.map((b) => b.title), ['Book 0', 'Book 1', 'Book 2']);
    expect(seen.last.value!.length, 3);
    expect(seen.last.error, isA<AbsUnreachableException>());

    // Choosing its library is remembered; signing out forgets all of it.
    container.read(librarySourceProvider.notifier).set(LibrarySource(server.id, 'lib'));
    expect(container.read(settingsProvider).librarySource, '${server.id}/lib');
    await container.read(absServersProvider.notifier).remove(server.id);
    expect(container.read(absServersProvider), isEmpty);
    expect(vault.tokens, isEmpty);
    expect(container.read(librarySourceProvider), isNull);
    expect(Directory(p.join(tmp.path, 'Servers', server.id)).existsSync(), isFalse);
  });

  test('a server whose tokens are gone asks to sign in again', () async {
    final server = await container.read(absServersProvider.notifier).signIn(fake.url, 'reader', 'secret');
    vault.tokens.clear();
    container.invalidate(absClientProvider(server.id));
    final seen = await loads((server.id, 'lib'));
    expect(seen.last.error, isA<AbsAuthException>());
  });

  test('starting a server book puts it in the library once, with its cover', () async {
    final server = await container.read(absServersProvider.notifier).signIn(fake.url, 'reader', 'secret');
    final client = await container.read(absClientProvider(server.id).future);
    final b = (await client.allBooks('lib')).first;
    final db = CassetteDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db, SyncClock('t'));
    final store = FileStore(tmp);
    final first = await serverBookInLibrary(repo, store, client, server.id, b);
    final again = await serverBookInLibrary(repo, store, client, server.id, b);
    expect(again.id, first.id);
    expect((first.serverId, first.serverItemId, first.audioStatus), (server.id, 'book-0', AudioStatus.remoteOnly));
    expect((first.series, first.bookNumber), ('Keepers', '1'));
    final saved = (await repo.getBook(first.id))!;
    expect(saved.isFromServer, isTrue);
    expect((await repo.getArt(first.id)).single.kind, ArtKind.embedded);
  });
}
