import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'data/database.dart';
import 'data/file_store.dart';
import 'data/library_repository.dart';
import 'data/settings.dart';
import 'domain/collections.dart';
import 'domain/models.dart';
import 'domain/sorting.dart';
import 'library/importer.dart';
import 'playback/audio_handler.dart';
import 'playback/playback_controller.dart';
import 'sync/engine/clock.dart';

/// Loaded in `main` before the app starts, then injected with an override.
final settingsProvider = Provider<Settings>((ref) => throw UnimplementedError('override in main'));

/// Created in `main` (audio_service must start before the UI).
final audioHandlerProvider =
    Provider<CassetteAudioHandler>((ref) => throw UnimplementedError('override in main'));

/// The app's audio and art folders, rooted in Application Support (made
/// in `main`, since finding the folder is asynchronous).
final fileStoreProvider = Provider<FileStore>((ref) => throw UnimplementedError('override in main'));

final importerProvider = Provider<Importer>(
  (ref) => Importer(ref.watch(libraryRepositoryProvider), ref.watch(fileStoreProvider)),
);

/// Each book's pictures, by book id.
final artProvider = StreamProvider<Map<String, List<BookArt>>>(
  (ref) => ref.watch(libraryRepositoryProvider).watchArt(),
);

/// The picture to show for a book: a user-chosen cover over the one found
/// at import.
final coverFileProvider = Provider.family<File?, String>((ref, bookId) {
  final art = ref.watch(artProvider).value?[bookId] ?? const [];
  for (final kind in [ArtKind.cover, ArtKind.embedded]) {
    for (final a in art) {
      if (a.kind == kind && a.localPath != null) return ref.watch(fileStoreProvider).artFile(a.localPath!);
    }
  }
  return null;
});

final playbackControllerProvider = Provider<PlaybackController>((ref) {
  final controller = PlaybackController(
    handler: ref.watch(audioHandlerProvider),
    repo: ref.watch(libraryRepositoryProvider),
    store: ref.watch(fileStoreProvider),
    settings: ref.watch(settingsProvider),
  );
  ref.onDispose(controller.dispose);
  return controller;
});

/// The book in the player (for the mini player bar).
final nowPlayingProvider = StreamProvider<Book?>((ref) async* {
  final controller = ref.watch(playbackControllerProvider);
  yield controller.currentBook;
  yield* controller.currentBookStream;
});

/// The playing book's bookmarks, by time.
final currentBookmarksProvider = StreamProvider<List<Bookmark>>((ref) {
  final book = ref.watch(nowPlayingProvider).value;
  return book == null ? Stream.value(const []) : ref.watch(libraryRepositoryProvider).watchBookmarks(book.id);
});

/// Removes a book from the library and deletes its copied audio.
Future<void> removeBook(WidgetRef ref, String bookId) async {
  await ref.read(playbackControllerProvider).closeIfCurrent(bookId);
  await ref.read(libraryRepositoryProvider).deleteBook(bookId);
  await ref.read(fileStoreProvider).deleteBookAudio(bookId);
}

final databaseProvider = Provider<CassetteDatabase>((ref) {
  final db = CassetteDatabase();
  ref.onDispose(db.close);
  return db;
});

final syncClockProvider = Provider<SyncClock>(
  (ref) => SyncClock(ref.watch(settingsProvider).deviceId),
);

final libraryRepositoryProvider = Provider<LibraryRepository>(
  (ref) => LibraryRepository(ref.watch(databaseProvider), ref.watch(syncClockProvider)),
);

final booksProvider = StreamProvider<List<Book>>(
  (ref) => ref.watch(libraryRepositoryProvider).watchBooks(),
);

class SortOptionNotifier extends Notifier<BookSortOption> {
  @override
  BookSortOption build() => ref.watch(settingsProvider).sortOption;

  void set(BookSortOption option) {
    ref.read(settingsProvider).sortOption = option;
    state = option;
  }
}

final sortOptionProvider =
    NotifierProvider<SortOptionNotifier, BookSortOption>(SortOptionNotifier.new);

class AppearanceNotifier extends Notifier<AppAppearance> {
  @override
  AppAppearance build() => ref.watch(settingsProvider).appearance;

  void set(AppAppearance appearance) {
    ref.read(settingsProvider).appearance = appearance;
    state = appearance;
  }
}

final appearanceProvider =
    NotifierProvider<AppearanceNotifier, AppAppearance>(AppearanceNotifier.new);

/// The library in the chosen sort order.
final sortedBooksProvider = Provider<AsyncValue<List<Book>>>((ref) {
  final option = ref.watch(sortOptionProvider);
  return ref.watch(booksProvider).whenData((books) => sortBooks(books, option));
});

/// The user's own collections, by name.
final manualCollectionsProvider = StreamProvider<List<BookGroup>>(
  (ref) => ref.watch(libraryRepositoryProvider).watchGroups(),
);

final autoCollectionsProvider = Provider<List<BookGroup>>((ref) {
  final books = ref.watch(booksProvider).value ?? const [];
  return autoCollections(books);
});
