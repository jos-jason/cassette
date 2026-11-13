import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models.dart';
import '../../providers.dart';
import '../library/book_tile.dart';
import 'add_to_collection.dart';
import 'collection_detail_screen.dart';

/// The Collections tab: the user's own collections, then the automatic
/// series and author collections (any series or author with two or more
/// books), as in the Swift app's GroupsView.
class CollectionsScreen extends ConsumerWidget {
  const CollectionsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final manual = ref.watch(manualCollectionsProvider).value ?? const <BookGroup>[];
    final auto = ref.watch(autoCollectionsProvider);
    final series = auto.where((g) => g.autoGroupType == AutoGroupType.series).toList();
    final authors = auto.where((g) => g.autoGroupType == AutoGroupType.author).toList();
    final empty = manual.isEmpty && series.isEmpty && authors.isEmpty;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Collections'),
        actions: [
          IconButton(
            tooltip: 'New collection',
            icon: const Icon(Icons.create_new_folder_outlined),
            onPressed: () => createCollection(context, ref),
          ),
        ],
      ),
      body: empty
          ? const _Empty()
          : ListView(padding: const EdgeInsets.only(bottom: 16), children: [
              if (manual.isNotEmpty) ...[
                const _Header('Your collections'),
                for (final g in manual) CollectionTile(group: g),
              ],
              if (series.isNotEmpty) ...[
                const _Header('Series'),
                for (final g in series) CollectionTile(group: g),
              ],
              if (authors.isNotEmpty) ...[
                const _Header('Authors'),
                for (final g in authors) CollectionTile(group: g),
              ],
            ]),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.folder_outlined, size: 64, color: theme.colorScheme.outline),
          const SizedBox(height: 16),
          Text('No collections yet', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Make one with the folder button, or add a book from its ⋮ menu. '
            'Books that share a series or an author are collected automatically.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium,
          ),
        ]),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
        child: Text(text, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: Theme.of(context).colorScheme.primary)),
      );
}

/// A collection row: a 2×2 grid of its first covers, its name and size.
/// Manual collections can be renamed or deleted from ⋮ or a long press.
class CollectionTile extends ConsumerWidget {
  const CollectionTile({super.key, required this.group});
  final BookGroup group;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final books = ref.watch(booksProvider).value ?? const <Book>[];
    final present = {for (final b in books) b.id};
    final ids = group.bookIds.where(present.contains).toList();
    final manual = group.autoGroupType == null;
    return ListTile(
      leading: CoverGrid(bookIds: ids, size: 56),
      title: Text(group.name, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text('${ids.length} book${ids.length == 1 ? '' : 's'}'),
      trailing: manual ? _CollectionMenu(group: group) : const Icon(Icons.chevron_right),
      onLongPress: manual ? () => _CollectionMenu.show(context, ref, group) : null,
      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => CollectionDetailScreen(groupId: group.id, auto: group.autoGroupType != null),
      )),
    );
  }
}

/// Up to four covers in a square, as the Swift app's CollectionCoverGrid.
class CoverGrid extends ConsumerWidget {
  const CoverGrid({super.key, required this.bookIds, required this.size});
  final List<String> bookIds;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    if (bookIds.isEmpty) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: theme.colorScheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(8)),
        child: Icon(Icons.folder, size: size * 0.4, color: theme.colorScheme.outline),
      );
    }
    final cell = (size - 2) / 2;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox.square(
        dimension: size,
        child: Wrap(spacing: 2, runSpacing: 2, children: [
          for (var i = 0; i < 4; i++)
            i < bookIds.length
                ? BookCover(file: ref.watch(coverFileProvider(bookIds[i])), size: cell, radius: 0)
                : SizedBox.square(dimension: cell, child: ColoredBox(color: theme.colorScheme.surfaceContainerHighest)),
        ]),
      ),
    );
  }
}

enum _CollectionAction { rename, delete }

class _CollectionMenu extends ConsumerWidget {
  const _CollectionMenu({required this.group});
  final BookGroup group;

  static Future<void> show(BuildContext context, WidgetRef ref, BookGroup group) async {
    final choice = await showModalBottomSheet<_CollectionAction>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: Text(group.name, style: Theme.of(context).textTheme.titleMedium)),
          ListTile(leading: const Icon(Icons.edit_outlined), title: const Text('Rename'), onTap: () => Navigator.pop(context, _CollectionAction.rename)),
          ListTile(leading: const Icon(Icons.delete_outline), title: const Text('Delete collection'), onTap: () => Navigator.pop(context, _CollectionAction.delete)),
        ]),
      ),
    );
    if (context.mounted) await act(context, ref, group, choice);
  }

  static Future<void> act(BuildContext context, WidgetRef ref, BookGroup group, _CollectionAction? choice) async {
    final repo = ref.read(libraryRepositoryProvider);
    switch (choice) {
      case _CollectionAction.rename:
        final name = await askCollectionName(context, title: 'Rename collection', initial: group.name, action: 'Rename');
        if (name != null) await repo.saveGroup(group.id, name);
      case _CollectionAction.delete:
        final ok = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text('Delete "${group.name}"?'),
            content: const Text('Only the collection goes. Its books stay in your library.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
            ],
          ),
        );
        if (ok == true) await repo.deleteGroup(group.id);
      case null:
        break;
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => PopupMenuButton<_CollectionAction>(
        tooltip: 'More',
        icon: const Icon(Icons.more_vert),
        onSelected: (c) => act(context, ref, group, c),
        itemBuilder: (_) => const [
          PopupMenuItem(value: _CollectionAction.rename, child: ListTile(leading: Icon(Icons.edit_outlined), title: Text('Rename'))),
          PopupMenuItem(value: _CollectionAction.delete, child: ListTile(leading: Icon(Icons.delete_outline), title: Text('Delete collection'))),
        ],
      );
}
