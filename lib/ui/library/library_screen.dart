import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models.dart';
import '../../domain/sorting.dart';
import '../../playback/spike/playback_spike_screen.dart';
import '../../providers.dart';
import '../cassette/spike/cassette_spike_screen.dart';
import '../../playback/playback_controller.dart';
import '../player/mini_player_bar.dart';
import 'book_edit_screen.dart';
import 'format.dart';
import 'import_flow.dart';

/// Phase 1 placeholder: lists the library in the chosen sort order.
/// Importing books arrives in Phase 2.
class LibraryScreen extends ConsumerWidget {
  const LibraryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final books = ref.watch(sortedBooksProvider);
    final sort = ref.watch(sortOptionProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Cassette'),
        actions: [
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
        ],
      ),
      bottomNavigationBar: const SafeArea(
        minimum: EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: MiniPlayerBar(),
      ),
      body: books.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Could not load the library: $e')),
        data: (books) => books.isEmpty
            ? const _EmptyLibrary()
            : _BookList(books: books, bySeries: sort == BookSortOption.series),
      ),
    );
  }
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
        ],
        builder: (_, menu, _) {
          void toggle() => menu.isOpen ? menu.close() : menu.open();
          return filled
              ? FilledButton.icon(onPressed: toggle, icon: const Icon(Icons.add), label: const Text('Add audiobooks'))
              : IconButton(onPressed: toggle, icon: const Icon(Icons.add), tooltip: 'Add audiobooks');
        },
      );
}

class _BookTile extends ConsumerWidget {
  const _BookTile({required this.book});
  final Book book;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cover = ref.watch(coverFileProvider(book.id));
    final theme = Theme.of(context);
    return Dismissible(
      key: ValueKey(book.id),
      direction: DismissDirection.endToStart,
      background: Container(
        color: theme.colorScheme.errorContainer,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 24),
        child: Icon(Icons.delete_outline, color: theme.colorScheme.onErrorContainer),
      ),
      confirmDismiss: (_) => _confirmRemove(context, book),
      onDismissed: (_) => removeBook(ref, book.id),
      child: ListTile(
        leading: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: SizedBox.square(
            dimension: 48,
            child: cover == null
                ? ColoredBox(color: theme.colorScheme.surfaceContainerHighest, child: Icon(Icons.headphones, color: theme.colorScheme.outline))
                : Image.file(cover, fit: BoxFit.cover, cacheWidth: 144, errorBuilder: (_, _, _) => const SizedBox()),
          ),
        ),
        title: Text(book.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text([book.author, if (book.duration > Duration.zero) formatDuration(book.duration)]
            .where((s) => s.isNotEmpty)
            .join(' · ')),
        trailing: _BookMenu(book: book),
        onLongPress: () => _BookMenu.show(context, ref, book),
        onTap: () async {
          try {
            await ref.read(playbackControllerProvider).open(book);
          } on BookUnavailableException catch (e) {
            if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
          }
        },
      ),
    );
  }
}

/// The library list. Sorted by series, books are grouped under their
/// series name, with books outside any series last (as in the Swift app).
class _BookList extends StatelessWidget {
  const _BookList({required this.books, required this.bySeries});
  final List<Book> books;
  final bool bySeries;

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
      items.add(_BookTile(book: book));
    }
    return ListView(children: items);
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

Future<bool?> _confirmRemove(BuildContext context, Book book) => showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove "${book.title}"?'),
        content: const Text('Its bookmarks and progress go too, and the copy in Cassette\'s library is deleted. '
            'Your original files aren\'t touched.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Remove')),
        ],
      ),
    );

Future<void> editBook(BuildContext context, Book book) =>
    Navigator.of(context).push(MaterialPageRoute<bool>(fullscreenDialog: true, builder: (_) => BookEditScreen(book: book)));

/// A book's actions: the ⋮ button on its row, and the same menu on a long
/// press (the Swift app's context menu).
class _BookMenu extends ConsumerWidget {
  const _BookMenu({required this.book});
  final Book book;

  static Future<void> show(BuildContext context, WidgetRef ref, Book book) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: Text(book.title, style: Theme.of(context).textTheme.titleMedium)),
          ListTile(leading: const Icon(Icons.edit_outlined), title: const Text('Edit book info'), onTap: () => Navigator.pop(context, 'edit')),
          ListTile(leading: const Icon(Icons.delete_outline), title: const Text('Remove from library'), onTap: () => Navigator.pop(context, 'remove')),
        ]),
      ),
    );
    if (!context.mounted) return;
    await _act(context, ref, book, choice);
  }

  static Future<void> _act(BuildContext context, WidgetRef ref, Book book, String? choice) async {
    switch (choice) {
      case 'edit':
        await editBook(context, book);
      case 'remove':
        if (await _confirmRemove(context, book) == true) await removeBook(ref, book.id);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => PopupMenuButton<String>(
        tooltip: 'More',
        icon: const Icon(Icons.more_vert),
        onSelected: (c) => _act(context, ref, book, c),
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'edit', child: ListTile(leading: Icon(Icons.edit_outlined), title: Text('Edit book info'))),
          PopupMenuItem(value: 'remove', child: ListTile(leading: Icon(Icons.delete_outline), title: Text('Remove from library'))),
        ],
      );
}
