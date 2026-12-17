import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models.dart';
import '../../domain/sorting.dart';
import '../../providers.dart';
import '../../sources/abs/abs_client.dart';
import '../../sources/abs/abs_models.dart';
import '../../sources/abs/abs_playback.dart';
import '../../sources/abs/abs_providers.dart';
import '../common/ios_widgets.dart';
import '../player/player_screen.dart';
import '../servers/server_errors.dart';
import '../servers/servers_screen.dart';
import '../settings/box_art_settings_screen.dart';
import '../settings/help_screen.dart';
import '../sync/sync_screen.dart';
import '../theme.dart';
import 'book_tile.dart';
import 'format.dart';

/// The library's title: the name of the library shown. Switching
/// libraries, servers and sync are in the + menu ([sourceMenuItems]).
class LibrarySourceButton extends ConsumerWidget {
  const LibrarySourceButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final source = ref.watch(librarySourceProvider);
    final servers = ref.watch(absServersProvider);
    final title = switch (source) {
      null => 'Library',
      final s => ref.watch(absLibrariesProvider(s.serverId)).value?.value?.where((l) => l.id == s.libraryId).firstOrNull?.name ??
          servers.where((x) => x.id == s.serverId).firstOrNull?.displayName ??
          'Server',
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Text(title, overflow: TextOverflow.ellipsis),
    );
  }
}

/// Which library to show (the books on this device, or a server's), then
/// the servers and sync, for the + menu.
List<Widget> sourceMenuItems(BuildContext context, WidgetRef ref) {
  final source = ref.watch(librarySourceProvider);
  final servers = ref.watch(absServersProvider);
  final label = Theme.of(context).textTheme.labelMedium?.copyWith(color: CassettePalette.of(context).secondary);
  Widget heading(String text) => Padding(padding: const EdgeInsets.fromLTRB(12, 6, 12, 2), child: Text(text, style: label));
  return [
    heading('Library'),
    _choice(context, ref, null, 'My library', CupertinoIcons.device_phone_portrait, source == null),
    for (final server in servers) ...[
      heading(server.displayName),
      ..._libraries(context, ref, server, source),
    ],
    const Divider(),
    MenuItemButton(
      leadingIcon: const Icon(CupertinoIcons.rectangle_stack),
      onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ServersScreen())),
      child: Text(servers.isEmpty ? 'Add an Audiobookshelf server…' : 'Audiobookshelf servers…'),
    ),
    MenuItemButton(
      leadingIcon: const Icon(CupertinoIcons.arrow_2_circlepath),
      onPressed: () => openSyncScreen(context),
      child: const Text('Sync…'),
    ),
    MenuItemButton(
      leadingIcon: const Icon(CupertinoIcons.sparkles),
      onPressed: () => openBoxArtSettings(context),
      child: const Text('Box art generation…'),
    ),
    MenuItemButton(
      leadingIcon: const Icon(CupertinoIcons.question_circle),
      onPressed: () => openHelp(context),
      child: Text(ref.watch(updateProvider).value == null ? 'Help and updates…' : 'Help and updates (new version)…'),
    ),
  ];
}

