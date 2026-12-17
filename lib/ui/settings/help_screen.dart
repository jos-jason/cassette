import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:file_picker/file_picker.dart';

import '../../diagnostics/app_log.dart';
import '../../diagnostics/app_version.dart';
import '../../diagnostics/bug_report.dart';
import '../../diagnostics/update_check.dart';
import '../../providers.dart';
import '../../sync/sync_providers.dart';
import '../common/ios_widgets.dart';
import '../library/import_flow.dart' show showMessage;

/// The newer version there is to download, if the app checks and there is
/// one. Asked once a launch.
final updateProvider = FutureProvider<Update?>((ref) async {
  if (!checksForUpdates || !ref.watch(checkForUpdatesProvider)) return null;
  try {
    return await findUpdate(repository: releasesRepository);
  } catch (e) {
    debugPrint('Could not check for a new version: $e');
    return null;
  }
});

class CheckForUpdatesNotifier extends Notifier<bool> {
  @override
  bool build() => ref.watch(settingsProvider).checkForUpdates;

  void set(bool value) {
    ref.read(settingsProvider).checkForUpdates = value;
    state = value;
  }
}

final checkForUpdatesProvider = NotifierProvider<CheckForUpdatesNotifier, bool>(CheckForUpdatesNotifier.new);

void openHelp(BuildContext context) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const HelpScreen()));

/// The version, newer versions, and sending a bug report.
class HelpScreen extends ConsumerWidget {
  const HelpScreen({super.key});

  Future<String> _report(WidgetRef ref) async {
    final books = await ref.read(libraryRepositoryProvider).watchBooks().first;
    final syncing = ref.read(pbAccountProvider) != null
        ? 'Cassette server'
        : ref.read(syncFolderProvider) != null
        ? 'folder'
        : 'off';
    return bugReport(log: AppLog.instance.lines, books: books.length, syncing: syncing);
  }

  /// A file to share on phones and tablets, saved where the user says on
  /// computers.
  Future<void> _send(BuildContext context, WidgetRef ref) async {
    final box = context.findRenderObject() as RenderBox?;
    final origin = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
    try {
      final report = await _report(ref);
      final stamp = DateTime.now().toIso8601String().substring(0, 19).replaceAll(':', '.');
      final name = 'Cassette bug report $stamp.txt';
      if (Platform.isIOS || Platform.isAndroid) {
        final temp = await (await getTemporaryDirectory()).createTemp('report-');
        final file = File(p.join(temp.path, name));
        await file.writeAsString(report);
        await SharePlus.instance.share(ShareParams(files: [XFile(file.path, mimeType: 'text/plain')], subject: 'Cassette bug report', sharePositionOrigin: origin));
        unawaited(temp.delete(recursive: true).catchError((Object _) => temp));
      } else {
        final dir = await FilePicker.getDirectoryPath(dialogTitle: 'Choose where to save the bug report');
        if (dir == null) return;
        await File(p.join(dir, name)).writeAsString(report);
        if (context.mounted) showMessage(context, 'Saved "$name".');
      }
    } catch (e) {
      debugPrint('Could not make the bug report: $e');
      if (context.mounted) showMessage(context, 'Couldn\'t make the report: $e');
    }
  }

  Future<void> _view(BuildContext context, WidgetRef ref) async {
    final report = await _report(ref);
    if (!context.mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        appBar: AppBar(title: const Text('Bug report')),
        body: SafeArea(child: SingleChildScrollView(padding: const EdgeInsets.all(16), child: SelectableText(report))),
      ),
    ));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final update = ref.watch(updateProvider).value;
    return Scaffold(
      appBar: AppBar(title: const Text('Help and updates')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          GroupedSection(
            header: 'Version $appVersion',
            footer: !checksForUpdates
                ? null
                : 'Asks GitHub once each time the app opens. Nothing about you or your books is sent.',
            children: [
              if (update != null)
                ActionRow(
                  icon: CupertinoIcons.arrow_down_circle,
                  label: 'Version ${update.version} is available: copy the download link',
                  onTap: () async {
                    await Clipboard.setData(ClipboardData(text: update.page.toString()));
                    if (context.mounted) showMessage(context, 'Link copied. Paste it into your browser.');
                  },
                ),
              if (checksForUpdates)
                SwitchRow(title: 'Check for new versions', value: ref.watch(checkForUpdatesProvider), onChanged: ref.read(checkForUpdatesProvider.notifier).set),
            ],
          ),
          GroupedSection(
            header: 'Something wrong?',
            footer: 'The report holds the app and system versions, how many books you have, whether sync is on, and recent error messages. '
                'Addresses, sign-ins, file names and titles are taken out, but look it over before you send it. Nothing is sent by itself.',
            children: [
              // A Builder, so that the share sheet opens beside the row.
              Builder(builder: (context) => ActionRow(icon: CupertinoIcons.ant, label: 'Send bug report…', onTap: () => _send(context, ref))),
              ActionRow(icon: CupertinoIcons.doc_text, label: 'See what\'s in it', onTap: () => _view(context, ref)),
            ],
          ),
        ],
      ),
    );
  }
}
