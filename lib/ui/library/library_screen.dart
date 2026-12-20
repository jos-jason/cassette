import 'package:flutter/cupertino.dart' show CupertinoIcons, CupertinoSearchTextField;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../sync/sync_screen.dart';
import '../../domain/models.dart';
import '../../domain/sorting.dart';
import '../../playback/spike/playback_spike_screen.dart';
import '../../providers.dart';
import '../../sources/abs/abs_providers.dart';
import '../cassette/spike/cassette_spike_screen.dart';
import '../common/cassette_icons.dart';
import '../common/ios_widgets.dart';
import '../theme.dart';
import 'book_tile.dart';
import 'export_selection.dart';
import 'cassette_spine.dart';
import '../../sync/sync_providers.dart';
import 'download_all.dart';
import 'import_flow.dart';
import 'relink_flow.dart';
import 'server_shelf.dart';

/// The Library tab: every book in the chosen sort order, with search
/// (by title or author, as in the Swift app).
class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  var _searching = false;
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _toggleSearch() => setState(() {
        _searching = !_searching;
        if (!_searching) _query.clear();
      });

  @override
  Widget build(BuildContext context) {
    final books = ref.watch(sortedBooksProvider);
    final sort = ref.watch(sortOptionProvider);
    final source = ref.watch(librarySourceProvider);
    final spines = !ref.watch(libraryLookProvider).simple;
    final query = _query.text.trim().toLowerCase();
    final onlyDownloaded = ref.watch(onlyDownloadedProvider);
    final missing = ref.watch(missingBooksProvider).value ?? const <String>{};
    Widget list(List<Book> all) {
      // The filter is about audio on this device, so it applies to the
      // library on this device, not to an Audiobookshelf shelf.
      final filtering = onlyDownloaded && source == null;
      final here = filtering ? [for (final b in all) if (!missing.contains(b.id)) b] : all;
      if (filtering && here.isEmpty && query.isEmpty) {
        return EmptyState(
          icon: const Icon(CupertinoIcons.arrow_down_circle, size: 48),
          title: 'No downloaded books',
          caption: 'None of your books has its audio on this device yet.',
          action: TextButton(onPressed: () => ref.read(onlyDownloadedProvider.notifier).set(false), child: const Text('Show all books')),
        );
      }
      final shown = query.isEmpty
          ? here
          : [for (final b in here) if (b.title.toLowerCase().contains(query) || b.author.toLowerCase().contains(query)) b];
      if (shown.isEmpty && query.isNotEmpty) {
        return const EmptyState(icon: Icon(CupertinoIcons.search, size: 48), title: 'No matches', caption: 'Nothing in the library has that in its title or author.');
      }
      return _BookList(books: shown, bySeries: sort == BookSortOption.series, spines: spines);
    }

    return LargeTitlePage(
      title: 'Library',
      largeTitle: const LibrarySourceButton(),
      grouped: !spines,
      actions: [
        const SyncProblemButton(),
        BarButton(
          tooltip: _searching ? 'Close search' : 'Search',
          icon: _searching ? CupertinoIcons.xmark : CupertinoIcons.search,
          onPressed: _toggleSearch,
        ),
        // The spike screens are developer tools, not part of the app's look.
        if (const bool.fromEnvironment('CASSETTE_SPIKES')) ...[
          BarButton(
            tooltip: 'Playback spike',
            icon: Icons.science_outlined,
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => PlaybackSpikeScreen(handler: ref.read(audioHandlerProvider)),
            )),
          ),
          BarButton(
            tooltip: 'Cassette spike',
            icon: Icons.album_outlined,
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const CassetteSpikeScreen())),
          ),
        ],
        BarCapsule(children: [
          SizedBox(
            width: 44,
            height: 38,
            child: PopupMenuButton<Object>(
              tooltip: 'Sort and filter',
              padding: EdgeInsets.zero,
              icon: Icon(onlyDownloaded && source == null ? CupertinoIcons.arrow_down_circle_fill : CupertinoIcons.arrow_up_arrow_down, size: 20),
              position: PopupMenuPosition.under,
              onSelected: (value) {
                if (value is BookSortOption) {
                  ref.read(sortOptionProvider.notifier).set(value);
                } else {
                  ref.read(onlyDownloadedProvider.notifier).set(!onlyDownloaded);
                }
              },
              itemBuilder: (_) => [
                for (final option in BookSortOption.values)
                  PopupMenuItem<Object>(
                    value: option,
                    child: Row(children: [
                      Expanded(child: Text(option.displayName)),
                      const SizedBox(width: 16),
                      Icon(CupertinoIcons.checkmark_alt, size: 18, color: option == sort ? null : Colors.transparent),
                    ]),
                  ),
                if (source == null) ...[
                  const PopupMenuDivider(),
                  PopupMenuItem<Object>(
                    value: 'only-downloaded',
                    child: Row(children: [
                      const Expanded(child: Text('Only downloaded books')),
                      const SizedBox(width: 16),
                      Icon(CupertinoIcons.checkmark_alt, size: 18, color: onlyDownloaded ? null : Colors.transparent),
                    ]),
                  ),
                ],
              ],
            ),
          ),
          const _AddButton(),
        ]),
      ],
      body: Column(
        children: [
          if (_searching)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: CupertinoSearchTextField(
                      controller: _query,
                      autofocus: true,
                      placeholder: 'Search by title or author',
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  TextButton(onPressed: _toggleSearch, child: const Text('Cancel')),
                ],
              ),
            ),
          Expanded(
            child: source != null
                ? ServerShelf(key: ValueKey(source), source: source, builder: list)
                : books.when(
                    loading: () => const Center(child: CircularProgressIndicator()),
                    error: (e, _) => Center(child: Text('Could not load the library: $e')),
                    data: (books) => books.isEmpty ? const _EmptyLibrary() : list(books),
                  ),
          ),
        ],
      ),
    );
  }
}

