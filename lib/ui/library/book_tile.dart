import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models.dart';
import '../../playback/playback_controller.dart';
import '../../providers.dart';
import '../../sources/abs/abs_client.dart';
import '../../sources/abs/abs_downloads.dart';
import '../../sources/abs/abs_providers.dart';
import '../collections/add_to_collection.dart';
import '../player/player_screen.dart';
import 'book_edit_screen.dart';
import 'format.dart';
import 'import_flow.dart';
import 'relink_flow.dart';
import '../servers/server_errors.dart';
import 'server_shelf.dart';

/// A book in a list: cover, title, author and length. Tap to play; ⋮ or a
/// long press for its actions (the Swift app's context menu).
///
/// In a manual collection ([collectionId] set), swiping and the menu take
/// the book out of the collection; elsewhere they remove it from the
/// library, after asking.
class BookTile extends ConsumerWidget {
  const BookTile({super.key, required this.book, this.collectionId});
  final Book book;
  final String? collectionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cover = ref.watch(coverFileProvider(book.id));
    final theme = Theme.of(context);
    final inCollection = collectionId != null;
    final missing = ref.watch(isMissingProvider(book.id));
    // A book on an Audiobookshelf server, shown but not in this library.
    if (parseServerBookId(book.id) != null) {
      return ListTile(
        leading: BookCover(file: cover, size: 48),
        title: Text(book.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text([book.author, if (book.duration > Duration.zero) formatDuration(book.duration)].where((s) => s.isNotEmpty).join(' · ')),
        onTap: () => showServerBookSheet(context, book),
      );
    }
    return Dismissible(
      key: ValueKey('${collectionId ?? 'library'}/${book.id}'),
      direction: DismissDirection.endToStart,
      background: Container(
        color: inCollection ? theme.colorScheme.secondaryContainer : theme.colorScheme.errorContainer,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 24),
        child: Icon(inCollection ? Icons.playlist_remove : Icons.delete_outline,
            color: inCollection ? theme.colorScheme.onSecondaryContainer : theme.colorScheme.onErrorContainer),
      ),
      confirmDismiss: (_) async => inCollection || await confirmRemoveBook(context, book) == true,
      onDismissed: (_) => inCollection
          ? ref.read(libraryRepositoryProvider).removeFromGroup(collectionId!, book.id)
          : removeBook(ref, book.id),
      child: ListTile(
        leading: Opacity(opacity: missing ? 0.4 : 1, child: BookCover(file: cover, size: 48)),
        title: Text(book.title,
            maxLines: 2, overflow: TextOverflow.ellipsis, style: missing ? TextStyle(color: theme.colorScheme.onSurfaceVariant) : null),
        subtitle: ValueListenableBuilder(
          valueListenable: ref.watch(absDownloadsProvider).progress,
          builder: (context, downloads, _) => Text([
            if (missing) 'No audio',
            if (book.isFromServer) ...[
              ref.watch(absServersProvider).where((s) => s.id == book.serverId).firstOrNull?.displayName ?? 'Server',
              ?downloadLabel(book, downloads[book.id]),
            ],
            book.author,
            if (book.duration > Duration.zero) formatDuration(book.duration),
          ].where((s) => s.isNotEmpty).join(' · ')),
        ),
        trailing: _BookMenuButton(book: book, collectionId: collectionId),
        onLongPress: () => showBookMenu(context, ref, book, collectionId: collectionId),
        // As in the Swift app: a tap opens the player on this book, ready
        // to play; it doesn't start by itself. The book already playing
        // just keeps playing.
        onTap: () => _open(context, ref, missing: missing),
      ),
    );
  }
}

extension on BookTile {
  Future<void> _open(BuildContext context, WidgetRef ref, {required bool missing}) async {
    if (missing) return offerRelink(context, ref, book);
    try {
      await ref.read(playbackControllerProvider).open(book, play: false);
      if (context.mounted) await openPlayer(context);
    } on BookUnavailableException {
      if (context.mounted) await offerRelink(context, ref, book);
    } on AbsException catch (e) {
      if (context.mounted) {
        showServerError(context, ref, e,
            serverId: book.serverId, doing: 'Couldn\'t open "${book.title}"', retry: () => _open(context, ref, missing: false));
      }
    }
  }
}

/// A rounded cover thumbnail, or a placeholder.
class BookCover extends StatelessWidget {
  const BookCover({super.key, required this.file, required this.size, this.radius = 6});
  final File? file;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox.square(
        dimension: size,
        child: file == null
            ? ColoredBox(
                color: theme.colorScheme.surfaceContainerHighest,
                child: Icon(Icons.headphones, size: size * 0.45, color: theme.colorScheme.outline),
              )
            : Image.file(file!, fit: BoxFit.cover, cacheWidth: (size * 3).round(), errorBuilder: (_, _, _) => const SizedBox()),
      ),
    );
  }
}

Future<bool?> confirmRemoveBook(BuildContext context, Book book) => showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove "${book.title}"?'),
        content: const Text('Its bookmarks and progress go too, and any copy in Cassette\'s own library is deleted. '
            'Your original files aren\'t touched.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Remove')),
        ],
      ),
    );

Future<void> editBook(BuildContext context, Book book) =>
    Navigator.of(context).push(MaterialPageRoute<bool>(fullscreenDialog: true, builder: (_) => BookEditScreen(book: book)));

