import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models.dart';
import '../../media/metadata/audio_metadata.dart';
import '../../providers.dart';
import '../common/color_picker.dart';
import 'relink_flow.dart';
import '../../sources/abs/abs_providers.dart';
import '../../sources/abs/server_details.dart';
import '../../sync/sync_providers.dart';
import 'download_from_sync.dart';

/// Genres offered by the Swift app's editor.
const genreOptions = ['Fantasy', 'Sci-Fi', 'Romance', 'Thriller', 'Non-Fiction', 'Horror', 'Mystery', 'Biography', 'Historical', 'Comedy'];

/// Edit a book's details, cassette colors and pictures, as in the Swift
/// app's BookEditView. Nothing is saved until Save; Cancel discards
/// everything, pictures included.
class BookEditScreen extends ConsumerStatefulWidget {
  const BookEditScreen({super.key, required this.book});
  final Book book;

  @override
  ConsumerState<BookEditScreen> createState() => _BookEditScreenState();
}

/// A picture as it stands in the editor: unchanged, replaced, or removed.
class _Picture {
  _Picture(this.current);
  final BookArt? current;
  Uint8List? replacement;
  bool removed = false;

  bool get isSet => replacement != null || (current != null && !removed);
}

class _BookEditScreenState extends ConsumerState<BookEditScreen> {
  late final title = TextEditingController(text: widget.book.title);
  late final subtitle = TextEditingController(text: widget.book.subtitle);
  late final author = TextEditingController(text: widget.book.author);
  late final series = TextEditingController(text: widget.book.series);
  late final bookNumber = TextEditingController(text: widget.book.bookNumber);
  late final prompt = TextEditingController(text: widget.book.boxArtPrompt);
  late String genre = widget.book.genre;
  late Color? boxColor = _color(widget.book.customColorHex);
  late Color? textColor = _color(widget.book.customTextColorHex);
  Map<ArtKind, _Picture>? pictures;
  var saving = false;

  static Color? _color(String? hex) => switch (parseHexColor(hex)) { final v? => Color(v), null => null };

  @override
  void initState() {
    super.initState();
    title.addListener(() => setState(() {}));
    series.addListener(() => setState(() {}));
    // A server book's note offers Reset once anything differs from the server's.
    if (widget.book.isFromServer) {
      for (final c in [subtitle, author, bookNumber]) {
        c.addListener(() => setState(() {}));
      }
    }
    ref.read(libraryRepositoryProvider).getArt(widget.book.id).then((art) {
      if (!mounted) return;
      BookArt? of(ArtKind k) => art.where((a) => a.kind == k).firstOrNull;
      setState(() => pictures = {
            for (final k in [ArtKind.embedded, ArtKind.cover, ArtKind.cassetteCover, ArtKind.boxArt]) k: _Picture(of(k)),
          });
    });
  }

  @override
  void dispose() {
    for (final c in [title, subtitle, author, series, bookNumber, prompt]) {
      c.dispose();
    }
    super.dispose();
  }

  /// The square cover the book will show: a new or kept custom cover,
  /// else the one found at import.
  Future<Uint8List?> _coverBytes() async {
    final pics = pictures;
    if (pics == null) return null;
    final custom = pics[ArtKind.cover]!;
    if (custom.replacement != null) return custom.replacement;
    final art = (custom.isSet ? custom.current : null) ?? pics[ArtKind.embedded]!.current;
    if (art?.localPath == null) return null;
    final file = ref.read(fileStoreProvider).artFile(art!.localPath!);
    return await file.exists() ? file.readAsBytes() : null;
  }

  Future<void> _pickColor({required bool box}) async {
    final cover = await _coverBytes();
    if (!mounted) return;
    final picked = await showColorPicker(
      context,
      title: box ? 'Cassette box color' : 'Cassette text color',
      initial: (box ? boxColor : textColor) ?? (box ? const Color(0xFF4D4D4D) : Colors.white),
      cover: cover,
    );
    if (picked != null) setState(() => box ? boxColor = picked : textColor = picked);
  }

