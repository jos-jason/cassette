import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models.dart';
import '../../library/import_plan.dart';
import '../../library/import_scanner.dart';
import '../../library/importer.dart';
import '../../library/relink.dart';
import '../../platform/native_files.dart';
import '../../providers.dart';
import '../../sync/sync_providers.dart';
import 'format.dart';
import 'import_flow.dart';

/// Giving books whose audio is missing their files again: one book at a
/// time ("Find the file…"), or every missing book found in a folder
/// ("Find missing audio…"). See `lib/library/relink.dart`.

/// When a missing book is tapped or fails to open: says so, and offers to
/// find its file.
Future<void> offerRelink(BuildContext context, WidgetRef ref, Book book) async {
  ref.invalidate(missingBooksProvider);
  final files = ref.read(fileSyncProvider);
  final syncs = files != null && !book.isFromServer;
  final choice = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('"${book.title}" has no audio here'),
      content: Text(syncs
          ? 'Its place and bookmarks are kept. Download its audio from your other devices, or find its file on this device.'
          : 'Its place and bookmarks are kept. Find its file to listen again.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        if (syncs) TextButton(onPressed: () => Navigator.pop(context, 'download'), child: const Text('Download')),
        FilledButton(onPressed: () => Navigator.pop(context, 'find'), child: const Text('Find the file…')),
      ],
    ),
  );
  if (!context.mounted) return;
  if (choice == 'download') {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(SnackBar(content: Text('Downloading "${book.title}"…')));
    final problem = await files!.downloadBook(book);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text(problem ?? '"${book.title}" is ready to play.')));
    ref.invalidate(missingBooksProvider);
  } else if (choice == 'find') {
    await findFileFor(context, ref, book);
  }
}

/// Pick [book]'s file (or files), check them, and relink.
Future<void> findFileFor(BuildContext context, WidgetRef ref, Book book) async {
  final existing = await ref.read(libraryRepositoryProvider).getBookFiles(book.id);
  final count = existing.length;
  final picked = await FilePicker.pickFiles(
    dialogTitle: count > 1 ? 'Choose the $count files of "${book.title}"' : 'Find the file of "${book.title}"',
    type: FileType.custom,
    allowedExtensions: const ['m4b', 'm4a', 'mp3'],
  );
  final paths = [for (final f in picked) ?f.path];
  if (paths.isEmpty || !context.mounted) return;
  try {
    final (scan, fingerprint) = await withProgressDialog(context, () async {
      final scan = await scanForImport(paths);
      final fingerprint = scan.files.isEmpty ? null : await bookFingerprint([for (final f in scan.files) File(f.path)]);
      return (scan, fingerprint);
    }, const ProgressBody(title: 'Reading…', detail: ''));
    if (!context.mounted) return;
    if (scan.files.isEmpty) {
      showMessage(context, 'Cassette can\'t read that: it isn\'t an M4B, M4A or MP3 file.');
      return;
    }
    final files = orderPicked(existing, scan.files);
    if (files == null) {
      showMessage(context, '"${book.title}" is made of $count files. Choose all $count together.');
      return;
    }
    // The fingerprint was of the files as picked; it only counts if
    // that's also play order.
    final sameOrder = [for (final (i, f) in files.indexed) f.path == scan.files[i].path].every((v) => v);
    final fp = sameOrder ? fingerprint : null;
    if (checkRelink(book, files, fingerprint: fp) == RelinkDoubt.differentLength) {
      final total = files.fold(Duration.zero, (s, f) => s + f.duration);
      final use = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('This seems to be a different book'),
          content: Text('"${book.title}" is ${formatDuration(book.duration)} long, and '
              '${files.length == 1 ? 'this file is' : 'these files are'} ${formatDuration(total)}. Use ${files.length == 1 ? 'it' : 'them'} anyway?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Use anyway')),
          ],
        ),
      );
      if (use != true || !context.mounted) return;
    }
    final link = await askLinkInPlace(context, ref, books: 1);
    if (link == null || !context.mounted) return;
    final result = await relinkBooks(context, ref, [(book, files, fp)], link: link);
    if (!context.mounted) return;
    showMessage(context, result.failed.isEmpty ? '"${book.title}" can be played again.' : 'Couldn\'t relink "${book.title}": ${result.failed.single.$2}');
  } finally {
    // file_picker copies picked files into a cache on iOS and Android.
    unawaited(FilePicker.clearTemporaryFiles().catchError((Object _) {}));
  }
}