enum _Action { findFile, download, stopDownload, removeDownload, edit, addToCollection, export, removeFromCollection, remove }

List<(_Action, IconData, String)> _actions(String? collectionId, {bool missing = false, Book? book, bool downloading = false}) => [
      if (missing) (_Action.findFile, Icons.link, 'Find the file…'),
      if (book != null && book.isFromServer)
        if (downloading)
          (_Action.stopDownload, Icons.stop_circle_outlined, 'Stop download')
        else if (book.audioStatus == AudioStatus.local)
          (_Action.removeDownload, Icons.cloud_outlined, 'Remove download')
        else
          (_Action.download, Icons.download_outlined, 'Download'),
      (_Action.edit, Icons.edit_outlined, 'Edit book info'),
      (_Action.addToCollection, Icons.create_new_folder_outlined, 'Add to collection'),
      (_Action.export, Icons.archive_outlined, 'Export…'),
      if (collectionId != null) (_Action.removeFromCollection, Icons.playlist_remove, 'Remove from this collection'),
      (_Action.remove, Icons.delete_outline, 'Remove from library'),
    ];

/// The book's actions as a bottom sheet (long press).
Future<void> showBookMenu(BuildContext context, WidgetRef ref, Book book, {String? collectionId}) async {
  final choice = await showModalBottomSheet<_Action>(
    context: context,
    showDragHandle: true,
    builder: (context) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(title: Text(book.title, style: Theme.of(context).textTheme.titleMedium)),
        for (final (action, icon, label)
            in _actions(collectionId, missing: ref.read(isMissingProvider(book.id)), book: book, downloading: ref.read(absDownloadsProvider).isRunning(book.id)))
          ListTile(leading: Icon(icon), title: Text(label), onTap: () => Navigator.pop(context, action)),
      ]),
    ),
  );
  if (context.mounted) await _act(context, ref, book, choice, collectionId);
}

Future<void> _act(BuildContext context, WidgetRef ref, Book book, _Action? choice, String? collectionId) async {
  switch (choice) {
    case _Action.findFile:
      await findFileFor(context, ref, book);
    case _Action.download:
      await downloadServerBook(context, ref, book);
    case _Action.stopDownload:
      ref.read(absDownloadsProvider).cancel(book.id);
    case _Action.removeDownload:
      await ref.read(playbackControllerProvider).closeIfCurrent(book.id);
      await ref.read(absDownloadsProvider).remove(book);
    case _Action.edit:
      await editBook(context, book);
    case _Action.addToCollection:
      await showAddToCollection(context, ref, book);
    case _Action.export:
      final box = context.findRenderObject() as RenderBox?;
      await exportBooks(context, ref, [book], shareOrigin: box == null || !box.hasSize ? null : box.localToGlobal(Offset.zero) & box.size);
    case _Action.removeFromCollection:
      await ref.read(libraryRepositoryProvider).removeFromGroup(collectionId!, book.id);
    case _Action.remove:
      if (await confirmRemoveBook(context, book) == true) await removeBook(ref, book.id);
    case null:
      break;
  }
}

class _BookMenuButton extends ConsumerWidget {
  const _BookMenuButton({required this.book, this.collectionId});
  final Book book;
  final String? collectionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) => PopupMenuButton<_Action>(
        tooltip: 'More',
        icon: const Icon(Icons.more_vert),
        onSelected: (c) => _act(context, ref, book, c, collectionId),
        itemBuilder: (_) => [
          for (final (action, icon, label)
              in _actions(collectionId, missing: ref.read(isMissingProvider(book.id)), book: book, downloading: ref.read(absDownloadsProvider).isRunning(book.id)))
            PopupMenuItem(value: action, child: ListTile(leading: Icon(icon), title: Text(label))),
        ],
      );
}

/// "Downloading 40%", "Downloaded", "Download stopped": a server book's
/// download, for its list entry and spine. Null while it only streams.
String? downloadLabel(Book book, DownloadProgress? p) {
  if (p != null) {
    if (p.failed) return 'Download stopped';
    final f = p.fraction;
    return f == null ? 'Downloading…' : 'Downloading ${(f * 100).floor()}%';
  }
  return book.audioStatus == AudioStatus.local ? 'Downloaded' : null;
}

/// Downloads a server book, saying so if it can't.
Future<void> downloadServerBook(BuildContext context, WidgetRef ref, Book book, {bool anyNetwork = false}) async {
  final messenger = ScaffoldMessenger.of(context);
  final downloads = ref.read(absDownloadsProvider);
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(SnackBar(content: Text('Downloading "${book.title}"…')));
  await downloads.download(book, anyNetwork: anyNetwork);
  final error = downloads.progress.value[book.id]?.error ?? downloads.lastError[book.id];
  messenger.hideCurrentSnackBar();
  if (error == null) {
    messenger.showSnackBar(SnackBar(content: Text('"${book.title}" is downloaded. It plays without a connection.')));
  } else if (context.mounted) {
    final wifi = error is AbsWaitingForWifi;
    showServerError(context, ref, error,
        serverId: book.serverId,
        doing: wifi ? '"${book.title}" isn\'t downloading' : 'Couldn\'t download "${book.title}"',
        retry: () => downloadServerBook(context, ref, book, anyNetwork: wifi),
        retryLabel: wifi ? 'Download anyway' : 'Try again');
  }
}
