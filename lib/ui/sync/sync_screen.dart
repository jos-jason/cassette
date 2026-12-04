import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers.dart';
import '../../sync/file_sync.dart';
import '../../sync/sync_providers.dart';
import '../../sync/sync_service.dart';
import '../common/ios_widgets.dart';
import '../library/format.dart';
import '../theme.dart';
import 'server_sign_in.dart';

/// Sync: where this device syncs through, how the last sync went, what
/// this device is called, and the other devices.
class SyncScreen extends ConsumerStatefulWidget {
  const SyncScreen({super.key});

  @override
  ConsumerState<SyncScreen> createState() => _SyncScreenState();
}

class _SyncScreenState extends ConsumerState<SyncScreen> {
  // "2 min ago" moves on while the screen is open.
  late final Timer _tick = Timer.periodic(const Duration(seconds: 20), (_) => setState(() {}));

  @override
  void initState() {
    super.initState();
    _tick;
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final folder = ref.watch(syncFolderProvider);
    final account = ref.watch(pbAccountProvider);
    final service = ref.watch(syncServiceProvider);
    final name = ref.watch(deviceNameProvider);
    final me = ref.watch(settingsProvider).deviceId;
    final others = {...?ref.watch(deviceNamesProvider).value}..remove(me);
    final waiting = ref.watch(waitingChangesProvider).value ?? 0;
    final theme = Theme.of(context);
    final c = CassettePalette.of(context);
    const padding = EdgeInsets.symmetric(horizontal: 20);

    return Scaffold(
      backgroundColor: c.grouped,
      appBar: AppBar(title: const Text('Sync')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          const SectionFooter(
            'Keep your library the same on all your devices: books, places, bookmarks, colors and collections. '
            'Audio and pictures go there too.',
          ),
          if (folder == null && account == null)
            GroupedSection(indent: 60, children: [
              ListTile(
                contentPadding: padding,
                leading: const Icon(CupertinoIcons.rectangle_stack),
                title: const Text('Sync through a Cassette server'),
                subtitle: const Text('A server you or a friend runs. You need an account on it.'),
                onTap: () => openServerSignIn(context),
              ),
              ListTile(
                contentPadding: padding,
                leading: const Icon(CupertinoIcons.folder),
                title: const Text('Sync through a folder'),
                subtitle: Text(Platform.isAndroid
                    ? 'A folder that Syncthing or similar keeps the same on your devices. Choosing a folder on Android comes later.'
                    : 'A folder that iCloud Drive, Dropbox or Syncthing keeps the same on your devices.'),
                onTap: () => _chooseFolder(context),
              ),
            ])
          else ...[
            GroupedSection(indent: 60, children: [
              if (account != null)
                ListTile(
                  contentPadding: const EdgeInsets.only(left: 20, right: 8),
                  leading: const Icon(CupertinoIcons.rectangle_stack),
                  title: const Text('Server'),
                  subtitle: Text('${account.url}\n${account.email}'),
                  isThreeLine: true,
                  trailing: PopupMenuButton<String>(
                    tooltip: 'More',
                    icon: Icon(CupertinoIcons.ellipsis, size: 18, color: c.secondary),
                    onSelected: (v) {
                      if (v == 'signin') openServerSignIn(context, again: account);
                      if (v == 'signout') _signOut(context);
                    },
                    itemBuilder: (context) => [
                      const PopupMenuItem(value: 'signin', child: Text('Sign in again…')),
                      PopupMenuItem(value: 'signout', child: Text('Sign out', style: TextStyle(color: c.red))),
                    ],
                  ),
                )
              else
                ListTile(
                  contentPadding: const EdgeInsets.only(left: 20, right: 8),
                  leading: const Icon(CupertinoIcons.folder),
                  title: const Text('Folder'),
                  subtitle: Text(ref.watch(settingsProvider).syncFolderName ?? folder!),
                  trailing: TextButton(onPressed: () => ref.read(syncFolderProvider.notifier).set(null), child: const Text('Stop syncing')),
                ),
              if (service != null)
                ValueListenableBuilder<SyncStatus>(
                  valueListenable: service.status,
                  builder: (context, status, _) => _StatusTile(
                    status: status,
                    waiting: waiting,
                    onSync: () async {
                      unawaited(ref.read(fileSyncProvider)?.run(force: true));
                      await service.syncNow();
                    },
                  ),
                ),
            ]),
            if (ref.watch(settingsProvider).awayTooLong)
              GroupedSection(children: [
                ListTile(
                  contentPadding: padding,
                  leading: Icon(CupertinoIcons.clock, color: theme.colorScheme.error),
                  title: const Text('This device was offline for a long time'),
                  subtitle: const Text('Books or collections you deleted on your other devices may have come back. Check your library.'),
                  trailing: TextButton(
                    onPressed: () {
                      ref.read(settingsProvider).awayTooLong = false;
                      setState(() {});
                    },
                    child: const Text('OK'),
                  ),
                ),
              ]),
            GroupedSection(children: [
              if (ref.watch(fileSyncProvider) != null) const _FilesTile(),
              SwitchRow(
                title: 'Audio on Wi-Fi only',
                subtitle: 'On mobile data, sending and downloading audio waits. This also applies to Audiobookshelf downloads.',
                value: ref.watch(settingsProvider).downloadOnWifiOnly,
                onChanged: (v) {
                  ref.read(settingsProvider).downloadOnWifiOnly = v;
                  setState(() {});
                  if (!v) unawaited(ref.read(fileSyncProvider)?.run(force: true));
                },
              ),
            ]),
          ],
          GroupedSection(header: 'This device', children: [
            ListTile(
              contentPadding: padding,
              leading: const Icon(CupertinoIcons.device_phone_portrait),
              title: Text(name),
              trailing: Icon(CupertinoIcons.pencil, size: 20, color: c.secondary),
              onTap: () => _rename(context, name),
            ),
          ]),
          if (others.isNotEmpty)
            GroupedSection(header: 'Other devices', indent: 60, children: [
              for (final n in others.values.toList()..sort())
                ListTile(contentPadding: padding, leading: const Icon(CupertinoIcons.device_laptop), title: Text(n)),
            ]),
        ],
      ),
    );
  }

  Future<void> _signOut(BuildContext context) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text('Your library stays on this device and on the server. Changes made here won\'t reach your other devices until you sign in again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
              style: destructiveButtonStyle(context), onPressed: () => Navigator.pop(context, true), child: const Text('Sign out')),
        ],
      ),
    );
    if (yes == true) await ref.read(pbAccountProvider.notifier).signOut();
  }

  Future<void> _chooseFolder(BuildContext context) async {
    final native = ref.read(nativeFilesProvider);
    if (native.picksSyncFolder) {
      // iOS: the Files picker, which also gives the app lasting access.
      try {
        final picked = await native.pickSyncFolder();
        if (picked == null) return;
        await ref.read(syncFolderProvider.notifier).set(picked.path, bookmark: picked.bookmark, name: picked.name);
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Couldn\'t use that folder: $e')));
        }
      }
      return;
    }
    final path = await showDialog<String>(context: context, builder: (_) => const _FolderDialog());
    if (path == null || path.isEmpty) return;
    if (!await Directory(path).exists()) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('There\'s no folder at $path.')));
      }
      return;
    }
    // The sandboxed Mac app needs a bookmark to have the folder after a restart.
    String? bookmark;
    try {
      bookmark = await native.createBookmark(path, writable: true);
    } catch (_) {}
    await ref.read(syncFolderProvider.notifier).set(path, bookmark: bookmark, name: path.split('/').last);
  }

  Future<void> _rename(BuildContext context, String current) async {
    final controller = TextEditingController(text: current);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Name this device'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(helperText: 'Your other devices show this, as in "From your iPhone"'),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: const Text('Save')),
        ],
      ),
    );
    controller.dispose();
    if (name != null) await ref.read(deviceNameProvider.notifier).set(name);
  }
}

