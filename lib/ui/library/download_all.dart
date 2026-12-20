import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers.dart';
import '../../sync/sync_providers.dart';
import 'format.dart';
import 'import_flow.dart' show ProgressBody, showMessage;

/// "Download all books": brings the audio of every book that came from
/// another device and isn't here yet, one book after another.
///
/// Books from Audiobookshelf are left out (they stream or download on
/// their own), and so are books whose audio the other device hasn't sent.
Future<void> downloadAllBooks(BuildContext context, WidgetRef ref) async {
  final files = ref.read(fileSyncProvider);
  if (files == null) return;
  final wanted = [
    for (final m in await missingBooks(ref))
      if (!m.book.isFromServer && m.files.isNotEmpty) m,
  ];
  if (!context.mounted) return;
  if (wanted.isEmpty) {
    showMessage(context, 'Every book that can be downloaded is already on this device.');
    return;
  }
  final bytes = wanted.fold<int>(0, (sum, m) => sum + m.files.fold<int>(0, (s, f) => s + f.sizeBytes));
  final wifiOnly = ref.read(settingsProvider).downloadOnWifiOnly;
  final go = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('Download ${wanted.length} ${wanted.length == 1 ? 'book' : 'books'}?'),
      content: Text('About ${formatBytes(bytes)} will be copied to this device from your other devices.'
          '${wifiOnly ? ' Downloads wait for Wi-Fi.' : ''}'
          ' Books that haven\'t been sent yet are skipped.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Download')),
      ],
    ),
  );
  if (go != true || !context.mounted) return;

  final nav = Navigator.of(context, rootNavigator: true);
  final messenger = ScaffoldMessenger.of(context);
  final position = ValueNotifier<int>(0);
  String? currentId;
  var stopped = false;
  var done = 0;
  var skipped = 0;
  String? problem;

  void cancel() {
    stopped = true;
    final id = currentId;
    if (id != null) files.cancel(id);
  }

  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: ValueListenableBuilder(
          valueListenable: position,
          builder: (_, i, _) => ValueListenableBuilder(
            valueListenable: files.progress,
            builder: (_, all, _) {
              final m = wanted[i.clamp(0, wanted.length - 1)];
              final p = all[m.book.id];
              return ProgressBody(
                title: 'Downloading book ${i + 1} of ${wanted.length}…',
                detail: '${m.book.title}${p == null || p.total <= 0 ? '' : '\n${formatBytes(p.done)} of ${formatBytes(p.total)}'}',
                fraction: p == null || p.total <= 0 ? null : p.done / p.total,
              );
            },
          ),
        ),
        actions: [TextButton(onPressed: cancel, child: const Text('Stop'))],
      ),
    ),
  );

  try {
    for (final (i, m) in wanted.indexed) {
      if (stopped) break;
      position.value = i;
      currentId = m.book.id;
      final result = await files.downloadBook(m.book);
      if (stopped) break;
      if (result == null) {
        done++;
        ref.invalidate(missingBooksProvider); // its cloud goes as soon as it's here
      } else if (result.startsWith('You\'re on mobile data')) {
        problem = result;
        break;
      } else {
        skipped++;
      }
    }
  } finally {
    nav.pop();
    position.dispose();
  }
  ref.invalidate(missingBooksProvider);
  final left = wanted.length - done - skipped;
  messenger.showSnackBar(SnackBar(
    content: Text([
      'Downloaded $done ${done == 1 ? 'book' : 'books'}.',
      if (skipped > 0) '$skipped ${skipped == 1 ? "wasn't" : "weren't"} available yet.',
      if (problem != null) problem else if (stopped && left > 0) 'Stopped with $left to go.',
    ].join(' ')),
  ));
}