  Future<void> _choosePicture(ArtKind kind) async {
    final picked = await FilePicker.pickFiles(type: FileType.image);
    final path = picked.firstOrNull?.path;
    if (path == null) return;
    try {
      final bytes = await prepareImage(await File(path).readAsBytes());
      setState(() {
        pictures![kind]!
          ..replacement = bytes
          ..removed = false;
      });
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('That image couldn\'t be opened.')));
    }
  }

  Future<void> _applyTextColorToSeries() async {
    final color = textColor;
    if (color == null || series.text.trim().isEmpty) return;
    await ref.read(libraryRepositoryProvider).applyColorsToSeries(series.text.trim(), textColorHex: hexColor(color.toARGB32()));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Text color applied to "${series.text.trim()}".')));
    }
  }

  Future<void> _save() async {
    setState(() => saving = true);
    final repo = ref.read(libraryRepositoryProvider);
    final store = ref.read(fileStoreProvider);
    final b = widget.book;
    // Only what was changed here goes onto the book as it is now, so a
    // change that came from another device while editing stays.
    String? changed(String now, String was) => now == was ? null : now;
    final box = boxColor == null ? null : hexColor(boxColor!.toARGB32());
    final text = textColor == null ? null : hexColor(textColor!.toARGB32());
    await repo.updateBook(b.id, (latest) => latest.copyWith(
          title: changed(title.text.trim(), b.title),
          subtitle: changed(subtitle.text.trim(), b.subtitle),
          author: changed(author.text.trim(), b.author),
          series: changed(series.text.trim(), b.series),
          bookNumber: changed(bookNumber.text.trim(), b.bookNumber),
          genre: changed(genre, b.genre),
          customColorHex: box == b.customColorHex ? null : () => box,
          customTextColorHex: text == b.customTextColorHex ? null : () => text,
          boxArtPrompt: changed(prompt.text.trim(), b.boxArtPrompt),
        ));
    for (final MapEntry(key: kind, value: pic) in pictures!.entries) {
      if (pic.replacement case final bytes?) {
        final (hash, path) = await store.saveArt(bytes);
        await repo.saveArt(BookArt(bookId: b.id, kind: kind, sha256: hash, localPath: path));
      } else if (pic.removed && pic.current != null) {
        await repo.deleteArt(b.id, kind);
      }
    }
    if (mounted) Navigator.pop(context, true);
  }

  /// A server book: where its details come from, and a way back to them.
  Widget _serverNote(ThemeData theme) {
    final server = decodeServerDetails(widget.book.serverDetails);
    final shown = {
      ServerField.title: title.text.trim(),
      ServerField.subtitle: subtitle.text.trim(),
      ServerField.author: author.text.trim(),
      ServerField.series: series.text.trim(),
      ServerField.bookNumber: bookNumber.text.trim(),
      ServerField.genre: genre,
    };
    final changed = server != null && shown.entries.any((e) => server.containsKey(e.key) && server[e.key] != e.value);
    final name = ref.watch(absServersProvider).where((s) => s.id == widget.book.serverId).firstOrNull?.displayName ?? 'its server';
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: const Icon(Icons.cloud_outlined),
        title: Text('From $name'),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(changed ? 'Your changes stay in Cassette; the server keeps its own.' : 'Changes you make stay in Cassette; the server keeps its own.'),
          if (changed)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                style: TextButton.styleFrom(padding: EdgeInsets.zero),
                onPressed: () => setState(() {
                  title.text = server[ServerField.title] ?? title.text;
                  subtitle.text = server[ServerField.subtitle] ?? subtitle.text;
                  author.text = server[ServerField.author] ?? author.text;
                  series.text = server[ServerField.series] ?? series.text;
                  bookNumber.text = server[ServerField.bookNumber] ?? bookNumber.text;
                  genre = server[ServerField.genre] ?? genre;
                }),
                child: const Text('Reset to the server\'s'),
              ),
            ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final canSave = title.text.trim().isNotEmpty && pictures != null && !saving;
    final genres = [...genreOptions, if (genre.isNotEmpty && !genreOptions.contains(genre)) genre];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Edit book'),
        leading: IconButton(icon: const Icon(Icons.close), tooltip: 'Cancel', onPressed: () => Navigator.pop(context, false)),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(onPressed: canSave ? _save : null, child: const Text('Save')),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (ref.watch(isMissingProvider(widget.book.id)))
            Card(
              color: theme.colorScheme.errorContainer,
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: Icon(Icons.link_off, color: theme.colorScheme.onErrorContainer),
                title: Text('No audio on this device', style: TextStyle(color: theme.colorScheme.onErrorContainer)),
                trailing: Wrap(children: [
                  if (ref.watch(fileSyncProvider) != null) DownloadFromSyncButton(book: widget.book),
                  TextButton(onPressed: () => findFileFor(context, ref, widget.book), child: const Text('Find the file…')),
                ]),
              ),
            ),
          if (ref.watch(fileSyncProvider) != null && !widget.book.isFromServer) NoUploadSwitch(bookId: widget.book.id),
          if (widget.book.isFromServer) _serverNote(theme),
          const _Section('Book info'),
          _Field(controller: title, label: 'Title', error: title.text.trim().isEmpty ? 'A book needs a title' : null),
          _Field(controller: subtitle, label: 'Subtitle'),
          _Field(controller: author, label: 'Author'),
          Row(children: [
            Expanded(flex: 3, child: _Field(controller: series, label: 'Series')),
            const SizedBox(width: 12),
            Expanded(flex: 2, child: _Field(controller: bookNumber, label: 'Book number', hint: '1, 2.5, Prequel')),
          ]),
          DropdownButtonFormField<String>(
            initialValue: genre,
            decoration: const InputDecoration(labelText: 'Genre', border: OutlineInputBorder()),
            items: [
              const DropdownMenuItem(value: '', child: Text('None')),
              for (final g in genres) DropdownMenuItem(value: g, child: Text(g)),
            ],
            onChanged: (v) => setState(() => genre = v ?? ''),
          ),

          const _Section('Cassette colors'),
          _ColorRow(
            label: 'Box color',
            color: boxColor,
            onPick: () => _pickColor(box: true),
            onClear: () => setState(() => boxColor = null),
          ),
          _ColorRow(
            label: 'Text color',
            color: textColor,
            onPick: () => _pickColor(box: false),
            onClear: () => setState(() => textColor = null),
          ),
          if (textColor != null && series.text.trim().isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _applyTextColorToSeries,
                icon: const Icon(Icons.format_paint_outlined),
                label: const Text('Apply text color to the whole series'),
              ),
            ),

          if (pictures case final pics?) ...[
            const _Section('Pictures'),
            _PictureRow(
              label: 'Cover (square)',
              help: 'Shown in the library and behind the cassette. Best at 1:1, e.g. 1000 × 1000.',
              aspect: 1,
              picture: pics[ArtKind.cover]!,
              fallback: pics[ArtKind.embedded]!.current,
              onChoose: () => _choosePicture(ArtKind.cover),
              onRemove: () => setState(() => pics[ArtKind.cover]!
                ..replacement = null
                ..removed = true),
            ),
            _PictureRow(
              label: 'Cassette cover',
              help: 'Fills the cassette in the player. Best at 31:17, e.g. 1240 × 680.',
              aspect: 31 / 17,
              picture: pics[ArtKind.cassetteCover]!,
              onChoose: () => _choosePicture(ArtKind.cassetteCover),
              onRemove: () => setState(() => pics[ArtKind.cassetteCover]!
                ..replacement = null
                ..removed = true),
            ),
            _PictureRow(
              label: 'Cassette box art',
              help: 'The cassette box in the library. Best at 5.5:1, e.g. 1100 × 200.',
              aspect: 5.5,
              picture: pics[ArtKind.boxArt]!,
              onChoose: () => _choosePicture(ArtKind.boxArt),
              onRemove: () => setState(() => pics[ArtKind.boxArt]!
                ..replacement = null
                ..removed = true),
            ),
          ],

          const _Section('Box art prompt'),
          TextField(
            controller: prompt,
            minLines: 2,
            maxLines: 6,
            decoration: const InputDecoration(
              hintText: 'The prompt you used, or plan to use, to make the box art',
              border: OutlineInputBorder(),
            ),
          ),
          if (saving) ...[const SizedBox(height: 16), LinearProgressIndicator(color: theme.colorScheme.primary)],
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(0, 24, 0, 12),
        child: Text(text, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: Theme.of(context).colorScheme.primary)),
      );
}