/// Look in a folder for every missing book's audio.
Future<void> findMissingAudio(BuildContext context, WidgetRef ref) async {
  if (!await const NativeFiles().requestMediaAccess()) {
    if (context.mounted) showMessage(context, 'Cassette needs permission to read audio files to look in a folder.');
    return;
  }
  final dir = await FilePicker.getDirectoryPath(dialogTitle: 'Choose a folder to look in');
  if (dir == null || !context.mounted) return;
  final missing = await missingBooks(ref);
  if (!context.mounted) return;
  if (missing.isEmpty) {
    showMessage(context, 'Every book has its audio.');
    return;
  }
  final progress = ValueNotifier<ScanProgress?>(null);
  final scan = await withProgressDialog(
    context,
    () => scanForImport([dir], onProgress: (p) => progress.value = p),
    ValueListenableBuilder(
      valueListenable: progress,
      builder: (_, p, _) => ProgressBody(
        title: 'Looking for missing audio…',
        detail: p == null ? '' : '${p.done} of ${p.total}  ${p.current}',
        fraction: p == null || p.total == 0 ? null : p.done / p.total,
      ),
    ),
  );
  if (!context.mounted) return;
  final matches = matchFolder(missing, scan.files);
  if (matches.isEmpty) {
    showMessage(context, 'None of the ${missing.length == 1 ? 'missing book\'s files is' : '${missing.length} missing books\' files are'} in that folder.');
    return;
  }
  final link = await askLinkInPlace(context, ref, books: matches.length);
  if (link == null || !context.mounted) return;
  final result = await relinkBooks(
    context,
    ref,
    [for (final m in missing) if (matches[m.book.id] case final files?) (m.book, files, null)],
    link: link,
  );
  if (!context.mounted) return;
  final still = missing.where((m) => !result.relinked.any((b) => b.id == m.book.id)).toList();
  showMessage(context, [
    'Found the audio for ${result.relinked.length == 1 ? '"${result.relinked.single.title}"' : '${result.relinked.length} books'}.',
    if (result.failed.isNotEmpty) 'Couldn\'t relink ${result.failed.map((f) => '"${f.$1.title}"').join(', ')}.',
    if (still.isNotEmpty)
      still.length <= 3 ? 'Still missing: ${still.map((m) => '"${m.book.title}"').join(', ')}.' : '${still.length} are still missing.',
  ].join(' '));
}

/// On desktop, asks whether to copy the files in or leave them where they
/// are (D1), starting from the choice made last time. False (copy) on
/// phones; null when cancelled.
Future<bool?> askLinkInPlace(BuildContext context, WidgetRef ref, {required int books}) async {
  if (!canLinkInPlace) return false;
  final settings = ref.read(settingsProvider);
  final link = await showDialog<bool>(
    context: context,
    builder: (context) {
      final copy = settings.linkInPlace
          ? TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Copy into Cassette'))
          : FilledButton(onPressed: () => Navigator.pop(context, false), child: const Text('Copy into Cassette'));
      final leave = settings.linkInPlace
          ? FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Leave where it is'))
          : TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Leave where it is'));
      return AlertDialog(
        title: Text(books == 1 ? 'Copy the audio into Cassette?' : 'Copy the audio of $books books into Cassette?'),
        content: const Text('A copy keeps playing if the original is moved or deleted. Leaving it where it is saves space.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          if (settings.linkInPlace) ...[copy, leave] else ...[leave, copy],
        ],
      );
    },
  );
  if (link != null) settings.linkInPlace = link;
  return link;
}

class RelinkResult {
  final relinked = <Book>[];
  final failed = <(Book, Object)>[];
}

/// Relinks each book to its files (and fingerprint, when known), with a
/// progress dialog.
Future<RelinkResult> relinkBooks(BuildContext context, WidgetRef ref, List<(Book, List<ScannedFile>, String?)> work, {required bool link}) async {
  final relinker = ref.read(relinkerProvider);
  final result = RelinkResult();
  final total = work.fold<int>(0, (s, w) => s + w.$2.fold<int>(0, (s, f) => s + f.sizeBytes));
  var done = 0;
  final progress = ValueNotifier<(int, String)>((0, ''));
  await withProgressDialog(
    context,
    () async {
      for (final (i, (book, files, fp)) in work.indexed) {
        progress.value = (i, book.title);
        try {
          result.relinked.add(await relinker.relink(book, files, link: link, fingerprint: fp, onBytes: (b) {
            done += b;
            progress.value = (i, book.title);
          }));
        } catch (e) {
          result.failed.add((book, e));
        }
      }
    },
    ValueListenableBuilder(
      valueListenable: progress,
      builder: (_, p, _) => ProgressBody(
        title: work.length == 1 ? 'Relinking…' : 'Relinking book ${p.$1 + 1} of ${work.length}…',
        detail: link ? p.$2 : '${p.$2}\n${formatBytes(done)} of ${formatBytes(total)}',
        fraction: total == 0 ? null : done / total,
      ),
    ),
  );
  ref.invalidate(missingBooksProvider);
  return result;
}

/// Before an import: books about to be added that are the audio of books
/// already in the library (moved from the Swift app without audio, say).
/// Asks whether to use them for those books. Returns the pairs to relink
/// (empty to add everything as new), or null when cancelled.
Future<Map<ProposedBook, MissingBook>?> askToRelinkImports(BuildContext context, WidgetRef ref, List<ProposedBook> books) async {
  final missing = await missingBooks(ref);
  if (missing.isEmpty || !context.mounted) return const {};
  final pairs = matchImports(books, missing);
  if (pairs.isEmpty) return const {};
  final titles = pairs.values.map((m) => '"${m.book.title}"').toList();
  return showDialog<Map<ProposedBook, MissingBook>>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(pairs.length == 1 ? 'Already in your library' : '${pairs.length} are already in your library'),
      content: Text('${titles.length == 1 ? '${titles.single} is' : '${titles.join(', ')} are'} in your library without audio. '
          'Use ${pairs.length == 1 ? 'this file' : 'these files'} for ${pairs.length == 1 ? 'it' : 'them'}? '
          'Places and bookmarks are kept.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(context, const <ProposedBook, MissingBook>{}), child: const Text('Add as new')),
        FilledButton(onPressed: () => Navigator.pop(context, pairs), child: const Text('Use for those')),
      ],
    ),
  );
}
