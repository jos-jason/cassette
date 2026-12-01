import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models.dart';
import '../../providers.dart';
import '../../sync/sync_providers.dart';
import 'format.dart';

/// "Download" for a book that came from another device through sync: its
/// audio is fetched from the server or folder (when that device has sent it).
class DownloadFromSyncButton extends ConsumerWidget {
  const DownloadFromSyncButton({super.key, required this.book});

  final Book book;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final files = ref.watch(fileSyncProvider);
    if (files == null) return const SizedBox.shrink();
    return ValueListenableBuilder(
      valueListenable: files.progress,
      builder: (context, all, _) {
        final p = all[book.id];
        if (p != null && !p.failed) {
          return Row(mainAxisSize: MainAxisSize.min, children: [
            Text(p.total > 0 ? '${formatBytes(p.done)} of ${formatBytes(p.total)}' : 'Starting…'),
            IconButton(tooltip: 'Cancel', icon: const Icon(CupertinoIcons.xmark, size: 18), onPressed: () => files.cancel(book.id)),
          ]);
        }
        return TextButton(
          onPressed: () async {
            final messenger = ScaffoldMessenger.of(context);
            final problem = await files.downloadBook(book);
            if (problem != null) messenger.showSnackBar(SnackBar(content: Text(problem)));
          },
          child: const Text('Download'),
        );
      },
    );
  }
}

/// "Don't send this book's audio": it stays on this device only.
class NoUploadSwitch extends ConsumerStatefulWidget {
  const NoUploadSwitch({super.key, required this.bookId});

  final String bookId;

  @override
  ConsumerState<NoUploadSwitch> createState() => _NoUploadSwitchState();
}

class _NoUploadSwitchState extends ConsumerState<NoUploadSwitch> {
  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final off = settings.noUploadBooks.contains(widget.bookId);
    return SwitchListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 20),
      title: const Text('Don\'t send this book\'s audio'),
      subtitle: const Text('Keeps it off the server or sync folder. Your other devices will still see the book.'),
      value: off,
      onChanged: (v) {
        final set = settings.noUploadBooks;
        v ? set.add(widget.bookId) : set.remove(widget.bookId);
        settings.noUploadBooks = set;
        setState(() {});
        if (!v) ref.read(fileSyncProvider)?.run(force: true);
      },
    );
  }
}
