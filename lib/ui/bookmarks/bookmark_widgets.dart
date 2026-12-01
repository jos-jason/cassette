import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/bookmark_export.dart' show bookmarkTime;
import '../../domain/models.dart';
import '../../providers.dart';
import '../common/cassette_icons.dart';
import '../common/ios_widgets.dart';
import '../theme.dart';
import 'bookmark_notes_screen.dart';

/// The Swift app's bookmark colors (iOS system colors); "default" is
/// white in dark mode and black in light, as there.
Color bookmarkColorFor(BookmarkColor c, Brightness brightness) {
  final dark = brightness == Brightness.dark;
  return switch (c) {
    BookmarkColor.red => Color(dark ? 0xFFFF453A : 0xFFFF3B30),
    BookmarkColor.orange => Color(dark ? 0xFFFF9F0A : 0xFFFF9500),
    BookmarkColor.yellow => Color(dark ? 0xFFFFD60A : 0xFFFFCC00),
    BookmarkColor.green => Color(dark ? 0xFF30D158 : 0xFF34C759),
    BookmarkColor.blue => Color(dark ? 0xFF0A84FF : 0xFF007AFF),
    BookmarkColor.purple => Color(dark ? 0xFFBF5AF2 : 0xFFAF52DE),
    BookmarkColor.pink => Color(dark ? 0xFFFF375F : 0xFFFF2D55),
    BookmarkColor.defaultColor => dark ? Colors.white : Colors.black,
  };
}

String colorName(BookmarkColor c) => c == BookmarkColor.defaultColor ? 'Default' : c.storageName[0].toUpperCase() + c.storageName.substring(1);

/// Adds a bookmark where the book is now ([existing] null), or edits one:
/// label, note and color, as the Swift app's BookmarkCreationView and
/// BookmarkEditView (which here can also change the color).
Future<void> showBookmarkEditor(BuildContext context, {Bookmark? existing}) =>
    showCassetteSheet<void>(context, builder: (_) => _BookmarkEditor(existing: existing));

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
    final secondary = CassettePalette.of(context).secondary;
    final editing = widget.existing != null;
    return FractionallySizedBox(
      heightFactor: 0.94,
      child: Column(children: [
        SheetHeader(
          editing ? 'Edit Bookmark' : 'New Bookmark',
          leading: BarTextButton('Cancel', alignment: Alignment.centerLeft, onPressed: () => Navigator.pop(context)),
          trailing: BarTextButton('Save', alignment: Alignment.centerRight, onPressed: () async {
            await _commit();
            if (context.mounted) Navigator.pop(context);
          }),
        ),
        Expanded(
          child: ListView(
            padding: EdgeInsets.only(bottom: 32 + MediaQuery.viewInsetsOf(context).bottom),
            children: [
              GroupedSection(header: 'Label', children: [
                TextField(
                  controller: label,
                  autofocus: !editing,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(hintText: editing ? 'Bookmark label' : 'e.g. Great quote, Chapter note...'),
                ),
              ]),
              GroupedSection(
                header: editing ? 'Note' : 'Note (Optional)',
                footer: editing ? null : 'You can add more details about this bookmark or leave it blank. An empty label becomes the time.',
                children: [
                  TextField(
                    controller: note,
                    minLines: 3,
                    maxLines: 8,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(hintText: 'Add an optional note...'),
                  ),
                ],
              ),
              GroupedSection(
                header: 'Color',
                footer: 'Default follows your current light/dark mode.',
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                    // All eight in one row, as in the Swift app.
                    child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                      for (final c in BookmarkColor.values)
                        Flexible(
                          child: Semantics(
                            label: colorName(c),
                            selected: c == color,
                            button: true,
                            child: GestureDetector(
                              onTap: () => setState(() => color = c),
                              child: Container(
                                width: 38,
                                height: 38,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(color: c == color ? theme.colorScheme.onSurface : Colors.transparent, width: 2),
                                ),
                                padding: const EdgeInsets.all(3),
                                child: DecoratedBox(
                                  decoration: BoxDecoration(shape: BoxShape.circle, color: bookmarkColorFor(c, theme.brightness)),
                                  child: c == color
                                      ? Icon(CupertinoIcons.checkmark_alt,
                                          size: 16,
                                          color: c == BookmarkColor.yellow || (c == BookmarkColor.defaultColor && theme.brightness == Brightness.dark)
                                              ? Colors.black
                                              : Colors.white)
                                      : null,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ]),
                  ),
                ],
              ),
              if (editing)
                GroupedSection(header: 'Bookmark Info', children: [
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                    leading: Icon(CupertinoIcons.clock_fill, color: secondary, size: 20),
                    title: Text('Time: ${bookmarkTime(at)}', style: TextStyle(color: secondary)),
                  ),
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                    leading: const QuillIcon(size: 18),
                    title: const Text('View All Notes'),
                    trailing: Icon(CupertinoIcons.chevron_forward, size: 16, color: secondary),
                    onTap: () {
                      Navigator.pop(context);
                      openBookmarkNotes(context);
                    },
                  ),
                ])
              else
                SectionFooter('At ${bookmarkTime(at)}'),
            ],
          ),
        ),
      ]),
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
                          Icon(CupertinoIcons.bookmark_fill, size: 20, color: bookmarkColorFor(b.color, theme.brightness)),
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
