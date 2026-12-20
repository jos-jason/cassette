import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../domain/models.dart';
import '../../library/casset/casset_export.dart';
import '../../library/casset/casset_import.dart';
import '../../library/casset/casset_manifest.dart';
import '../../library/casset/casset_package.dart';
import '../../library/import_plan.dart';
import '../../library/import_scanner.dart';
import '../../library/importer.dart';
import '../../platform/native_files.dart';
import '../../providers.dart';
import '../common/ios_widgets.dart';
import 'format.dart';
import 'relink_flow.dart';

/// Add files or a folder: pick, then [importPaths].
Future<void> startImport(BuildContext context, WidgetRef ref, {required bool folder}) async {
  final List<String> paths;
  if (folder) {
    if (!await const NativeFiles().requestMediaAccess()) {
      if (context.mounted) showMessage(context, 'Cassette needs permission to read audio files to add a folder. You can still add files one by one.');
      return;
    }
    final dir = await FilePicker.getDirectoryPath(dialogTitle: 'Choose a folder of audiobooks');
    if (dir == null) return;
    paths = [dir];
  } else {
    final picked = await FilePicker.pickFiles(dialogTitle: 'Choose audiobooks', type: FileType.custom, allowedExtensions: const ['m4b', 'm4a', 'mp3']);
    paths = [for (final f in picked) ?f.path];
  }
  if (paths.isEmpty || !context.mounted) return;
  await importPaths(context, ref, paths);
  // file_picker copies picked files into a cache on iOS and Android.
  unawaited(FilePicker.clearTemporaryFiles().catchError((Object _) {}));
}

/// The import itself, for files and folders picked or dropped on the
/// window: read them, ask, copy in (or link), and say what happened.
Future<void> importPaths(BuildContext context, WidgetRef ref, List<String> paths) async {
  // Cassette exports go their own way; the rest is audio.
  final exports = paths.where(CassetPackage.looksLike).toList();
  if (exports.isNotEmpty) {
    await importExports(context, ref, exports);
    paths = paths.where((p) => !exports.contains(p)).toList();
    if (paths.isEmpty || !context.mounted) return;
  }
  // 1. Read the files.
  final scanProgress = ValueNotifier<ScanProgress?>(null);
  final scan = await withProgressDialog(
    context,
    () => scanForImport(paths, onProgress: (p) => scanProgress.value = p),
    ValueListenableBuilder(
      valueListenable: scanProgress,
      builder: (_, p, _) => ProgressBody(
        title: 'Reading files…',
        detail: p == null ? '' : '${p.done} of ${p.total}  ${p.current}',
        fraction: p == null || p.total == 0 ? null : p.done / p.total,
      ),
    ),
  );
  if (!context.mounted) return;
  final plan = planImport(scan.files, skipped: scan.skipped);
  if (plan.books.isEmpty && plan.skipped.isEmpty) {
    showMessage(context, 'No M4B, M4A or MP3 files there.');
    return;
  }

  // 2. Ask, if there's anything to ask. On desktop there always is:
  // copy the files in, or leave them where they are (D1).
  final settings = ref.read(settingsProvider);
  var link = false;
  if (plan.needsReview || canLinkInPlace) {
    final choice = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => ImportReviewScreen(plan: plan, linkInitially: settings.linkInPlace),
      ),
    );
    if (choice == null || !context.mounted) return;
    link = choice;
    if (canLinkInPlace) settings.linkInPlace = link;
  }
  final proposed = plan.books;
  if (proposed.isEmpty) return;

  // 3. Books already in the library without audio get these files.
  final pairs = await askToRelinkImports(context, ref, proposed);
  if (pairs == null || !context.mounted) return;
  var relinked = '';
  if (pairs.isNotEmpty) {
    final r = await relinkBooks(context, ref, [for (final e in pairs.entries) (e.value.book, e.key.files, null)], link: link);
    relinked = [
      if (r.relinked.isNotEmpty) 'Found the audio for ${r.relinked.length == 1 ? '"${r.relinked.single.title}"' : '${r.relinked.length} books'}.',
      if (r.failed.isNotEmpty) 'Couldn\'t relink ${r.failed.map((f) => '"${f.$1.title}"').join(', ')}.',
    ].join(' ');
    if (!context.mounted) return;
  }
  final books = [for (final b in proposed) if (!pairs.containsKey(b)) b];
  if (books.isEmpty) {
    showMessage(context, relinked);
    return;
  }

  // 4. Copy in.
  final importProgress = ValueNotifier<ImportProgress?>(null);
  final report = await withProgressDialog(
    context,
    () => ref.read(importerProvider).run(books, link: link, onProgress: (p) => importProgress.value = p),
    ValueListenableBuilder(
      valueListenable: importProgress,
      builder: (_, p, _) => ProgressBody(
        title: p == null || p.bookCount == 1 ? 'Adding book…' : 'Adding book ${p.bookIndex + 1} of ${p.bookCount}…',
        detail: p == null
            ? ''
            : link
            ? p.title
            : '${p.title}\n${formatBytes(p.bytesDone)} of ${formatBytes(p.bytesTotal)}',
        fraction: p?.fraction,
      ),
    ),
  );
  if (context.mounted) showMessage(context, [relinked, _summary(report)].where((m) => m.isNotEmpty).join(' '));
}