/// What's being sent, with a pause button, and the folder's size.
class _FilesTile extends ConsumerStatefulWidget {
  const _FilesTile();

  @override
  ConsumerState<_FilesTile> createState() => _FilesTileState();
}

class _FilesTileState extends ConsumerState<_FilesTile> {
  @override
  Widget build(BuildContext context) {
    final files = ref.watch(fileSyncProvider);
    if (files == null) return const SizedBox.shrink();
    final settings = ref.watch(settingsProvider);
    final space = ref.watch(syncFolderSpaceProvider).value;
    final theme = Theme.of(context);
    final sync = ref.watch(syncServiceProvider);
    return ListenableBuilder(
      listenable: Listenable.merge([files.status, sync?.status]),
      builder: (context, _) {
        final s = files.status.value;
        // While sync itself isn't working, nothing can be said to be up
        // to date: the line above says what's wrong.
        final phase = sync?.status.value.phase;
        if (s.phase == FilePhase.idle && (phase == SyncPhase.failing || phase == SyncPhase.offline)) return const SizedBox.shrink();
        final lines = <String>[
          if (s.phase == FilePhase.hashing) 'Getting audio ready…',
          if (s.phase == FilePhase.sending || s.phase == FilePhase.waiting)
            'Sending ${s.filesLeft} file${s.filesLeft == 1 ? '' : 's'}, ${formatBytes(s.bytesLeft)} left'
                '${s.why == null ? '' : ' · ${s.why}'}',
          if (s.phase == FilePhase.failing && s.error != null) s.error!,
          if (s.phase == FilePhase.failing && s.retryAt != null) 'Trying again later.',
          if (space != null) 'Stored there: ${formatBytes(space)} of audio and pictures',
        ];
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 20),
          leading: Icon(s.phase == FilePhase.failing ? CupertinoIcons.exclamationmark_triangle : CupertinoIcons.cloud_upload,
              color: s.phase == FilePhase.failing ? theme.colorScheme.error : null),
          title: Text(switch (s.phase) {
            FilePhase.idle => 'Audio and pictures are up to date',
            FilePhase.hashing => 'Getting ready',
            FilePhase.sending => 'Sending files',
            FilePhase.waiting => s.why ?? 'Waiting',
            FilePhase.failing => 'Couldn\'t send files',
          }),
          subtitle: lines.isEmpty ? null : Text(lines.join('\n')),
          trailing: s.phase == FilePhase.idle && !settings.uploadsPaused
              ? null
              : TextButton(
                  onPressed: () {
                    settings.uploadsPaused = !settings.uploadsPaused;
                    if (!settings.uploadsPaused) unawaited(files.run(force: true));
                    setState(() {});
                  },
                  child: Text(settings.uploadsPaused ? 'Resume' : 'Pause'),
                ),
        );
      },
    );
  }
}

