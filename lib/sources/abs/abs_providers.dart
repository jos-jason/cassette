import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../domain/models.dart';
import '../../providers.dart';
import 'abs_client.dart';
import 'abs_downloads.dart';
import 'abs_playback.dart';
import 'abs_models.dart';
import 'abs_store.dart';

/// Server errors are shown with a way to act on them (sign in, try
/// again), so Riverpod's own retrying is off: waiting on a failed client
/// would otherwise not end until its retries ran out.
Duration? _noRetry(int count, Object error) => null;

/// The keychain; replaced with [MemoryTokenVault] in tests.
final tokenVaultProvider = Provider<TokenVault>((ref) => SecureTokenVault());

/// Kept next to the library folders, in Application Support.
final absCacheProvider = Provider<AbsCache>(
  (ref) => AbsCache(Directory(p.join(ref.watch(fileStoreProvider).root.path, 'Servers'))),
);

/// The Audiobookshelf servers signed in to.
class AbsServersNotifier extends Notifier<List<AbsServer>> {
  AbsServerList get _list => AbsServerList(ref.read(settingsProvider).prefs);

  @override
  List<AbsServer> build() => _list.load();

  /// Signs in and adds the server, or with [replacing] signs in again to
  /// one already added (keeping its ID, so its books and cache stay).
  Future<AbsServer> signIn(String address, String username, String password, {AbsServer? replacing}) async {
    final (server, tokens) = await AbsClient.signIn(address, username, password, id: replacing?.id);
    await ref.read(tokenVaultProvider).write(server.id, tokens);
    state = [
      for (final s in state)
        if (s.id != server.id) s,
      server,
    ];
    // Its client follows its entry, so it picks up the new tokens.
    await _list.save(state);
    return server;
  }

  /// Records what the account may do now, when it changed.
  Future<void> updatePermission(String serverId, {required bool canDownload}) async {
    final s = state.where((s) => s.id == serverId).firstOrNull;
    if (s == null || s.canDownload == canDownload) return;
    state = [for (final x in state) x.id == serverId ? x.copyWith(canDownload: canDownload) : x];
    await _list.save(state);
  }

  /// Signs out: tells the server, forgets the tokens and everything
  /// saved from it. Nothing on the server changes.
  Future<void> remove(String serverId) async {
    try {
      final client = await ref.read(absClientProvider(serverId).future);
      await client.signOut();
    } catch (_) {}
    await ref.read(tokenVaultProvider).delete(serverId);
    await ref.read(absCacheProvider).clear(serverId);
    // Its books, and their downloads, leave this device.
    final repo = ref.read(libraryRepositoryProvider);
    for (final b in await repo.watchBooks().first) {
      if (b.serverId != serverId) continue;
      ref.read(absDownloadsProvider).cancel(b.id);
      await ref.read(playbackControllerProvider).closeIfCurrent(b.id);
      await repo.deleteBook(b.id);
      await ref.read(fileStoreProvider).deleteBookAudio(b.id);
    }
    state = [for (final s in state) if (s.id != serverId) s];
    await _list.save(state);
    if (ref.read(librarySourceProvider)?.serverId == serverId) ref.read(librarySourceProvider.notifier).set(null);
  }
}

final absServersProvider = NotifierProvider<AbsServersNotifier, List<AbsServer>>(AbsServersNotifier.new);

/// One server's entry; rebuilds what watches it only when that entry
/// changes (signing in again replaces it).
AbsServer? _server(Ref ref, String serverId) =>
    ref.watch(absServersProvider.select((list) => list.where((s) => s.id == serverId).firstOrNull));

/// A client for one server, with its tokens from the keychain. Fails with
/// [AbsAuthException] when there are none (sign in again).
final absClientProvider = FutureProvider.family<AbsClient, String>(retry: _noRetry, (ref, serverId) async {
  final server = _server(ref, serverId);
  if (server == null) throw const AbsException('That server was removed.');
  final vault = ref.read(tokenVaultProvider);
  final tokens = await vault.read(serverId);
  if (tokens == null) throw AbsAuthException('Sign in to ${server.displayName} again.');
  final client = AbsClient(server, tokens, onTokens: (t) => vault.write(serverId, t));
  ref.onDispose(client.close);
  return client;
});

/// Downloads of server books (slice 3 of Phase 6).
final absDownloadsProvider = Provider<AbsDownloads>((ref) {
  final downloads = AbsDownloads(
    repo: ref.watch(libraryRepositoryProvider),
    store: ref.watch(fileStoreProvider),
    client: (serverId) => ref.read(absClientProvider(serverId).future),
    wifiOnly: () => ref.read(settingsProvider).downloadOnWifiOnly,
  );
  ref.onDispose(downloads.progress.dispose);
  return downloads;
});

/// Space used by downloads, by server ID.
final absUsedSpaceProvider = FutureProvider.autoDispose<Map<String, int>>((ref) {
  ref.watch(booksProvider);
  ref.watch(bookFilesProvider);
  return AbsDownloads.usedSpace(ref.watch(libraryRepositoryProvider));
});

/// Something read from a server: what was saved last time first, then
/// what the server says now. [error] is set when the server couldn't be
/// asked; [value] is then still the saved copy, if there is one.
class AbsLoad<T> {
  const AbsLoad({this.value, this.error, this.loading = false});
  final T? value;
  final Object? error;

  /// Still asking the server.
  final bool loading;
}

Stream<AbsLoad<T>> _savedThenFresh<T>(Future<T?> Function() saved, Future<T> Function() fresh, Future<void> Function(T) save) async* {
  final old = await saved();
  yield AbsLoad(value: old, loading: true);
  final T now;
  try {
    now = await fresh();
  } catch (e) {
    yield AbsLoad(value: old, error: e);
    return;
  }
  // Saved before it's shown, so it's there next time even if nobody
  // keeps listening; a cache that can't be written isn't worth an error.
  try {
    await save(now);
  } catch (_) {}
  yield AbsLoad(value: now);
}