/// Pick exports (this app's `.cassette`, or the Swift app's `.casset`)
/// and add them.
///
/// - iOS: a picker of Cassette's own, since the Swift app's `.casset` is a
///   folder package that the general file picker can't choose.
/// - Android: any file; its picker only filters by known MIME types.
/// - Mac: a native panel that allows files and folders, so a `.casset`
///   package can be chosen (the general picker can't).
/// - Windows and Linux: a `.casset` is a plain folder, so first ask
///   whether the export is a file or a folder.
Future<void> pickExportToImport(BuildContext context, WidgetRef ref) async {
  const native = NativeFiles();
  final List<String> paths;
  if (native.picksExports || native.picksExportsInPlace) {
    paths = await native.pickExports();
  } else if (Platform.isAndroid) {
    final picked = await FilePicker.pickFiles(dialogTitle: 'Choose a Cassette export', type: FileType.any);
    paths = [for (final f in picked) ?f.path];
  } else {
    final kind = await showDialog<_ExportKind>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Import a Cassette export'),
        content: const Text('Is the export a file (.cassette or .zip), or a folder (.casset, from the old Swift app)?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, _ExportKind.folder), child: const Text('A folder…')),
          FilledButton(onPressed: () => Navigator.pop(context, _ExportKind.file), child: const Text('A file…')),
        ],
      ),
    );
    if (kind == null || !context.mounted) return;
    if (kind == _ExportKind.folder) {
      final dir = await FilePicker.getDirectoryPath(dialogTitle: 'Choose a .casset folder');
      paths = [?dir];
    } else {
      final picked = await FilePicker.pickFiles(
        dialogTitle: 'Choose a Cassette export',
        type: FileType.custom,
        allowedExtensions: const [CassetExporter.extension, 'casset', 'zip'],
      );
      paths = [for (final f in picked) ?f.path];
    }
  }
  if (paths.isEmpty || !context.mounted) return;
  try {
    await importExports(context, ref, paths);
  } finally {
    // Both pickers hand over copies.
    if (native.picksExports) {
      for (final path in paths) {
        unawaited(FileSystemEntity.isDirectory(path).then((dir) => (dir ? Directory(path) : File(path)).delete(recursive: true)).catchError((Object _) => File(path)));
      }
    } else {
      unawaited(FilePicker.clearTemporaryFiles().catchError((Object _) {}));
    }
  }
}

enum _ExportKind { file, folder }

/// Adds the books in `.casset` exports: no questions, since the export
/// already says what each book is.
Future<void> importExports(BuildContext context, WidgetRef ref, List<String> paths) async {
  final total = ImportReport();
  final unreadable = <String>[];
  for (final path in paths) {
    final CassetPackage package;
    try {
      package = await CassetPackage.open(path);
      await CassetImporter.readManifest(package).catchError((Object e) async {
        await package.close();
        throw e;
      });
    } catch (e) {
      unreadable.add('"${p.basename(path)}" isn\'t a Cassette export${e is CassetFormatException ? ': ${e.message}' : '.'}');
      continue;
    }
    if (!context.mounted) return;
    final progress = ValueNotifier<ImportProgress?>(null);
    try {
      final report = await withProgressDialog(
        context,
        () => ref.read(cassetImporterProvider).run(package, onProgress: (p) => progress.value = p),
        ValueListenableBuilder(
          valueListenable: progress,
          builder: (_, p, _) => ProgressBody(
            title: p == null || p.bookCount == 1 ? 'Adding from ${package.name}…' : 'Adding book ${p.bookIndex + 1} of ${p.bookCount}…',
            detail: p == null ? '' : '${p.title}\n${formatBytes(p.bytesDone)} of ${formatBytes(p.bytesTotal)}',
            fraction: p?.fraction,
          ),
        ),
      );
      total.imported.addAll(report.imported);
      total.skipped.addAll(report.skipped);
      total.failed.addAll(report.failed);
    } finally {
      await package.close();
    }
    if (!context.mounted) return;
  }
  if (!context.mounted) return;
  showMessage(context, [if (paths.length > unreadable.length) _summary(total), ...unreadable].join(' '));
}

