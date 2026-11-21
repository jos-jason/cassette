import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../sync/sync_screen.dart';
import '../../domain/models.dart';
import '../../domain/sorting.dart';
import '../../playback/spike/playback_spike_screen.dart';
import '../../providers.dart';
import '../../sources/abs/abs_providers.dart';
import '../cassette/spike/cassette_spike_screen.dart';
import 'book_tile.dart';
import 'cassette_spine.dart';
import 'import_flow.dart';
import 'relink_flow.dart';
import 'server_shelf.dart';

/// The Library tab: every book in the chosen sort order.
class LibraryScreen extends ConsumerWidget {
  const LibraryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final books = ref.watch(sortedBooksProvider);
    final sort = ref.watch(sortOptionProvider);
    final source = ref.watch(librarySourceProvider);
    final spines = !ref.watch(libraryLookProvider).simple;
    Widget list(List<Book> books) => _BookList(books: books, bySeries: sort == BookSortOption.series, spines: spines);

    return Scaffold(
      appBar: AppBar(
        title: const LibrarySourceButton(),
        actions: [
          const SyncProblemButton(),
          const _AddButton(),
          IconButton(
            tooltip: 'Playback spike',
            icon: const Icon(Icons.science_outlined),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => PlaybackSpikeScreen(handler: ref.read(audioHandlerProvider)),
            )),
          ),
          IconButton(
            tooltip: 'Cassette spike',
            icon: const Icon(Icons.album_outlined),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => const CassetteSpikeScreen(),
            )),
          ),
          PopupMenuButton<BookSortOption>(
            tooltip: 'Sort',
            icon: const Icon(Icons.sort),
            initialValue: sort,
            onSelected: ref.read(sortOptionProvider.notifier).set,
            itemBuilder: (_) => [
              for (final option in BookSortOption.values)
                PopupMenuItem(value: option, child: Text(option.displayName)),
            ],
          ),
          if (source == null && (books.value?.isNotEmpty ?? false)) _LibraryMenu(books: books.value!),
        ],
      ),
      body: source != null
          ? ServerShelf(key: ValueKey(source), source: source, builder: list)
          : books.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Could not load the library: $e')),
              data: (books) => books.isEmpty ? const _EmptyLibrary() : list(books),
            ),
    );
  }
}

/// The library's other actions.
class _LibraryMenu extends ConsumerWidget {
  const _LibraryMenu({required this.books});
  final List<Book> books;

  @override
  Widget build(BuildContext context, WidgetRef ref) => PopupMenuButton<void>(
        tooltip: 'More',
        itemBuilder: (_) => [
          PopupMenuItem(
            onTap: () {
              // iPad and macOS anchor the share sheet to the button.
              final box = context.findRenderObject() as RenderBox?;
              exportBooks(context, ref, books,
                  includeCollections: true, shareOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size);
            },
            child: const ListTile(leading: Icon(Icons.archive_outlined), title: Text('Export library…')),
          ),
          if (ref.read(missingBooksProvider).value?.isNotEmpty ?? false)
            PopupMenuItem(
              onTap: () => findMissingAudio(context, ref),
              child: const ListTile(leading: Icon(Icons.link), title: Text('Find missing audio…')),
            ),
        ],
      );
}

class _EmptyLibrary extends StatelessWidget {
  const _EmptyLibrary();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.library_music_outlined, size: 64, color: theme.colorScheme.outline),
          const SizedBox(height: 16),
          Text('Your library is empty', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text('Add M4B, M4A or MP3 audiobooks to get started.', style: theme.textTheme.bodyMedium),
          const SizedBox(height: 16),
          const _AddButton(filled: true),
        ],
      ),
    );
  }
}

class _AddButton extends ConsumerWidget {
  const _AddButton({this.filled = false});
  final bool filled;

  @override
  Widget build(BuildContext context, WidgetRef ref) => MenuAnchor(
        menuChildren: [
          MenuItemButton(
            leadingIcon: const Icon(Icons.audio_file_outlined),
            onPressed: () => startImport(context, ref, folder: false),
            child: const Text('Add files…'),
          ),
          MenuItemButton(
            leadingIcon: const Icon(Icons.folder_open_outlined),
            onPressed: () => startImport(context, ref, folder: true),
            child: const Text('Add a folder…'),
          ),
          const Divider(),
          MenuItemButton(
            leadingIcon: const Icon(Icons.unarchive_outlined),
            onPressed: () => pickExportToImport(context, ref),
            child: const Text('Import a Cassette export…'),
          ),
        ],
        builder: (_, menu, _) {
          void toggle() => menu.isOpen ? menu.close() : menu.open();
          return filled
              ? FilledButton.icon(onPressed: toggle, icon: const Icon(Icons.add), label: const Text('Add audiobooks'))
              : IconButton(onPressed: toggle, icon: const Icon(Icons.add), tooltip: 'Add audiobooks');
        },
      );
}

/// The library list. Sorted by series, books are grouped under their
/// series name, with books outside any series last (as in the Swift app).
class _BookList extends StatelessWidget {
  const _BookList({required this.books, required this.bySeries, required this.spines});
  final List<Book> books;
  final bool bySeries;

  /// Cassette spines (the Swift app's default) or the plain list.
  final bool spines;

  @override
  Widget build(BuildContext context) {
    final items = <Widget>[];
    final grouped = bySeries && books.any((b) => b.series.isNotEmpty);
    String? section;
    for (final book in books) {
      if (grouped && (section == null || book.series != section)) {
        section = book.series;
        items.add(_SectionHeader(book.series.isEmpty ? 'Not in a series' : book.series));
      }
      items.add(spines
          // Room above and to the right for the spine's depth lines.
          ? Padding(padding: const EdgeInsets.fromLTRB(20, 10, 28, 0), child: CassetteSpine(book: book))
          : BookTile(book: book));
    }
    return ListView(padding: EdgeInsets.only(bottom: spines ? 16 : 0), children: items);
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Text(text, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
    );
  }
}