List<Widget> _libraries(BuildContext context, WidgetRef ref, AbsServer server, LibrarySource? current) {
  final load = ref.watch(absLibrariesProvider(server.id)).value;
  final libraries = load?.value ?? const [];
  if (libraries.isEmpty) {
    return [
      MenuItemButton(
        leadingIcon: Icon(load?.error is AbsAuthException ? CupertinoIcons.person_crop_circle : CupertinoIcons.wifi_slash),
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
      _choice(context, ref, LibrarySource(server.id, l.id), l.name, CupertinoIcons.rectangle_stack, current == LibrarySource(server.id, l.id)),
  ];
}

Widget _choice(BuildContext context, WidgetRef ref, LibrarySource? source, String label, IconData icon, bool selected) => MenuItemButton(
      leadingIcon: Icon(icon),
      trailingIcon: selected ? const Icon(CupertinoIcons.checkmark_alt) : null,
      onPressed: () => ref.read(librarySourceProvider.notifier).set(source),
      child: Text(label),
    );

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
            leading: Icon(error is AbsAuthException ? CupertinoIcons.person_crop_circle : CupertinoIcons.wifi_slash),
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

/// Starts a book shown from a server: puts it in the library (the first
/// time) and opens it in the player, or with [play] plays it.
Future<void> playServerBook(BuildContext context, WidgetRef ref, Book shown, {bool play = false}) async {
  final (serverId, itemId) = parseServerBookId(shown.id)!;
  try {
    final client = await ref.read(absClientProvider(serverId).future);
    final b = ref.read(absBookIndexProvider)[shown.id] ?? await client.book(itemId);
    final book = await serverBookInLibrary(ref.read(libraryRepositoryProvider), ref.read(fileStoreProvider), client, serverId, b);
    await ref.read(playbackControllerProvider).open(book, play: play);
    if (!play && context.mounted) await openPlayer(context);
  } on AbsException catch (e) {
    if (context.mounted) showServerError(context, ref, e, serverId: serverId, doing: 'Couldn\'t open "${shown.title}"', retry: () => playServerBook(context, ref, shown, play: play));
  }
}

/// Puts a book shown from a server in the library and downloads it.
Future<void> downloadFromShelf(BuildContext context, WidgetRef ref, Book shown) async {
  final (serverId, itemId) = parseServerBookId(shown.id)!;
  try {
    final client = await ref.read(absClientProvider(serverId).future);
    final b = ref.read(absBookIndexProvider)[shown.id] ?? await client.book(itemId);
    final book = await serverBookInLibrary(ref.read(libraryRepositoryProvider), ref.read(fileStoreProvider), client, serverId, b);
    if (context.mounted) await downloadServerBook(context, ref, book);
  } on AbsException catch (e) {
    if (context.mounted) showServerError(context, ref, e, serverId: serverId, doing: 'Couldn\'t download "${shown.title}"', retry: () => downloadFromShelf(context, ref, shown));
  }
}

/// A server book's details, with Play and Download.
Future<void> showServerBookSheet(BuildContext context, Book book) {
  final (serverId, itemId) = parseServerBookId(book.id)!;
  return showCassetteSheet<void>(
    context,
    dragHandle: true,
    builder: (_) => _ServerBookSheet(book: book, serverId: serverId, itemId: itemId, parent: context),
  );
}

class _ServerBookSheet extends ConsumerWidget {
  const _ServerBookSheet({required this.book, required this.serverId, required this.itemId, required this.parent});
  final Book book;

  /// Where the sheet was opened from, which stays after it closes (to open
  /// the player from).
  final BuildContext parent;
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
          const SizedBox(height: 16),
          Wrap(spacing: 12, runSpacing: 8, children: [
            FilledButton.icon(
              onPressed: () {
                Navigator.pop(context);
                playServerBook(parent, ref, book);
              },
              icon: const Icon(CupertinoIcons.play_fill),
              label: const Text('Play'),
            ),
            OutlinedButton.icon(
              onPressed: server == null || !server.canDownload
                  ? null
                  : () {
                      Navigator.pop(context);
                      downloadFromShelf(parent, ref, book);
                    },
              icon: const Icon(CupertinoIcons.cloud_download),
              label: const Text('Download'),
            ),
          ]),
          if (server != null && !server.canDownload)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('${server.displayName} doesn\'t let ${server.username} download books, so this one streams.', style: muted),
            ),
          const SizedBox(height: 20),
          if (full != null && full.description.isNotEmpty)
            Text(_plain(full.description))
          else if (details.isLoading)
            const LinearProgressIndicator(),
          const SizedBox(height: 20),
          Text('It streams from the server. Download it to listen without a connection.',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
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
