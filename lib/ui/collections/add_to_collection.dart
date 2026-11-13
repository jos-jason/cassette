import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/library_repository.dart';
import '../../domain/models.dart';
import '../../providers.dart';

/// Asks for a collection name; returns null if cancelled or empty.
Future<String?> askCollectionName(BuildContext context, {String title = 'New collection', String initial = '', String action = 'Create'}) async {
  final name = await showDialog<String>(
    context: context,
    builder: (_) => _NameDialog(title: title, initial: initial, action: action),
  );
  final trimmed = name?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

/// Owns its text controller, so it lives until the dialog has finished
/// animating away.
class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.title, required this.initial, required this.action});
  final String title;
  final String initial;
  final String action;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'Collection name'),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: Text(widget.action)),
        ],
      );
}

/// Makes a new collection and returns its id, or null if cancelled.
Future<String?> createCollection(BuildContext context, WidgetRef ref) async {
  final name = await askCollectionName(context);
  if (name == null) return null;
  final id = LibraryRepository.newId();
  await ref.read(libraryRepositoryProvider).saveGroup(id, name);
  return id;
}

/// Picks one of the user's collections for [book] (or a new one) and adds
/// the book to it, as the Swift app's "Add to Collection" does.
Future<void> showAddToCollection(BuildContext context, WidgetRef ref, Book book) async {
  final picked = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => _CollectionPicker(book: book),
  );
  if (picked == null || !context.mounted) return;
  final repo = ref.read(libraryRepositoryProvider);
  final id = picked == _newCollection ? await createCollection(context, ref) : picked;
  if (id == null) return;
  await repo.appendToGroup(id, book.id);
  final groups = await repo.watchGroups().first;
  final name = groups.where((g) => g.id == id).firstOrNull?.name ?? 'the collection';
  if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Added to "$name".')));
}

const _newCollection = '\u0000new';

class _CollectionPicker extends ConsumerWidget {
  const _CollectionPicker({required this.book});
  final Book book;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final groups = ref.watch(manualCollectionsProvider).value ?? const [];
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
        child: ListView(shrinkWrap: true, children: [
          ListTile(title: Text('Add "${book.title}" to', style: Theme.of(context).textTheme.titleMedium)),
          for (final g in groups)
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: Text(g.name),
              subtitle: Text(_count(g.bookIds.length)),
              trailing: g.bookIds.contains(book.id) ? const Icon(Icons.check) : null,
              enabled: !g.bookIds.contains(book.id),
              onTap: () => Navigator.pop(context, g.id),
            ),
          ListTile(
            leading: const Icon(Icons.create_new_folder_outlined),
            title: const Text('New collection…'),
            onTap: () => Navigator.pop(context, _newCollection),
          ),
        ]),
      ),
    );
  }
}

String _count(int n) => '$n book${n == 1 ? '' : 's'}';
