import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/bookmark_export.dart' show bookmarkTime;
import '../../domain/models.dart';
import '../../providers.dart';
import 'bookmark_notes_screen.dart';

/// The Swift app's bookmark colors (iOS system colors); "default" is
/// white in dark mode and black in light, as there.
Color bookmarkColorFor(BookmarkColor c, Brightness brightness) => switch (c) {
      BookmarkColor.red => const Color(0xFFFF3B30),
      BookmarkColor.orange => const Color(0xFFFF9500),
      BookmarkColor.yellow => const Color(0xFFFFCC00),
      BookmarkColor.green => const Color(0xFF34C759),
      BookmarkColor.blue => const Color(0xFF007AFF),
      BookmarkColor.purple => const Color(0xFFAF52DE),
      BookmarkColor.pink => const Color(0xFFFF2D55),
      BookmarkColor.defaultColor => brightness == Brightness.dark ? Colors.white : Colors.black,
    };

String colorName(BookmarkColor c) => c == BookmarkColor.defaultColor ? 'Default' : c.storageName[0].toUpperCase() + c.storageName.substring(1);

/// Adds a bookmark where the book is now ([existing] null), or edits one:
/// label, note and color, as the Swift app's BookmarkCreationView and
/// BookmarkEditView (which here can also change the color).
Future<void> showBookmarkEditor(BuildContext context, {Bookmark? existing}) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _BookmarkEditor(existing: existing),
    );

class _BookmarkEditor extends ConsumerStatefulWidget {
  const _BookmarkEditor({this.existing});
  final Bookmark? existing;

  @override
  ConsumerState<_BookmarkEditor> createState() => _BookmarkEditorState();
}

class _BookmarkEditorState extends ConsumerState<_BookmarkEditor> {
  late final label = TextEditingController(text: widget.existing?.label ?? '');
  late final note = TextEditingController(text: widget.existing?.note ?? '');
  late var color = widget.existing?.color ?? BookmarkColor.defaultColor;

  /// Fixed when the sheet opens, so the bookmark is where the user tapped
  /// rather than wherever playback has got to by the time they save.
  late final Duration at = widget.existing?.time ?? ref.read(audioHandlerProvider).position;

  @override
  void dispose() {
    label.dispose();
    note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final editing = widget.existing != null;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Text(editing ? 'Edit bookmark' : 'New bookmark', style: theme.textTheme.titleMedium),
            const Spacer(),
            Icon(Icons.schedule, size: 16, color: theme.colorScheme.outline),
            const SizedBox(width: 4),
            Text(bookmarkTime(at), style: theme.textTheme.bodySmall),
          ]),
          const SizedBox(height: 16),
          TextField(
            controller: label,
            autofocus: !editing,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              labelText: 'Label',
              hintText: editing ? null : 'e.g. Great quote (leave empty to use the time)',
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: note,
            minLines: 3,
            maxLines: 8,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Note (optional)', border: OutlineInputBorder(), alignLabelWithHint: true),
          ),
          const SizedBox(height: 16),
          Text('Color', style: theme.textTheme.labelLarge),
          const SizedBox(height: 8),
          // All eight in one row, as in the Swift app.
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            for (final c in BookmarkColor.values)
              Semantics(
                label: colorName(c),
                selected: c == color,
                button: true,
                child: GestureDetector(
                  onTap: () => setState(() => color = c),
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: c == color ? theme.colorScheme.onSurface : Colors.transparent, width: 2),
                    ),
                    padding: const EdgeInsets.all(3),
                    child: DecoratedBox(
                      decoration: BoxDecoration(shape: BoxShape.circle, color: bookmarkColorFor(c, theme.brightness)),
                      child: c == color
                          ? Icon(Icons.check, size: 16, color: c == BookmarkColor.yellow || (c == BookmarkColor.defaultColor && theme.brightness == Brightness.dark) ? Colors.black : Colors.white)
                          : null,
                    ),
                  ),
                ),
              ),
          ]),
          const SizedBox(height: 4),
          Text('Default follows light or dark mode.', style: theme.textTheme.bodySmall),
          const SizedBox(height: 16),
          Row(children: [
            if (editing)
              TextButton.icon(
                icon: const Icon(Icons.history_edu),
                label: const Text('All notes'),
                onPressed: () {
                  Navigator.pop(context);
                  openBookmarkNotes(context);
                },
              ),
            const Spacer(),
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: () async {
                await _commit();
                if (context.mounted) Navigator.pop(context);
              },
              child: const Text('Save'),
            ),
          ]),
        ]),
      ),
    );
  }

  Future<void> _commit() async {
    final existing = widget.existing;
    if (existing == null) {
      // Bookmarked at the moment the sheet opened.
      final controller = ref.read(playbackControllerProvider);
      await controller.addBookmark(label: label.text, color: color, note: note.text, at: at);
    } else {
      await ref.read(playbackControllerProvider).updateBookmark(existing.copyWith(
            label: label.text.trim().isEmpty ? existing.label : label.text.trim(),
            note: note.text.trim(),
            color: color,
          ));
    }
  }
}

/// Bookmarks within 10 s of where the book is, above the cassette, as
/// the Swift app's BookmarkTimelineView. Rebuilds only when that set
/// changes, not on every position tick.
class BookmarkTimeline extends ConsumerWidget {
  const BookmarkTimeline({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bookmarks = ref.watch(currentBookmarksProvider).value ?? const <Bookmark>[];
    final handler = ref.watch(audioHandlerProvider);
    final theme = Theme.of(context);
    List<Bookmark> near(Duration p) => [for (final b in bookmarks) if ((b.time - p).abs() <= const Duration(seconds: 10)) b];
    return SizedBox(
      height: 44,
      child: bookmarks.isEmpty
          ? null
          : StreamBuilder<List<Bookmark>>(
              stream: handler.positionStream.map(near).distinct((a, b) => a.map((x) => x.id).join() == b.map((x) => x.id).join()),
              initialData: near(handler.position),
              builder: (_, snap) => AnimatedSwitcher(
                duration: const Duration(milliseconds: 400),
                child: Row(
                  key: ValueKey(snap.data!.map((b) => b.id).join()),
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (final b in snap.data!)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.bookmark, size: 20, color: bookmarkColorFor(b.color, theme.brightness)),
                          Text(b.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(color: bookmarkColorFor(b.color, theme.brightness))),
                        ]),
                      ),
                  ],
                ),
              ),
            ),
    );
  }
}