class _StatusTile extends StatelessWidget {
  const _StatusTile({required this.status, required this.waiting, required this.onSync});

  final SyncStatus status;
  final int waiting;
  final Future<void> Function() onSync;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (icon, title) = switch (status.phase) {
      SyncPhase.syncing => (const SizedBox.square(dimension: 24, child: Padding(padding: EdgeInsets.all(3), child: CircularProgressIndicator(strokeWidth: 2))), 'Syncing…'),
      SyncPhase.offline => (const Icon(CupertinoIcons.wifi_slash), 'Offline. Syncs when the network is back.'),
      SyncPhase.failing => (Icon(CupertinoIcons.exclamationmark_circle, color: theme.colorScheme.error), 'Couldn\'t sync'),
      SyncPhase.idle => (const Icon(CupertinoIcons.checkmark_circle), status.lastSynced == null ? 'Not synced yet' : 'Synced ${syncedAgo(status.lastSynced!, DateTime.now())}'),
    };
    final lines = [
      if (status.phase == SyncPhase.failing && status.error != null) status.error!,
      if (status.phase == SyncPhase.failing && status.retryAt != null) 'Trying again ${_inTime(status.retryAt!)}.',
      if (status.phase == SyncPhase.failing && status.lastSynced != null) 'Last synced ${syncedAgo(status.lastSynced!, DateTime.now())}.',
      if (waiting > 0) '$waiting change${waiting == 1 ? '' : 's'} waiting to be sent',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 20),
          leading: icon,
          title: Text(title),
          subtitle: lines.isEmpty ? null : Text(lines.join('\n')),
        ),
        ActionRow(
          icon: CupertinoIcons.arrow_2_circlepath,
          label: 'Sync now',
          onTap: status.phase == SyncPhase.syncing ? null : onSync,
        ),
      ],
    );
  }

  static String _inTime(DateTime at) {
    final s = at.difference(DateTime.now()).inSeconds;
    if (s < 60) return 'in a moment';
    final m = (s / 60).round();
    return 'in $m min';
  }
}

/// "just now", "5 min ago", "3 h ago", or the date.
String syncedAgo(DateTime at, DateTime now) {
  final d = now.difference(at);
  if (d.inSeconds < 60) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  return 'on ${at.year}-${at.month.toString().padLeft(2, '0')}-${at.day.toString().padLeft(2, '0')}';
}

class _FolderDialog extends StatefulWidget {
  const _FolderDialog();

  @override
  State<_FolderDialog> createState() => _FolderDialogState();
}

class _FolderDialogState extends State<_FolderDialog> {
  final _path = TextEditingController();

  static bool get _desktop => Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  @override
  void dispose() {
    _path.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Sync through a folder'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Each device adds its changes to its own file in the folder, and reads everyone else\'s.'),
            const SizedBox(height: 12),
            TextField(
              controller: _path,
              autofocus: true,
              // A path: "--" must stay two hyphens, and nothing gets "corrected".
              autocorrect: false,
              enableSuggestions: false,
              smartDashesType: SmartDashesType.disabled,
              smartQuotesType: SmartQuotesType.disabled,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(labelText: 'Folder', hintText: '/Users/me/Dropbox/Cassette Sync'),
              onSubmitted: (v) => Navigator.pop(context, v.trim()),
            ),
            if (_desktop)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: TextButton.icon(
                  icon: const Icon(CupertinoIcons.folder),
                  label: const Text('Choose…'),
                  onPressed: () async {
                    final dir = await FilePicker.getDirectoryPath(dialogTitle: 'Sync folder');
                    if (dir != null) setState(() => _path.text = dir);
                  },
                ),
              ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, _path.text.trim()), child: const Text('Sync')),
        ],
      );
}

/// In the library's bar: shown only while sync is failing, and opens Sync.
class SyncProblemButton extends ConsumerWidget {
  const SyncProblemButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final service = ref.watch(syncServiceProvider);
    if (service == null) return const SizedBox.shrink();
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: service.status,
      builder: (context, status, _) => status.phase != SyncPhase.failing
          ? const SizedBox.shrink()
          : IconButton(
              tooltip: 'Sync isn\'t working',
              icon: Icon(CupertinoIcons.exclamationmark_circle, color: Theme.of(context).colorScheme.error),
              onPressed: () => openSyncScreen(context),
            ),
    );
  }
}

void openSyncScreen(BuildContext context) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SyncScreen()));