class _Field extends StatelessWidget {
  const _Field({required this.controller, required this.label, this.hint, this.error});
  final TextEditingController controller;
  final String label;
  final String? hint;
  final String? error;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: controller,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(labelText: label, hintText: hint, errorText: error, border: const OutlineInputBorder()),
        ),
      );
}

class _ColorRow extends StatelessWidget {
  const _ColorRow({required this.label, required this.color, required this.onPick, required this.onClear});
  final String label;
  final Color? color;
  final VoidCallback onPick;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: theme.colorScheme.outline),
        ),
        child: color == null ? Icon(Icons.auto_awesome, size: 18, color: theme.colorScheme.outline) : null,
      ),
      title: Text(label),
      subtitle: Text(color == null ? 'Automatic' : hexColor(color!.toARGB32())),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (color != null) IconButton(tooltip: 'Use automatic', icon: const Icon(Icons.close), onPressed: onClear),
        OutlinedButton(onPressed: onPick, child: Text(color == null ? 'Choose' : 'Change')),
      ]),
    );
  }
}

class _PictureRow extends ConsumerWidget {
  const _PictureRow({
    required this.label,
    required this.help,
    required this.aspect,
    required this.picture,
    required this.onChoose,
    required this.onRemove,
    this.fallback,
  });
  final String label;
  final String help;
  final double aspect;
  final _Picture picture;

