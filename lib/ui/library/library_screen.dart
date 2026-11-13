import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/sorting.dart';
import '../../playback/spike/playback_spike_screen.dart';
import '../../providers.dart';
import '../cassette/spike/cassette_spike_screen.dart';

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
      body: books.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Could not load the library: $e')),
        data: (books) => books.isEmpty
            ? const _EmptyLibrary()
            : ListView.builder(
                itemCount: books.length,
                itemBuilder: (_, i) {
                  final book = books[i];
                  return ListTile(
                    title: Text(book.title),
                    subtitle: Text([book.author, book.series].where((s) => s.isNotEmpty).join(' · ')),
                  );
                },
              ),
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
          Text('Importing audiobooks is coming next.', style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }
}
