import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../library/importer.dart';
import '../library/legacy/legacy_migration.dart';
import '../providers.dart';
import 'library/format.dart';

/// On the first launch after this app was installed over the Swift app,
/// brings in the old library before showing [child]. Otherwise just
/// [child].
class LegacyGate extends ConsumerStatefulWidget {
  const LegacyGate({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<LegacyGate> createState() => _LegacyGateState();
}

class _LegacyGateState extends ConsumerState<LegacyGate> {
  final _progress = ValueNotifier<ImportProgress?>(null);
  late bool _running = ref.read(legacySnapshotProvider) != null;

  @override
  void initState() {
    super.initState();
    if (_running) _run();
  }

  Future<void> _run() async {
    String message;
    try {
      final result = await ref.read(legacyMigrationProvider).run(ref.read(legacySnapshotProvider)!, onProgress: (p) => _progress.value = p);
      message = _summary(result);
    } catch (e) {
      message = 'Couldn\'t bring in your library from the old Cassette: $e. It\'ll try again next time.';
    }
    if (!mounted) return;
    setState(() => _running = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message), duration: const Duration(seconds: 8)));
    });
  }

  static String _summary(LegacyResult r) {
    final report = r.report;
    final brought = report.imported.length + report.withoutAudio.length;
    final parts = <String>[
      brought == 0 ? 'Nothing new to bring in from the old Cassette.' : 'Brought in ${brought == 1 ? '1 book' : '$brought books'} from the old Cassette.',
      if (report.withoutAudio.isNotEmpty)
        '${report.withoutAudio.length == 1 ? '"${report.withoutAudio.single.title}" has' : '${report.withoutAudio.length} have'} no audio'
            '${r.tooBig.isEmpty ? ' (the file couldn\'t be found)' : ' (not enough space, or the file couldn\'t be found)'}; add it again to listen.',
      if (report.failed.isNotEmpty)
        'Couldn\'t bring in ${report.failed.map((f) => '"${f.$1}"').join(', ')}${r.finished ? '.' : '; it\'ll try again next time.'}',
    ];
    return parts.join(' ');
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_running) return widget.child;
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: ValueListenableBuilder(
                valueListenable: _progress,
                builder: (context, p, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Bringing in your library', style: theme.textTheme.headlineSmall),
                    const SizedBox(height: 8),
                    Text(
                      'Your books, places, bookmarks and collections from the old Cassette. This happens once.',
                      style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 24),
                    LinearProgressIndicator(value: p?.fraction),
                    const SizedBox(height: 8),
                    Text(
                      p == null
                          ? 'Getting ready…'
                          : 'Book ${p.bookIndex + 1} of ${p.bookCount}: ${p.title}\n${formatBytes(p.bytesDone)} of ${formatBytes(p.bytesTotal)}',
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