  /// Shown, dimmed, when there's no custom picture (the cover from import).
  final BookArt? fallback;
  final VoidCallback onChoose;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final store = ref.watch(fileStoreProvider);
    Widget? image;
    var dimmed = false;
    if (picture.replacement case final bytes?) {
      image = Image.memory(bytes, fit: BoxFit.cover);
    } else if (picture.isSet && picture.current?.localPath != null) {
      image = Image.file(store.artFile(picture.current!.localPath!), fit: BoxFit.cover);
    } else if (fallback?.localPath != null) {
      image = Image.file(store.artFile(fallback!.localPath!), fit: BoxFit.cover);
      dimmed = true;
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: theme.textTheme.bodyLarge),
        Text(dimmed ? '$help\nNow showing the cover found when the book was added.' : help, style: theme.textTheme.bodySmall),
        const SizedBox(height: 8),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              height: 72,
              width: (72 * aspect).clamp(72, 240),
              child: image == null
                  ? ColoredBox(color: theme.colorScheme.surfaceContainerHighest, child: Icon(Icons.image_outlined, color: theme.colorScheme.outline))
                  : Opacity(opacity: dimmed ? 0.5 : 1, child: image),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Wrap(spacing: 8, runSpacing: 4, children: [
              OutlinedButton.icon(
                onPressed: onChoose,
                icon: const Icon(Icons.photo_outlined),
                label: Text(picture.isSet ? 'Replace' : 'Choose'),
              ),
              if (picture.isSet)
                TextButton.icon(
                  onPressed: onRemove,
                  icon: Icon(Icons.delete_outline, color: theme.colorScheme.error),
                  label: Text('Remove', style: TextStyle(color: theme.colorScheme.error)),
                ),
            ]),
          ),
        ]),
      ]),
    );
  }
}

/// Keeps JPEG and PNG up to 4 MB as they are; anything else (HEIC from
/// the iPhone photo library, a huge PNG) is decoded, scaled to at most
/// 2000 px on its longer side and saved as PNG, so every platform can
/// show it and sync doesn't move huge files.
Future<Uint8List> prepareImage(Uint8List bytes) async {
  final mime = Artwork.sniffMime(bytes);
  if ((mime == 'image/jpeg' || mime == 'image/png') && bytes.length <= 4 * 1024 * 1024) return bytes;
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  final descriptor = await ui.ImageDescriptor.encoded(buffer);
  final longest = descriptor.width > descriptor.height ? descriptor.width : descriptor.height;
  final scale = longest > 2000 ? 2000 / longest : 1.0;
  final codec = await descriptor.instantiateCodec(
    targetWidth: (descriptor.width * scale).round(),
    targetHeight: (descriptor.height * scale).round(),
  );
  final frame = await codec.getNextFrame();
  final png = await frame.image.toByteData(format: ui.ImageByteFormat.png);
  frame.image.dispose();
  return png!.buffer.asUint8List();
}
