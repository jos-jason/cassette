import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/bookmark_export.dart' show bookmarkTime;
import '../../domain/models.dart';
import '../../playback/book_chapters.dart';
import '../../providers.dart';
import '../bookmarks/bookmark_notes_screen.dart';
import '../bookmarks/bookmark_widgets.dart';
import 'time_format.dart';

/// "Bookmarks & Chapters", as in the Swift app: bookmarks first (tap to
/// jump, swipe to delete, long press or ⋮ to edit), then chapters with
/// the one playing marked, opened scrolled to it.
Future<void> showChapters(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const _BookmarksAndChapters(),
    );

class _BookmarksAndChapters extends ConsumerStatefulWidget {
  const _BookmarksAndChapters();

  @override
  ConsumerState<_BookmarksAndChapters> createState() => _BookmarksAndChaptersState();
}

class _BookmarksAndChaptersState extends ConsumerState<_BookmarksAndChapters> {
  final _currentChapter = GlobalKey();

  @override
  void initState() {
    super.initState();
    // Start with the current chapter in view.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final c = _currentChapter.currentContext;
      if (c != null && c.mounted) Scrollable.ensureVisible(c, alignment: 0.3);
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(playbackControllerProvider);
    final handler = ref.watch(audioHandlerProvider);
    final chapters = controller.chapters.value;
    final bookmarks = ref.watch(currentBookmarksProvider).value ?? const <Bookmark>[];
    final theme = Theme.of(context);

    Widget header(String text, {Widget? trailing}) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
          child: Row(children: [
            Text(text, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
            const Spacer(),
            ?trailing,
          ]),
        );

    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.8,
      child: StreamBuilder<int?>(
        stream: handler.positionStream.map((p) => chapterIndexAt(chapters, p)).distinct(),
        initialData: chapterIndexAt(chapters, handler.position),
        builder: (_, snap) => ListView(children: [
          header(
            'Bookmarks',
            trailing: IconButton(
              tooltip: 'Bookmark notes',
              icon: const Icon(Icons.history_edu),
              onPressed: bookmarks.isEmpty
                  ? null
                  : () {
                      Navigator.pop(context);
                      openBookmarkNotes(context);
                    },
            ),
          ),
          if (bookmarks.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text('No bookmarks yet. Tap the bookmark button while listening.', style: theme.textTheme.bodySmall),
            ),
          for (final b in bookmarks) _BookmarkRow(bookmark: b),
          if (chapters.isNotEmpty) ...[
            header('Chapters', trailing: Padding(padding: const EdgeInsets.only(right: 8), child: Text('${chapters.length}'))),
            for (final (i, c) in chapters.indexed) _chapterRow(context, i, c, current: i == snap.data),
          ],
          const SizedBox(height: 16),
        ]),
      ),
    );
  }

  Widget _chapterRow(BuildContext context, int i, Chapter c, {required bool current}) {
    final theme = Theme.of(context);
    final color = current ? theme.colorScheme.primary : null;
    return ListTile(
      key: current ? _currentChapter : null,
      selected: current,
      leading: SizedBox(
        width: 28,
        child: current
            ? Icon(Icons.volume_up_rounded, color: color, semanticLabel: 'Playing')
            : Text('${i + 1}', textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
      ),
      title: Text(c.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: current ? const Text('Now playing') : null,
      trailing: Text(formatClock(c.start),
          style: theme.textTheme.bodySmall?.copyWith(color: color, fontFeatures: const [FontFeature.tabularFigures()])),
      onTap: () async {
        // As in the Swift app, picking a chapter also starts playback.
        final controller = ref.read(playbackControllerProvider);
        await controller.seek(c.start);
        if (!ref.read(audioHandlerProvider).playing) await controller.togglePlay();
        if (context.mounted) Navigator.pop(context);
      },
    );
  }
}

class _BookmarkRow extends ConsumerWidget {
  const _BookmarkRow({required this.bookmark});
  final Bookmark bookmark;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final b = bookmark;
    final color = bookmarkColorFor(b.color, theme.brightness);
    return Dismissible(
      key: ValueKey(b.id),
      direction: DismissDirection.endToStart,
      background: Container(
        color: theme.colorScheme.errorContainer,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 24),
        child: Icon(Icons.delete_outline, color: theme.colorScheme.onErrorContainer),
      ),
      onDismissed: (_) => ref.read(libraryRepositoryProvider).deleteBookmark(b.id),
      child: ListTile(
        leading: Icon(Icons.bookmark, color: color),
        title: Text(b.label, style: TextStyle(color: color), maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: b.note.isEmpty ? null : Text(b.note, maxLines: 2, overflow: TextOverflow.ellipsis),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(bookmarkTime(b.time), style: theme.textTheme.bodySmall),
          PopupMenuButton<String>(
            tooltip: 'More',
            onSelected: (v) => _act(context, ref, v),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'edit', child: ListTile(leading: Icon(Icons.edit_outlined), title: Text('Edit bookmark'))),
              PopupMenuItem(value: 'notes', child: ListTile(leading: Icon(Icons.history_edu), title: Text('View notes'))),
              PopupMenuItem(value: 'delete', child: ListTile(leading: Icon(Icons.delete_outline), title: Text('Delete'))),
            ],
          ),
        ]),
        onTap: () {
          ref.read(playbackControllerProvider).seek(b.time);
          Navigator.pop(context);
        },
        onLongPress: () => _act(context, ref, 'edit'),
      ),
    );
  }

  void _act(BuildContext context, WidgetRef ref, String action) {
    switch (action) {
      case 'edit':
        showBookmarkEditor(context, existing: bookmark);
      case 'notes':
        Navigator.pop(context);
        openBookmarkNotes(context);
      case 'delete':
        ref.read(libraryRepositoryProvider).deleteBookmark(bookmark.id);
    }
  }
}