class _EmptyLibrary extends StatelessWidget {
  const _EmptyLibrary();

  @override
  Widget build(BuildContext context) =>
      const EmptyState(icon: BooksIcon(), title: 'Your library is empty', action: _AddButton(filled: true));
}

/// The + menu: importing and exporting, as in the Swift app.
class _AddButton extends ConsumerWidget {
  const _AddButton({this.filled = false});
  final bool filled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final books = ref.watch(booksProvider).value ?? const <Book>[];
    final exporting = !filled && ref.watch(librarySourceProvider) == null && books.isNotEmpty;
    final label = Theme.of(context).textTheme.labelMedium?.copyWith(color: CassettePalette.of(context).secondary);
    Widget heading(String text) => Padding(padding: const EdgeInsets.fromLTRB(12, 6, 12, 2), child: Text(text, style: label));
    return MenuAnchor(
      menuChildren: [
        heading('Import'),
        MenuItemButton(
          leadingIcon: const Icon(CupertinoIcons.doc),
          onPressed: () => startImport(context, ref, folder: false),
          child: const Text('Add files…'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(CupertinoIcons.folder_badge_plus),
          onPressed: () => startImport(context, ref, folder: true),
          child: const Text('Add a folder…'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(CupertinoIcons.cube_box),
          onPressed: () => pickExportToImport(context, ref),
          child: const Text('Import a Cassette export…'),
        ),
        if (exporting) ...[
          const Divider(),
          heading('Export'),
          MenuItemButton(
            leadingIcon: const Icon(CupertinoIcons.square_arrow_up_on_square),
            onPressed: () {
              // iPad and macOS anchor the share sheet to the button.
              final box = context.findRenderObject() as RenderBox?;
              exportBooks(context, ref, books,
                  includeCollections: true, shareOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size);
            },
            child: const Text('Export library…'),
          ),
          MenuItemButton(
            leadingIcon: const Icon(CupertinoIcons.checkmark_circle),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => ExportSelectionScreen(books: books)),
            ),
            child: const Text('Export selected books…'),
          ),
          if (ref.read(missingBooksProvider).value?.isNotEmpty ?? false)
            MenuItemButton(
              leadingIcon: const Icon(CupertinoIcons.link),
              onPressed: () => findMissingAudio(context, ref),
              child: const Text('Find missing audio…'),
            ),
          if (ref.read(fileSyncProvider) != null && (ref.read(missingBooksProvider).value?.isNotEmpty ?? false))
            MenuItemButton(
              leadingIcon: const Icon(CupertinoIcons.arrow_down_circle),
              onPressed: () => downloadAllBooks(context, ref),
              child: const Text('Download all books…'),
            ),
        ],
        if (!filled) ...[const Divider(), ...sourceMenuItems(context, ref)],
      ],
      builder: (_, menu, _) {
        void toggle() => menu.isOpen ? menu.close() : menu.open();
        return filled
            ? FilledButton.icon(onPressed: toggle, icon: const Icon(CupertinoIcons.add), label: const Text('Add audiobooks'))
            : CapsuleButton(onPressed: toggle, icon: CupertinoIcons.add, tooltip: 'Add audiobooks');
      },
    );
  }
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
    // The lines of the list, headers included; which books start and end a
    // card follows from where the headers fall.
    final items = <Object>[];
    final grouped = bySeries && books.any((b) => b.series.isNotEmpty);
    String? section;
    for (final book in books) {
      if (grouped && (section == null || book.series != section)) {
        section = book.series;
        items.add(book.series.isEmpty ? 'Not in a series' : book.series);
      }
      items.add(book);
    }
    // Room for the floating bars the list scrolls under.
    final bottom = MediaQuery.paddingOf(context).bottom + 16;
    return ListView.builder(
      padding: EdgeInsets.only(top: spines || grouped ? 0 : 8, bottom: bottom),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final item = items[i];
        if (item is! Book) return SectionHeader(item as String);
        // Room around the spine for its depth lines.
        if (spines) return Padding(padding: const EdgeInsets.fromLTRB(20, 10, 20, 0), child: CassetteSpine(book: item));
        return GroupedRow(
          first: i == 0 || items[i - 1] is! Book,
          last: i == items.length - 1 || items[i + 1] is! Book,
          indent: 90,
          child: BookTile(book: item),
        );
      },
    );
  }
}
