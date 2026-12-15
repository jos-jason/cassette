import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../art/art_providers.dart';
import '../../domain/models.dart';
import '../../media/metadata/audio_metadata.dart';
import '../../providers.dart';
import '../common/color_picker.dart';
import '../common/ios_widgets.dart';
import '../theme.dart';
import 'generate_box_art_screen.dart';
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

  Future<void> _generateBoxArt() async {
    final typed = prompt.text.trim();
    final made = await generateBoxArt(
      context,
      initialPrompt: typed.isNotEmpty
          ? typed
          : defaultBoxArtPrompt(title: title.text.trim(), author: author.text.trim(), genre: genre),
    );
    if (made == null || !mounted) return;
    setState(() {
      pictures![ArtKind.boxArt]!
        ..replacement = made.bytes
        ..removed = false;
      prompt.text = made.prompt;
    });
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
      margin: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: ListTile(
        leading: const Icon(CupertinoIcons.cloud),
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
    final c = CassettePalette.of(context);
    return Scaffold(
      backgroundColor: c.grouped,
      appBar: AppBar(
        title: const Text('Edit Book'),
        automaticallyImplyLeading: false,
        leadingWidth: BarTextButton.leadingWidth,
        leading: BarTextButton('Cancel', onPressed: () => Navigator.pop(context, false)),
        actions: [BarTextButton('Save', onPressed: canSave ? _save : null)],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          if (ref.watch(isMissingProvider(widget.book.id)))
            Card(
              margin: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: ListTile(
                leading: Icon(CupertinoIcons.exclamationmark_triangle, color: c.red),
                title: const Text('No audio on this device'),
                trailing: Wrap(children: [
                  if (ref.watch(fileSyncProvider) != null) DownloadFromSyncButton(book: widget.book),
                  TextButton(onPressed: () => findFileFor(context, ref, widget.book), child: const Text('Find the file…')),
                ]),
              ),
            ),
          if (ref.watch(fileSyncProvider) != null && !widget.book.isFromServer)
            GroupedSection(children: [NoUploadSwitch(bookId: widget.book.id)]),
          if (widget.book.isFromServer) _serverNote(theme),
          GroupedSection(header: 'Book Info', children: [
            _Field(controller: title, label: 'Title', error: title.text.trim().isEmpty ? 'A book needs a title' : null),
            _Field(controller: subtitle, label: 'Subtitle'),
            _Field(controller: author, label: 'Author'),
            _Field(controller: series, label: 'Series'),
            _Field(controller: bookNumber, label: 'Book number', hint: '1, 2.5, Prequel'),
          ]),
          GroupedSection(header: 'Genre', children: [
            PickerRow<String>(
              label: 'Genre',
              value: genre,
              options: {'': 'None', for (final g in genres) g: g},
              onChanged: (v) => setState(() => genre = v),
            ),
          ]),
          GroupedSection(header: 'Cassette Box Color', children: [
            SwitchRow(
              title: 'Custom Color',
              value: boxColor != null,
              onChanged: (on) => setState(() => boxColor = on ? const Color(0xFF4D4D4D) : null),
            ),
            if (boxColor != null) _ColorRow(label: 'Box Color', color: boxColor!, onPick: () => _pickColor(box: true)),
          ]),
          GroupedSection(header: 'Cassette Text Color', children: [
            SwitchRow(
              title: 'Custom Text Color',
              value: textColor != null,
              onChanged: (on) => setState(() => textColor = on ? Colors.white : null),
            ),
            if (textColor != null) _ColorRow(label: 'Text Color', color: textColor!, onPick: () => _pickColor(box: false)),
            if (textColor != null && series.text.trim().isNotEmpty)
              ActionRow(icon: CupertinoIcons.paintbrush, label: 'Apply Text Color to Series', onTap: _applyTextColorToSeries),
          ]),
          if (pictures case final pics?) ...[
            _pictureSection(
              header: 'Cover Art (Square)',
              footer: 'Standard audiobook cover art. Used in the library and as the cassette background.',
              ratio: '1 : 1 (square, e.g. 1000 × 1000 px)',
              what: 'Cover Image',
              icon: CupertinoIcons.photo,
              kind: ArtKind.cover,
              aspect: 1,
              fallback: pics[ArtKind.embedded]!.current,
            ),
            _pictureSection(
              header: 'Cover Art (Cassette)',
              footer: 'Sized to match the cassette drawn in the player view (310 × 170 pt).',
              ratio: '31 : 17 (e.g. 1240 × 680 px)',
              what: 'Cassette Cover',
              icon: CupertinoIcons.rectangle,
              kind: ArtKind.cassetteCover,
              aspect: 31 / 17,
            ),
            _pictureSection(
              header: 'Cassette Box Art',
              footer: 'An image to use as the full cassette box background in your library.',
              ratio: '5.5 : 1 (e.g. 1100 × 200 px)',
              what: 'Box Art',
              icon: CupertinoIcons.photo_on_rectangle,
              kind: ArtKind.boxArt,
              aspect: 5.5,
              extra: [ActionRow(icon: CupertinoIcons.sparkles, label: 'Generate Box Art with AI…', onTap: _generateBoxArt)],
            ),
          ],
          GroupedSection(
            header: 'Box Art Prompt',
            footer: 'Save the prompt you used (or plan to use) to generate your box art with AI.',
            children: [
              TextField(
                controller: prompt,
                minLines: 3,
                maxLines: 6,
                decoration: const InputDecoration(hintText: 'AI prompt used to generate art...'),
              ),
            ],
          ),
          if (saving) const Padding(padding: EdgeInsets.fromLTRB(36, 16, 36, 0), child: LinearProgressIndicator()),
        ],
      ),
    );
  }

  Widget _pictureSection({
    required String header,
    required String footer,
    required String ratio,
    required String what,
    required IconData icon,
    required ArtKind kind,
    required double aspect,
    BookArt? fallback,
    List<Widget> extra = const [],
  }) {
    final picture = pictures![kind]!;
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
    final height = aspect > 4 ? 56.0 : 80.0;
    return GroupedSection(header: header, footer: footer, children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        child: Text(
          dimmed ? 'Recommended aspect ratio: $ratio\nNow showing the cover found when the book was added.' : 'Recommended aspect ratio: $ratio',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ),
      if (image != null)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          child: Align(
            alignment: Alignment.centerLeft,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: height * aspect),
                child: AspectRatio(aspectRatio: aspect, child: Opacity(opacity: dimmed ? 0.5 : 1, child: image)),
              ),
            ),
          ),
        ),
      ActionRow(icon: icon, label: '${picture.isSet ? 'Replace' : 'Choose'} $what', onTap: () => _choosePicture(kind)),
      ...extra,
      if (picture.isSet)
        ActionRow(
          icon: CupertinoIcons.trash,
          label: 'Remove $what',
          destructive: true,
          onTap: () => setState(() => picture
            ..replacement = null
            ..removed = true),
        ),
    ]);
  }
}

class _Field extends StatelessWidget {
  const _Field({required this.controller, required this.label, this.hint, this.error});
  final TextEditingController controller;
  final String label;
  final String? hint;
  final String? error;

  @override
  Widget build(BuildContext context) => TextField(
        controller: controller,
        textCapitalization: TextCapitalization.words,
        decoration: InputDecoration(labelText: label, hintText: hint, errorText: error),
      );
}

/// A chosen color; tap to change it.
class _ColorRow extends StatelessWidget {
  const _ColorRow({required this.label, required this.color, required this.onPick});
  final String label;
  final Color color;
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) => ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 20),
        title: Text(label),
        subtitle: Text(hexColor(color.toARGB32())),
        trailing: Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle, border: Border.all(color: CassettePalette.of(context).tertiary, width: 2)),
        ),
        onTap: onPick,
      );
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
