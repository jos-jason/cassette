import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models.dart';
import '../../providers.dart';
import '../library/book_tile.dart';
import '../library/cassette_spine.dart';
import '../player/mini_player_bar.dart';

/// One collection's books, in its order: the order books were added for
/// your own collections, book number for a series, title for an author.
/// Your own collections can have books added (+) and taken out (swipe or
/// ⋮); automatic ones follow the books' series and author fields.
class CollectionDetailScreen extends ConsumerWidget {
  const CollectionDetailScreen({super.key, required this.groupId, required this.auto});
  final String groupId;
  final bool auto;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final groups = auto ? ref.watch(autoCollectionsProvider) : (ref.watch(manualCollectionsProvider).value ?? const <BookGroup>[]);
    final group = groups.where((g) => g.id == groupId).firstOrNull;
    final books = {for (final b in ref.watch(booksProvider).value ?? const <Book>[]) b.id: b};
    // An automatic collection disappears when fewer than two books share
    // its series or author; a deleted one is gone too.
    if (group == null) {
      return Scaffold(appBar: AppBar(), body: const Center(child: Text('This collection no longer exists.')));
    }
    final inGroup = [for (final id in group.bookIds) ?books[id]];
    final notInGroup = books.values.where((b) => !group.bookIds.contains(b.id)).toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(group.name),
        actions: [
          if (!auto)
            IconButton(
              tooltip: 'Add books',
              icon: const Icon(Icons.add),
              onPressed: notInGroup.isEmpty ? null : () => _addBooks(context, ref, group, notInGroup),
            ),
        ],
      ),
      bottomNavigationBar: const SafeArea(minimum: EdgeInsets.fromLTRB(12, 0, 12, 12), child: MiniPlayerBar()),
      body: inGroup.isEmpty
          ? Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.library_books_outlined, size: 64, color: Theme.of(context).colorScheme.outline),
                const SizedBox(height: 16),
                const Text('No books in this collection yet'),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: notInGroup.isEmpty ? null : () => _addBooks(context, ref, group, notInGroup),
                  icon: const Icon(Icons.add),
                  label: const Text('Add books'),
                ),
              ]),
            )
          : ListView(children: [
              if (auto)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: Text(
                    group.autoGroupType == AutoGroupType.series
                        ? 'Every book whose series is "${group.name}", by book number.'
                        : 'Every book by ${group.name}.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              for (final b in inGroup)
                if (ref.watch(libraryLookProvider).simple)
                  BookTile(book: b, collectionId: auto ? null : group.id)
                else
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 28, 0),
                    child: CassetteSpine(book: b, collectionId: auto ? null : group.id),
                  ),
            ]),
    );
  }

  Future<void> _addBooks(BuildContext context, WidgetRef ref, BookGroup group, List<Book> candidates) async {
    final chosen = await Navigator.of(context).push<List<String>>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => _AddBooksScreen(collection: group.name, books: candidates),
    ));
    if (chosen == null) return;
    final repo = ref.read(libraryRepositoryProvider);
    for (final id in chosen) {
      await repo.appendToGroup(group.id, id);
    }
  }
}

/// Pick several books to add (the Swift app's AddBooksToGroupSheet).
class _AddBooksScreen extends ConsumerStatefulWidget {
  const _AddBooksScreen({required this.collection, required this.books});
  final String collection;
  final List<Book> books;

  @override
  ConsumerState<_AddBooksScreen> createState() => _AddBooksScreenState();
}

class _AddBooksScreenState extends ConsumerState<_AddBooksScreen> {
  // Keeps the order of tapping, so books are added in the order chosen.
  final selected = <String>[];

  @override
  Widget build(BuildContext context) {
    final books = [...widget.books]..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return Scaffold(
      appBar: AppBar(
        title: Text('Add to ${widget.collection}'),
        leading: IconButton(icon: const Icon(Icons.close), tooltip: 'Cancel', onPressed: () => Navigator.pop(context)),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(
              onPressed: selected.isEmpty ? null : () => Navigator.pop(context, selected),
              child: Text(selected.isEmpty ? 'Add' : 'Add ${selected.length}'),
            ),
          ),
        ],
      ),
      body: ListView(children: [
        for (final b in books)
          CheckboxListTile(
            value: selected.contains(b.id),
            onChanged: (v) => setState(() => v == true ? selected.add(b.id) : selected.remove(b.id)),
            secondary: BookCover(file: ref.watch(coverFileProvider(b.id)), size: 44),
            title: Text(b.title, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: b.author.isEmpty ? null : Text(b.author),
          ),
      ]),
    );
  }
}