/// Exports books as a `.casset` zip: saved to a chosen folder on desktop,
/// or handed to the share sheet (Save to Files, AirDrop…) on phones.
/// [includeCollections] for the whole library.
Future<void> exportBooks(BuildContext context, WidgetRef ref, List<Book> books, {bool includeCollections = false, Rect? shareOrigin}) async {
  if (books.isEmpty) return;
  final name = CassetExporter.fileName(books, library: includeCollections);
  final String dest;
  Directory? temp;
  if (canLinkInPlace) {
    final dir = await FilePicker.getDirectoryPath(dialogTitle: 'Choose where to save "$name"');
    if (dir == null || !context.mounted) return;
    dest = _freeName(dir, name);
  } else {
    temp = await (await getTemporaryDirectory()).createTemp('export-');
    dest = p.join(temp.path, name);
  }
  if (!context.mounted) return;
  final progress = ValueNotifier<ExportProgress?>(null);
  try {
    final report = await withProgressDialog(
      context,
      () => ref.read(cassetExporterProvider).export(books, dest, includeCollections: includeCollections, onProgress: (p) => progress.value = p),
      ValueListenableBuilder(
        valueListenable: progress,
        builder: (_, p, _) => ProgressBody(
          title: books.length == 1 ? 'Exporting "${books.single.title}"…' : 'Exporting ${books.length} books…',
          detail: p == null ? '' : '${formatBytes(p.bytesDone)} of ${formatBytes(p.bytesTotal)}',
          fraction: p?.fraction,
        ),
      ),
    );
    if (!context.mounted) return;
    final left = report.missing.isEmpty
        ? ''
        : ' Left out ${report.missing.map((b) => '"${b.title}"').join(', ')}: ${report.missing.length == 1 ? 'its' : 'their'} audio isn\'t on this device.';
    if (temp == null) {
      showMessage(context, 'Saved "${p.basename(dest)}".$left');
    } else {
      if (left.isNotEmpty) showMessage(context, left.trim());
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(dest, mimeType: 'application/zip')],
          subject: p.basenameWithoutExtension(name),
          sharePositionOrigin: shareOrigin,
        ),
      );
    }
  } catch (e) {
    if (context.mounted) showMessage(context, 'Couldn\'t export: $e');
  } finally {
    // The share sheet has finished with it by now.
    if (temp != null) unawaited(temp.delete(recursive: true).catchError((Object _) => temp!));
  }
}

/// [name] in [dir], or "name 2.casset" and so on if it's taken.
String _freeName(String dir, String name) {
  final base = p.basenameWithoutExtension(name), ext = p.extension(name);
  var candidate = p.join(dir, name);
  for (var n = 2; File(candidate).existsSync() || Directory(candidate).existsSync(); n++) {
    candidate = p.join(dir, '$base $n$ext');
  }
  return candidate;
}

String _summary(ImportReport r) {
  final parts = <String>[
    if (r.imported.isNotEmpty) 'Added ${r.imported.length == 1 ? '"${r.imported.single.title}"' : '${r.imported.length} books'}.',
    if (r.skipped.isNotEmpty) '${r.skipped.length} already in your library.',
    if (r.failed.isNotEmpty) 'Couldn\'t add ${r.failed.map((f) => '"${f.$1}"').join(', ')}.',
  ];
  return parts.isEmpty ? 'Nothing added.' : parts.join(' ');
}

void showMessage(BuildContext context, String message) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));

Future<T> withProgressDialog<T>(BuildContext context, Future<T> Function() work, Widget body) async {
  final nav = Navigator.of(context, rootNavigator: true);
  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(canPop: false, child: AlertDialog(content: body)),
    ),
  );
  try {
    return await work();
  } finally {
    nav.pop();
  }
}

class ProgressBody extends StatelessWidget {
  const ProgressBody({super.key, required this.title, required this.detail, this.fraction});
  final String title;
  final String detail;
  final double? fraction;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(title, style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 16),
      LinearProgressIndicator(value: fraction),
      const SizedBox(height: 8),
      Text(detail, maxLines: 3, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
    ],
  );
}

/// Linking needs a desktop: phones' file pickers hand over copies, or
/// access that ends when the app closes.
bool get canLinkInPlace => Platform.isMacOS || Platform.isWindows || Platform.isLinux;

/// Shows what will be added, asks "one book or separate books?" for each
/// folder that looks like one book, lists files that can't be added, and
/// on desktop offers to leave the files where they are. Pops with whether
/// to link (false: copy), or null when cancelled.
class ImportReviewScreen extends StatefulWidget {
  const ImportReviewScreen({super.key, required this.plan, this.linkInitially = false, this.offerLink});
  final ImportPlan plan;
  final bool linkInitially;

