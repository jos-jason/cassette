import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart' show Color, Size;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'data/database.dart';
import 'data/file_store.dart';
import 'data/library_repository.dart';
import 'data/settings.dart';
import 'domain/collections.dart';
import 'domain/models.dart';
import 'domain/sorting.dart';
import 'library/casset/casset_export.dart';
import 'library/casset/casset_import.dart';
import 'library/importer.dart';
import 'library/legacy/legacy_library.dart';
import 'library/legacy/legacy_migration.dart';
import 'library/relink.dart';
import 'playback/audio_handler.dart';
import 'playback/playback_controller.dart';
import 'sources/abs/abs_playback.dart';
import 'sources/abs/abs_providers.dart';
import 'sync/engine/clock.dart';
import 'ui/cassette/cover_colors.dart';
import 'ui/cassette/cover_images.dart';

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

final cassetImporterProvider = Provider<CassetImporter>(
  (ref) => CassetImporter(ref.watch(libraryRepositoryProvider), ref.watch(fileStoreProvider)),
);

/// What the Swift app left behind, when this app was just installed over
/// it (read in `main`); null otherwise.
final legacySnapshotProvider = Provider<LegacySnapshot?>((ref) => null);

final legacyMigrationProvider = Provider<LegacyMigration>(
  (ref) => LegacyMigration(ref.watch(cassetImporterProvider), ref.watch(settingsProvider)),
);

final cassetExporterProvider = Provider<CassetExporter>(
  (ref) => CassetExporter(ref.watch(libraryRepositoryProvider), ref.watch(fileStoreProvider)),
);

/// Each book's pictures, by book id.
final artProvider = StreamProvider<Map<String, List<BookArt>>>(
  (ref) => ref.watch(libraryRepositoryProvider).watchArt(),
);

/// The picture to show for a book: a user-chosen cover over the one found
/// at import.
final coverFileProvider = Provider.family<File?, String>((ref, bookId) {
  // A book on an Audiobookshelf server: its cover from there.
  if (parseServerBookId(bookId) case (final serverId, final itemId)) {
    final b = ref.watch(absBookIndexProvider)[bookId];
    if (b == null || !b.hasCover) return null;
    return ref.watch(absCoverProvider((serverId, itemId, b.updatedAt.millisecondsSinceEpoch))).value;
  }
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
    server: AbsServerPlayback(
      client: (serverId) => ref.read(absClientProvider(serverId).future),
      deviceId: ref.watch(settingsProvider).deviceId,
      clientVersion: '2.0.0',
      prefs: ref.watch(settingsProvider).prefs,
    ),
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

/// How the library looks: cassette spines or the plain list, and how
/// bright spine colors taken from covers are.
class LibraryLook {
  const LibraryLook({required this.simple, required this.intensity});
  final bool simple;
  final double intensity;
}

class LibraryLookNotifier extends Notifier<LibraryLook> {
  @override
  LibraryLook build() {
    final s = ref.watch(settingsProvider);
    return LibraryLook(simple: s.useSimpleLibrary, intensity: s.colorIntensity);
  }

  void setSimple(bool v) {
    ref.read(settingsProvider).useSimpleLibrary = v;
    state = LibraryLook(simple: v, intensity: state.intensity);
  }

  void setIntensity(double v) {
    ref.read(settingsProvider).colorIntensity = v;
    state = LibraryLook(simple: state.simple, intensity: v);
  }
}

final libraryLookProvider = NotifierProvider<LibraryLookNotifier, LibraryLook>(LibraryLookNotifier.new);

/// A book's box art (cassette spine image), if it has one.
final boxArtFileProvider = Provider.family<File?, String>((ref, bookId) {
  final art = ref.watch(artProvider).value?[bookId] ?? const [];
  final a = art.where((a) => a.kind == ArtKind.boxArt && a.localPath != null).firstOrNull;
  return a == null ? null : ref.watch(fileStoreProvider).artFile(a.localPath!);
});

/// Spine colors from a book's cover, at the chosen intensity. Kept
/// while the app runs, since the same few books scroll by again and again.
final coverColorsProvider = FutureProvider.family<CoverColors, String>((ref, bookId) async {
  ref.keepAlive();
  final cover = ref.watch(coverFileProvider(bookId));
  final intensity = ref.watch(libraryLookProvider.select((l) => l.intensity));
  if (cover == null || !await cover.exists()) return CoverColors.fallback;
  try {
    return await coverColorsFromFile(cover, intensity: intensity);
  } catch (_) {
    return CoverColors.fallback;
  }
});

/// A book's cover blurred to fill [size] (the cassette 310×170, the
/// cover view 330×330), drawn once and kept while it's shown.
final blurredCoverProvider = FutureProvider.autoDispose.family<ui.Image?, (String, Size)>((ref, key) async {
  final (bookId, size) = key;
  final cover = ref.watch(coverFileProvider(bookId));
  if (cover == null || !await cover.exists()) return null;
  try {
    final image = await renderBlurredCover(cover, size);
    ref.onDispose(image.dispose);
    return image;
  } catch (_) {
    return null;
  }
});

/// The Bold cassette's color: the middle of the cover.
final coverCenterColorProvider = FutureProvider.family<Color?, String>((ref, bookId) async {
  ref.keepAlive();
  final cover = ref.watch(coverFileProvider(bookId));
  if (cover == null || !await cover.exists()) return null;
  try {
    return await coverCenterColor(cover);
  } catch (_) {
    return null;
  }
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

/// Every book's files, by book ID.
final bookFilesProvider = StreamProvider<Map<String, List<BookFile>>>(
  (ref) => ref.watch(libraryRepositoryProvider).watchAllBookFiles(),
);

final audioCheckerProvider = Provider<AudioChecker>((ref) => AudioChecker(ref.watch(fileStoreProvider)));

/// IDs of the books whose audio isn't on this device. Checked again when
/// books or files change, when the app comes back to the front, and when
/// a book turns out to be missing as it's opened (all by invalidating).
final missingBooksProvider = FutureProvider<Set<String>>((ref) async {
  final books = await ref.watch(booksProvider.future);
  final files = await ref.watch(bookFilesProvider.future);
  return ref.watch(audioCheckerProvider).missing(books, files);
});

/// Whether one book's audio is missing (false until checked).
final isMissingProvider = Provider.family<bool, String>(
  (ref, bookId) => ref.watch(missingBooksProvider.select((v) => v.value?.contains(bookId) ?? false)),
);

/// The missing books with their file records, for relinking.
Future<List<MissingBook>> missingBooks(WidgetRef ref) async {
  final ids = await ref.read(missingBooksProvider.future);
  final books = await ref.read(booksProvider.future);
  final files = await ref.read(bookFilesProvider.future);
  return [
    for (final b in books)
      if (ids.contains(b.id)) MissingBook(b, files[b.id] ?? const []),
  ];
}

final relinkerProvider = Provider<Relinker>(
  (ref) => Relinker(ref.watch(libraryRepositoryProvider), ref.watch(fileStoreProvider)),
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

class OnlyDownloadedNotifier extends Notifier<bool> {
  @override
  bool build() => ref.watch(settingsProvider).onlyDownloaded;

  void set(bool value) {
    ref.read(settingsProvider).onlyDownloaded = value;
    state = value;
  }
}

/// Whether the library hides books whose audio isn't on this device.
final onlyDownloadedProvider = NotifierProvider<OnlyDownloadedNotifier, bool>(OnlyDownloadedNotifier.new);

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
