import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/bookmark_export.dart' show bookmarkTime;
import '../../domain/models.dart';
import '../../playback/book_chapters.dart';
import '../../providers.dart';
import '../bookmarks/bookmark_notes_screen.dart';
import '../bookmarks/bookmark_widgets.dart';
import '../common/cassette_icons.dart';
import '../common/ios_widgets.dart';
import '../library/book_tile.dart' show menuRow;
import '../theme.dart';
import 'time_format.dart';

/// "Bookmarks & Chapters", as in the Swift app: bookmarks first (tap to
/// jump, swipe to delete, long press or ⋮ to edit), then chapters with
/// the one playing marked, opened scrolled to it.
Future<void> showChapters(BuildContext context) => showCassetteSheet<void>(
  context,
  builder: (_) => const _BookmarksAndChapters(),
);

class _BookmarksAndChapters extends ConsumerStatefulWidget {
  const _BookmarksAndChapters();

  @override
  ConsumerState<_BookmarksAndChapters> createState() =>
      _BookmarksAndChaptersState();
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
    final bookmarks =
        ref.watch(currentBookmarksProvider).value ?? const <Bookmark>[];
    final theme = Theme.of(context);

    return FractionallySizedBox(
      heightFactor: 0.94,
      child: Column(
        children: [
          SheetHeader(
            'Bookmarks & Chapters',
            leading: Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: BarButton(
                  tooltip: 'Bookmark notes',
                  icon: null,
                  onPressed: bookmarks.isEmpty
                      ? null
                      : () {
                          Navigator.pop(context);
                          openBookmarkNotes(context);
                        },
                  child: QuillIcon(
                    size: 22,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
              ),
            ),
            trailing: BarTextButton(
              'Done',
              alignment: Alignment.centerRight,
              onPressed: () => Navigator.pop(context),
            ),
          ),
          Expanded(
            child: StreamBuilder<int?>(
              stream: handler.positionStream
                  .map((p) => chapterIndexAt(chapters, p))
                  .distinct(),
              initialData: chapterIndexAt(chapters, handler.position),
              builder: (_, snap) => ListView(
                padding: const EdgeInsets.only(bottom: 32),
                children: [
                  const SectionHeader('Bookmarks'),
                  if (bookmarks.isEmpty)
                    GroupedRow(
                      first: true,
                      last: true,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                        child: Text(
                          'No bookmarks yet — tap the bookmark button while playing',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: CassettePalette.of(context).secondary,
                          ),
                        ),
                      ),
                    ),
                  for (final (i, b) in bookmarks.indexed)
                    GroupedRow(
                      first: i == 0,
                      last: i == bookmarks.length - 1,
                      indent: 56,
                      child: _BookmarkRow(bookmark: b),
                    ),
                  if (chapters.isNotEmpty) ...[
                    const SectionHeader('Chapters'),
                    for (final (i, c) in chapters.indexed)
                      GroupedRow(
                        key: i == snap.data ? _currentChapter : null,
                        first: i == 0,
                        last: i == chapters.length - 1,
                        indent: 56,
                        color: i == snap.data
                            ? theme.colorScheme.onSurface.withValues(alpha: 0.1)
                            : null,
                        child: _chapterRow(context, c, current: i == snap.data),
                      ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _chapterRow(BuildContext context, Chapter c, {required bool current}) {
    final theme = Theme.of(context);
    final secondary = CassettePalette.of(context).secondary;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 20),
      selected: current,
      selectedTileColor: Colors.transparent,
      horizontalTitleGap: 12,
      leading: SizedBox(
        width: 24,
        child: current
            ? const Icon(
                CupertinoIcons.speaker_2_fill,
                size: 20,
                semanticLabel: 'Playing',
              )
            : const Icon(CupertinoIcons.book_fill, size: 18),
      ),
      title: Text(
        c.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: current ? const TextStyle(fontWeight: FontWeight.w600) : null,
      ),
      subtitle: Text(
        current
            ? '${formatClock(c.start)}  ·  Now playing'
            : formatClock(c.start),
        style: theme.textTheme.bodySmall?.copyWith(
          color: current ? theme.colorScheme.onSurface : secondary,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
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
        color: CassettePalette.of(context).red,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 24),
        child: const Icon(CupertinoIcons.trash, color: Colors.white),
      ),
      onDismissed: (_) =>
          ref.read(playbackControllerProvider).deleteBookmark(b),
      child: ListTile(
        contentPadding: const EdgeInsets.only(left: 20, right: 8),
        horizontalTitleGap: 12,
        leading: SizedBox(
          width: 24,
          child: Icon(CupertinoIcons.bookmark_fill, color: color, size: 20),
        ),
        title: Text(
          b.label,
          style: TextStyle(color: color),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: b.note.isEmpty
            ? null
            : Text(b.note, maxLines: 2, overflow: TextOverflow.ellipsis),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(bookmarkTime(b.time), style: theme.textTheme.bodySmall),
            PopupMenuButton<String>(
              tooltip: 'More',
              icon: Icon(
                CupertinoIcons.ellipsis,
                size: 18,
                color: CassettePalette.of(context).secondary,
              ),
              onSelected: (v) => _act(context, ref, v),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'edit',
                  child: menuRow(
                    context,
                    CupertinoIcons.pencil,
                    'Edit bookmark',
                  ),
                ),
                PopupMenuItem(
                  value: 'notes',
                  child: Row(
                    children: [
                      const QuillIcon(size: 18),
                      const SizedBox(width: 12),
                      const Text('View notes'),
                    ],
                  ),
                ),
                PopupMenuItem(
                  value: 'delete',
                  child: menuRow(
                    context,
                    CupertinoIcons.trash,
                    'Delete',
                    destructive: true,
                  ),
                ),
              ],
            ),
          ],
        ),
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
        ref.read(playbackControllerProvider).deleteBookmark(bookmark);
    }
  }
}