/// A server's book libraries.
final absLibrariesProvider = StreamProvider.family<AbsLoad<List<AbsLibrary>>, String>(retry: _noRetry, (ref, serverId) {
  final cache = ref.watch(absCacheProvider);
  final client = ref.watch(absClientProvider(serverId).future);
  client.ignore(); // awaited later; an error then is handled there
  return _savedThenFresh(
    () => cache.libraries(serverId),
    () async {
      final c = await client;
      final libraries = await c.libraries();
      // Whether downloading is allowed can change on the server.
      try {
        final allowed = await c.canDownload();
        Future.microtask(() => ref.read(absServersProvider.notifier).updatePermission(serverId, canDownload: allowed));
      } catch (_) {}
      return libraries;
    },
    (v) => cache.saveLibraries(serverId, v),
  );
});

/// The books in one library of a server: (server ID, library ID).
final absBooksProvider = StreamProvider.family<AbsLoad<List<AbsBook>>, (String, String)>(retry: _noRetry, (ref, key) {
  final (serverId, libraryId) = key;
  final cache = ref.watch(absCacheProvider);
  final index = ref.watch(absBookIndexProvider);
  final client = ref.watch(absClientProvider(serverId).future);
  client.ignore(); // awaited later; an error then is handled there
  final repo = ref.watch(libraryRepositoryProvider);
  return _savedThenFresh(
    () => cache.books(serverId, libraryId),
    () async {
      final books = await (await client).allBooks(libraryId);
      // The books started from here follow the server's changes.
      try {
        await followServerBooks(repo, serverId, books);
      } catch (_) {}
      return books;
    },
    (v) => cache.saveBooks(serverId, libraryId, v),
  ).map((load) {
    for (final b in load.value ?? const <AbsBook>[]) {
      index[serverBookId(serverId, b.id)] = b;
    }
    return load;
  });
});

/// Every server book seen while the app runs, by its [serverBookId]; how
/// a [Book] shown for one finds its cover and details.
final absBookIndexProvider = Provider<Map<String, AbsBook>>((ref) => {});

/// A server book's cover, fetched once per version of the book and kept.
/// Key: (server ID, item ID, updated ms).
final absCoverProvider = FutureProvider.family<File?, (String, String, int)>(retry: _noRetry, (ref, key) async {
  ref.keepAlive();
  final (serverId, itemId, updatedMs) = key;
  final cache = ref.watch(absCacheProvider);
  final client = ref.watch(absClientProvider(serverId).future);
  client.ignore(); // awaited later; an error then is handled there
  final file = cache.coverFile(serverId, itemId, updatedMs);
  if (await file.exists()) return file;
  try {
    final bytes = await (await client).cover(itemId);
    return bytes == null ? null : await cache.saveCover(serverId, itemId, updatedMs, bytes);
  } catch (_) {
    return null;
  }
});

/// A server book with its description (and the rest) fetched in full.
final absBookDetailsProvider = FutureProvider.autoDispose.family<AbsBook, (String, String)>(retry: _noRetry, (ref, key) async {
  final (serverId, itemId) = key;
  final client = ref.watch(absClientProvider(serverId).future);
  client.ignore(); // awaited later; an error then is handled there
  return (await client).book(itemId);
});

// MARK: Server books shown as books

/// IDs of server books shown in the library (not stored): `abs:<server>:<item>`.
String serverBookId(String serverId, String itemId) => 'abs:$serverId:$itemId';

/// (server ID, item ID) for a [serverBookId], else null.
(String, String)? parseServerBookId(String id) {
  if (!id.startsWith('abs:')) return null;
  final parts = id.split(':');
  return parts.length == 3 ? (parts[1], parts[2]) : null;
}

/// A server book in the shape the library's lists and spines show.
Book bookFromServer(String serverId, AbsBook b) => Book(
      id: serverBookId(serverId, b.id),
      title: b.title,
      subtitle: b.subtitle,
      author: b.author,
      series: b.series,
      bookNumber: b.seriesNumber,
      genre: b.genres.firstOrNull ?? '',
      duration: b.duration,
      dateAdded: b.addedAt,
      // "Recent" on a server means recently added there.
      lastInteracted: b.addedAt,
      audioStatus: AudioStatus.remoteOnly,
    );

// MARK: Which library is shown

class LibrarySource {
  const LibrarySource(this.serverId, this.libraryId);
  final String serverId;
  final String libraryId;

  static LibrarySource? parse(String? s) {
    final parts = s?.split('/');
    return parts != null && parts.length == 2 ? LibrarySource(parts[0], parts[1]) : null;
  }

  @override
  String toString() => '$serverId/$libraryId';

  @override
  bool operator ==(Object other) => other is LibrarySource && other.serverId == serverId && other.libraryId == libraryId;
  @override
  int get hashCode => Object.hash(serverId, libraryId);
}

/// Null: the books on this device. Remembered between launches.
class LibrarySourceNotifier extends Notifier<LibrarySource?> {
  @override
  LibrarySource? build() {
    final source = LibrarySource.parse(ref.read(settingsProvider).librarySource);
    // A server signed out of elsewhere falls back to this device.
    return source != null && ref.read(absServersProvider).any((s) => s.id == source.serverId) ? source : null;
  }

  void set(LibrarySource? source) {
    ref.read(settingsProvider).librarySource = source?.toString();
    state = source;
  }
}

final librarySourceProvider = NotifierProvider<LibrarySourceNotifier, LibrarySource?>(LibrarySourceNotifier.new);
