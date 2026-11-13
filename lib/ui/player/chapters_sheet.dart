import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../playback/book_chapters.dart';
import '../../providers.dart';
import 'time_format.dart';

/// The book's chapters, the one playing marked, opened scrolled to it.
/// Tap a chapter to jump there. (Bookmarks join this list in the next
/// part of Phase 3, as in the Swift app's "Bookmarks & Chapters".)
Future<void> showChapters(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const _ChaptersSheet(),
    );

class _ChaptersSheet extends ConsumerStatefulWidget {
  const _ChaptersSheet();

  @override
  ConsumerState<_ChaptersSheet> createState() => _ChaptersSheetState();
}

class _ChaptersSheetState extends ConsumerState<_ChaptersSheet> {
  static const _rowHeight = 56.0;
  late final ScrollController scroll;

  @override
  void initState() {
    super.initState();
    final controller = ref.read(playbackControllerProvider);
    final i = chapterIndexAt(controller.chapters.value, ref.read(audioHandlerProvider).position) ?? 0;
    // Start with the current chapter in view, a couple of rows down.
    scroll = ScrollController(initialScrollOffset: (i - 2).clamp(0, 1 << 20) * _rowHeight);
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(playbackControllerProvider);
    final handler = ref.watch(audioHandlerProvider);
    final chapters = controller.chapters.value;
    final theme = Theme.of(context);
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.75,
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(children: [
            Text('Chapters', style: theme.textTheme.titleMedium),
            const Spacer(),
            Text('${chapters.length}', style: theme.textTheme.bodySmall),
          ]),
        ),
        Expanded(
          child: StreamBuilder<int?>(
            stream: handler.positionStream.map((p) => chapterIndexAt(chapters, p)).distinct(),
            initialData: chapterIndexAt(chapters, handler.position),
            builder: (_, snap) => ListView.builder(
              controller: scroll,
              itemExtent: _rowHeight,
              itemCount: chapters.length,
              itemBuilder: (_, i) {
                final c = chapters[i];
                final current = i == snap.data;
                final color = current ? theme.colorScheme.primary : null;
                return ListTile(
                  selected: current,
                  leading: SizedBox(
                    width: 28,
                    child: current
                        ? Icon(Icons.volume_up_rounded, color: color, semanticLabel: 'Playing')
                        : Text('${i + 1}', textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
                  ),
                  title: Text(c.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: Text(formatClock(c.start),
                      style: theme.textTheme.bodySmall?.copyWith(color: color, fontFeatures: const [FontFeature.tabularFigures()])),
                  onTap: () {
                    controller.seek(c.start);
                    Navigator.pop(context);
                  },
                );
              },
            ),
          ),
        ),
      ]),
    );
  }
}
