import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../../domain/bookmark_export.dart';
import '../../domain/models.dart';
import '../../providers.dart';
import 'bookmark_widgets.dart';

Future<void> openBookmarkNotes(BuildContext context) =>
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(builder: (_) => const BookmarkNotesScreen()));

/// Every bookmark of the playing book with its note, editable in place,
/// with search, a color filter and export, as the Swift app's
/// BookmarkNotesView.
class BookmarkNotesScreen extends ConsumerStatefulWidget {
  const BookmarkNotesScreen({super.key});

  @override
  ConsumerState<BookmarkNotesScreen> createState() => _BookmarkNotesScreenState();
}

class _BookmarkNotesScreenState extends ConsumerState<BookmarkNotesScreen> {
  var query = '';
  BookmarkColor? colorFilter;

  List<Bookmark> _filter(List<Bookmark> all) {
    final q = query.trim().toLowerCase();
    return [
      for (final b in all)
        if ((colorFilter == null || b.color == colorFilter) &&
            (q.isEmpty || b.label.toLowerCase().contains(q) || b.note.toLowerCase().contains(q)))
          b,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final all = ref.watch(currentBookmarksProvider).value ?? const <Bookmark>[];
    final book = ref.watch(nowPlayingProvider).value;
    final shown = _filter(all);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Bookmark notes'),
        actions: [
          PopupMenuButton<BookmarkColor?>(
            tooltip: 'Filter by color',
            icon: Icon(colorFilter == null ? Icons.filter_list : Icons.filter_list_alt,
                color: colorFilter == null ? null : bookmarkColorFor(colorFilter!, theme.brightness)),
            onSelected: (c) => setState(() => colorFilter = c),
            itemBuilder: (_) => [
              CheckedPopupMenuItem(value: null, checked: colorFilter == null, child: const Text('All colors')),
              const PopupMenuDivider(),
              for (final c in BookmarkColor.values)
                CheckedPopupMenuItem(
                  value: c,
                  checked: colorFilter == c,
                  child: Row(children: [
                    Icon(Icons.bookmark, color: bookmarkColorFor(c, theme.brightness)),
                    const SizedBox(width: 8),
                    Text(colorName(c)),
                  ]),
                ),
            ],
          ),
          IconButton(
            tooltip: 'Export',
            icon: const Icon(Icons.ios_share),
            onPressed: shown.isEmpty ? null : () => _export(context, shown, book?.title),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(60),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: SearchBar(
              hintText: 'Search notes',
              leading: const Icon(Icons.search),
              elevation: const WidgetStatePropertyAll(0),
              onChanged: (v) => setState(() => query = v),
            ),
          ),
        ),
      ),
      body: all.isEmpty
          ? const Center(child: Text('No bookmarks yet. Add one from the player.'))
          : shown.isEmpty
              ? const Center(child: Text('No bookmarks match.'))
              : ListView.separated(
                  keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  itemCount: shown.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, i) => _NoteCard(key: ValueKey(shown[i].id), bookmark: shown[i]),
                ),
    );
  }

  Future<void> _export(BuildContext context, List<Bookmark> bookmarks, String? title) =>
      Navigator.of(context).push(MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => _ExportScreen(bookmarks: bookmarks, bookTitle: title),
      ));
}

/// A bookmark with its note as an always-editable field. Changes save
/// half a second after typing stops, and at once when the card goes away.
class _NoteCard extends ConsumerStatefulWidget {
  const _NoteCard({super.key, required this.bookmark});
  final Bookmark bookmark;

  @override
  ConsumerState<_NoteCard> createState() => _NoteCardState();
}

class _NoteCardState extends ConsumerState<_NoteCard> {
  late final note = TextEditingController(text: widget.bookmark.note);
  Timer? _debounce;
  late final _repo = ref.read(libraryRepositoryProvider);

  void _save() {
    _debounce?.cancel();
    final text = note.text;
    if (text != widget.bookmark.note) _repo.saveBookmark(widget.bookmark.copyWith(note: text));
  }

  @override
  void dispose() {
    _save(); // flush a pending edit
    note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final b = widget.bookmark;
    final color = bookmarkColorFor(b.color, theme.brightness);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.bookmark, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(child: Text(b.label, style: theme.textTheme.titleSmall?.copyWith(color: color))),
          Icon(Icons.schedule, size: 14, color: theme.colorScheme.outline),
          const SizedBox(width: 4),
          Text(bookmarkTime(b.time), style: theme.textTheme.bodySmall),
        ]),
        TextField(
          controller: note,
          minLines: 1,
          maxLines: null,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(hintText: 'Add a note…', border: InputBorder.none, isDense: true),
          onChanged: (_) {
            _debounce?.cancel();
            _debounce = Timer(const Duration(milliseconds: 500), _save);
          },
        ),
      ]),
    );
  }
}

/// Pick a format, see the text, then share it or copy it. Unlike the
/// Swift app, switching format regenerates the text.
class _ExportScreen extends StatefulWidget {
  const _ExportScreen({required this.bookmarks, this.bookTitle});
  final List<Bookmark> bookmarks;
  final String? bookTitle;

  @override
  State<_ExportScreen> createState() => _ExportScreenState();
}

class _ExportScreenState extends State<_ExportScreen> {
  var format = NotesFormat.markdown;
  final _shareButton = GlobalKey();

  String get text => exportNotes(widget.bookmarks, format, bookTitle: widget.bookTitle);

  Future<void> _share() async {
    // iPad and macOS anchor the share sheet to the button.
    final box = _shareButton.currentContext?.findRenderObject() as RenderBox?;
    final origin = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
    final name = '${(widget.bookTitle ?? 'Bookmark').replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')} notes.${format.extension}';
    // As a file where the platform can share files, so it opens in the
    // right app; Linux can only share text.
    await SharePlus.instance.share(Platform.isLinux
        ? ShareParams(text: text, subject: 'Bookmark notes', sharePositionOrigin: origin)
        : ShareParams(
            files: [XFile.fromData(Uint8List.fromList(utf8.encode(text)), mimeType: format.mimeType, name: name)],
            fileNameOverrides: [name],
            subject: 'Bookmark notes',
            sharePositionOrigin: origin,
          ));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Export notes'),
          actions: [
            IconButton(
              tooltip: 'Copy',
              icon: const Icon(Icons.copy),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: text));
                if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied.')));
              },
            ),
            IconButton(key: _shareButton, tooltip: 'Share', icon: const Icon(Icons.ios_share), onPressed: _share),
          ],
        ),
        body: Column(children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: SegmentedButton<NotesFormat>(
              segments: [for (final f in NotesFormat.values) ButtonSegment(value: f, label: Text(f.label))],
              selected: {format},
              showSelectedIcon: false,
              onSelectionChanged: (v) => setState(() => format = v.single),
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: SizedBox(
                width: double.infinity,
                // Monospaced, as the Swift app's preview, with emoji fonts
                // behind it for the color markers. (On the iOS simulator
                // Flutter draws those emoji as boxes in any font; the
                // exported text itself is right.)
                child: SelectableText(text,
                    style: TextStyle(
                      fontFamily: Platform.isIOS || Platform.isMacOS ? 'Menlo' : 'monospace',
                      fontFamilyFallback: const ['Apple Color Emoji', 'Noto Color Emoji', 'Segoe UI Emoji'],
                      fontSize: 13,
                    )),
              ),
            ),
          ),
        ]),
      );
}
