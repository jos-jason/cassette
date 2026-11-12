import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'data/database.dart';
import 'data/library_repository.dart';
import 'data/settings.dart';
import 'domain/collections.dart';
import 'domain/models.dart';
import 'domain/sorting.dart';
import 'playback/audio_handler.dart';
import 'sync/engine/clock.dart';

/// Loaded in `main` before the app starts, then injected with an override.
final settingsProvider = Provider<Settings>((ref) => throw UnimplementedError('override in main'));

/// Created in `main` (audio_service must start before the UI).
final audioHandlerProvider =
    Provider<CassetteAudioHandler>((ref) => throw UnimplementedError('override in main'));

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

final autoCollectionsProvider = Provider<List<BookGroup>>((ref) {
  final books = ref.watch(booksProvider).value ?? const [];
  return autoCollections(books);
});
