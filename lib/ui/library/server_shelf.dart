import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models.dart';
import '../../domain/sorting.dart';
import '../../providers.dart';
import '../../sources/abs/abs_client.dart';
import '../../sources/abs/abs_models.dart';
import '../../sources/abs/abs_providers.dart';
import '../servers/servers_screen.dart';
import 'book_tile.dart';
import 'format.dart';

/// The library's title: which library is shown, and a menu to switch
/// between the books on this device and each server's libraries.
class LibrarySourceButton extends ConsumerWidget {
  const LibrarySourceButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final source = ref.watch(librarySourceProvider);
    final servers = ref.watch(absServersProvider);
    final title = switch (source) {
      null => 'Cassette',
      final s => ref.watch(absLibrariesProvider(s.serverId)).value?.value?.where((l) => l.id == s.libraryId).firstOrNull?.name ??
          servers.where((x) => x.id == s.serverId).firstOrNull?.displayName ??
          'Server',
    };
    return MenuAnchor(
      menuChildren: [
        _choice(context, ref, null, 'On this device', Icons.phone_iphone, source == null),
        for (final server in servers) ...[
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 2),
            child: Text(server.displayName, style: Theme.of(context).textTheme.labelMedium),
          ),
          ..._libraries(context, ref, server, source),
        ],
        const Divider(),
        MenuItemButton(
          leadingIcon: const Icon(Icons.dns_outlined),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ServersScreen())),
          child: Text(servers.isEmpty ? 'Add an Audiobookshelf server…' : 'Audiobookshelf servers…'),
        ),
      ],
      builder: (context, menu, _) => InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => menu.isOpen ? menu.close() : menu.open(),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Flexible(child: Text(title, overflow: TextOverflow.ellipsis)),
            const Icon(Icons.arrow_drop_down),
          ]),
        ),
      ),
    );
  }

  List<Widget> _libraries(BuildContext context, WidgetRef ref, AbsServer server, LibrarySource? current) {
    final load = ref.watch(absLibrariesProvider(server.id)).value;
    final libraries = load?.value ?? const [];
    if (libraries.isEmpty) {
      return [
        MenuItemButton(
          leadingIcon: Icon(load?.error is AbsAuthException ? Icons.login : Icons.cloud_off_outlined),
          onPressed: load?.error is AbsAuthException ? () => openSignIn(context, replacing: server) : null,
          child: Text(load == null || load.loading
              ? 'Loading…'
              : load.error is AbsAuthException
                  ? 'Sign in again…'
                  : load.error != null
                      ? 'Can\'t reach it'
                      : 'No book libraries'),
        ),
      ];
    }
    return [
      for (final l in libraries)
        _choice(context, ref, LibrarySource(server.id, l.id), l.name, Icons.dns_outlined, current == LibrarySource(server.id, l.id)),
    ];
  }

  Widget _choice(BuildContext context, WidgetRef ref, LibrarySource? source, String label, IconData icon, bool selected) => MenuItemButton(
        leadingIcon: Icon(icon),
        trailingIcon: selected ? const Icon(Icons.check) : null,
        onPressed: () => ref.read(librarySourceProvider.notifier).set(source),
        child: Text(label),
      );
}

/// A server library's books, sorted and shown like the device's ones, from
/// what was saved last time until the server answers.
class ServerShelf extends ConsumerWidget {
  const ServerShelf({super.key, required this.source, required this.builder});
  final LibrarySource source;

  /// Draws the books (the library's list or spines).
  final Widget Function(List<Book> books) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = (source.serverId, source.libraryId);
    final async = ref.watch(absBooksProvider(key));
    final load = async.value;
    final option = ref.watch(sortOptionProvider);
    final server = ref.watch(absServersProvider).where((s) => s.id == source.serverId).firstOrNull;
    final books = [for (final b in load?.value ?? const <AbsBook>[]) bookFromServer(source.serverId, b)];

    Future<void> refresh() async {
      ref.invalidate(absLibrariesProvider(source.serverId));
      ref.invalidate(absBooksProvider(key));
      await ref.read(absBooksProvider(key).future);
    }

    final error = load?.error;
    final banner = error == null
        ? null
        : MaterialBanner(
            content: Text(error is AbsException ? error.message : '$error'),
            leading: Icon(error is AbsAuthException ? Icons.login : Icons.cloud_off_outlined),
            actions: [
              if (error is AbsAuthException && server != null)
                TextButton(
                  onPressed: () async {
                    if (await openSignIn(context, replacing: server) != null) await refresh();
                  },
                  child: const Text('Sign in'),
                )
              else
                TextButton(onPressed: refresh, child: const Text('Try again')),
            ],
          );

    if (books.isEmpty) {
      return Column(children: [
        ?banner,
        Expanded(
          child: Center(
            child: load == null || load.loading
                ? const CircularProgressIndicator()
                : Text(error == null ? 'No books in this library.' : 'Nothing saved from this library yet.'),
          ),
        ),
      ]);
    }
    return Column(children: [
      ?banner,
      Expanded(child: RefreshIndicator(onRefresh: refresh, child: builder(sortBooks(books, option)))),
    ]);
  }
}

/// A server book's details. Playing and downloading come in the next
/// slices of Phase 6.
Future<void> showServerBookSheet(BuildContext context, Book book) {
  final (serverId, itemId) = parseServerBookId(book.id)!;
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => _ServerBookSheet(book: book, serverId: serverId, itemId: itemId),
  );
}

class _ServerBookSheet extends ConsumerWidget {
  const _ServerBookSheet({required this.book, required this.serverId, required this.itemId});
  final Book book;
  final String serverId;
  final String itemId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final details = ref.watch(absBookDetailsProvider((serverId, itemId)));
    final full = details.value ?? ref.watch(absBookIndexProvider)[book.id];
    final server = ref.watch(absServersProvider).where((s) => s.id == serverId).firstOrNull;
    final muted = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.95,
      builder: (context, scroll) => ListView(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            BookCover(file: ref.watch(coverFileProvider(book.id)), size: 96),
            const SizedBox(width: 16),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(book.title, style: theme.textTheme.titleLarge),
                if (book.subtitle.isNotEmpty) Text(book.subtitle, style: muted),
                const SizedBox(height: 6),
                if (book.author.isNotEmpty) Text(book.author),
                if (full != null && full.narrator.isNotEmpty) Text('Read by ${full.narrator}', style: muted),
                if (book.series.isNotEmpty) Text([book.series, if (book.bookNumber.isNotEmpty) '#${book.bookNumber}'].join(' '), style: muted),
                Text(
                  [
                    if (book.duration > Duration.zero) formatDuration(book.duration),
                    if (full != null && full.fileCount > 1) '${full.fileCount} files',
                    ?server?.displayName,
                  ].join(' · '),
                  style: muted,
                ),
              ]),
            ),
          ]),
          const SizedBox(height: 20),
          if (full != null && full.description.isNotEmpty)
            Text(_plain(full.description))
          else if (details.isLoading)
            const LinearProgressIndicator(),
          const SizedBox(height: 20),
          Text('Playing and downloading books from Audiobookshelf come next.', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        ],
      ),
    );
  }

  /// Descriptions are HTML; shown as plain text.
  static String _plain(String html) => html
      .replaceAll(RegExp(r'<br\s*/?>|</p>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&nbsp;', ' ')
      .trim();
}