  /// Whether to show the copy/link choice; defaults to [canLinkInPlace].
  final bool? offerLink;

  @override
  State<ImportReviewScreen> createState() => _ImportReviewScreenState();
}

class _ImportReviewScreenState extends State<ImportReviewScreen> {
  late var link = widget.linkInitially;

  @override
  Widget build(BuildContext context) {
    final plan = widget.plan;
    final books = plan.books;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Add audiobooks'),
        automaticallyImplyLeading: false,
        leadingWidth: BarTextButton.leadingWidth,
        leading: BarTextButton('Cancel', onPressed: () => Navigator.pop(context)),
        actions: [
          BarTextButton(
            books.length == 1 ? 'Add 1 book' : 'Add ${books.length} books',
            onPressed: books.isEmpty ? null : () => Navigator.pop(context, (widget.offerLink ?? canLinkInPlace) && link),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          if (widget.offerLink ?? canLinkInPlace)
            SwitchListTile(
              value: link,
              onChanged: (v) => setState(() => link = v),
              secondary: Icon(link ? CupertinoIcons.link : CupertinoIcons.doc_on_doc),
              title: const Text('Leave files where they are'),
              subtitle: Text(
                link
                    ? 'Cassette plays them from their folder and doesn\'t store a second copy. '
                          'Moving or deleting them there will affect Cassette.'
                    : 'Cassette copies the audio into its own library, so the originals can be moved or deleted.',
              ),
            ),
          for (final c in plan.clusters) _ClusterCard(cluster: c, onChanged: () => setState(() {})),
          if (plan.singles.isNotEmpty) ...[
            _Header(plan.clusters.isEmpty ? 'Books' : 'Other books'),
            for (final f in plan.singles)
              ListTile(
                dense: true,
                leading: const Icon(CupertinoIcons.headphones),
                title: Text(cleanTitle(f.metadata.bookTitle ?? f.baseName)),
                subtitle: Text([f.metadata.artist, formatDuration(f.duration)].nonNulls.join(' · ')),
              ),
          ],
          if (plan.skipped.isNotEmpty) ...[
            _Header('Can\'t be added'),
            for (final s in plan.skipped)
              ListTile(
                dense: true,
                leading: Icon(CupertinoIcons.nosign, color: theme.colorScheme.error),
                title: Text(p.basename(s.path)),
                subtitle: Text(_skipText(s)),
              ),
          ],
        ],
      ),
    );
  }

  static String _skipText(SkippedFile s) => switch (s.reason) {
    SkipReason.audible => 'Audible files are encrypted. Convert it to M4B first (for example with OpenAudible).',
    SkipReason.unsupportedFormat => '${s.detail ?? 'This'} files aren\'t supported yet. Cassette plays M4B, M4A and MP3.',
    SkipReason.unreadable => 'Couldn\'t read this file${s.detail == null ? '' : ': ${s.detail}'}.',
    SkipReason.duplicate => 'Already in your library.',
  };
}

class _Header extends StatelessWidget {
  const _Header(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
  );
}

class _ClusterCard extends StatelessWidget {
  const _ClusterCard({required this.cluster, required this.onChanged});
  final FileCluster cluster;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final c = cluster;
    final theme = Theme.of(context);
    final asBook = ProposedBook(files: c.files, title: c.title);
    final titles = asBook.fileTitles;
    final total = c.files.fold(Duration.zero, (sum, f) => sum + f.duration);
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(c.title, style: theme.textTheme.titleMedium),
            const SizedBox(height: 2),
            Text(
              '${c.files.length} files in "${p.basename(c.folder)}" · ${formatDuration(total)}\n'
              '${c.sameAlbum ? 'They share an album tag.' : 'Their names match.'} Are they one book?',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            CassetteSegmented<bool>(
              segments: const {true: 'One book', false: 'Separate books'},
              selected: c.asOneBook,
              onChanged: (v) {
                c.asOneBook = v;
                onChanged();
              },
            ),
            const SizedBox(height: 8),
            Theme(
              data: theme.copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(c.asOneBook ? 'Chapters, in this order' : 'Books', style: theme.textTheme.bodyMedium),
                children: [
                  for (final (i, f) in c.files.indexed)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Text('${i + 1}', style: theme.textTheme.bodySmall),
                      title: Text(c.asOneBook ? titles[i] : cleanTitle(f.metadata.bookTitle ?? f.baseName)),
                      subtitle: Text('${f.fileName} · ${formatDuration(f.duration)}'),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
