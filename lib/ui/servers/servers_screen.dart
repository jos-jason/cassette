import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers.dart';
import '../../sources/abs/abs_client.dart';
import '../../sources/abs/abs_models.dart';
import '../../sources/abs/abs_providers.dart';
import '../common/ios_widgets.dart';
import '../library/format.dart';
import '../theme.dart';

/// The Audiobookshelf servers signed in to: add one, sign in again, or
/// sign out (which forgets its books on this device, not on the server).
class ServersScreen extends ConsumerWidget {
  const ServersScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final servers = ref.watch(absServersProvider);
    final used = ref.watch(absUsedSpaceProvider).value ?? const {};
    return Scaffold(
      backgroundColor: CassettePalette.of(context).grouped,
      appBar: AppBar(title: const Text('Audiobookshelf Servers')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          const SectionFooter(
            'Listen to books on Audiobookshelf servers, yours or someone else\'s, next to the books on this device. '
            'Each server needs an account on it.',
          ),
          GroupedSection(children: [
            for (final s in servers)
              ListTile(
                contentPadding: const EdgeInsets.only(left: 20, right: 8),
                leading: const Icon(CupertinoIcons.rectangle_stack),
                title: Text(s.displayName),
                subtitle: Text([
                  s.username,
                  if (s.serverVersion.isNotEmpty) 'version ${s.serverVersion}',
                  if (!s.canDownload) 'can\'t download',
                  if ((used[s.id] ?? 0) > 0) '${formatBytes(used[s.id]!)} downloaded',
                ].join(' · ')),
                trailing: PopupMenuButton<String>(
                  tooltip: 'More',
                  icon: Icon(CupertinoIcons.ellipsis, size: 18, color: CassettePalette.of(context).secondary),
                  onSelected: (v) async {
                    if (v == 'signin') await openSignIn(context, replacing: s);
                    if (v == 'remove' && context.mounted) await _confirmRemove(context, ref, s);
                  },
                  itemBuilder: (context) => [
                    const PopupMenuItem(value: 'signin', child: Text('Sign in again…')),
                    PopupMenuItem(value: 'remove', child: Text('Sign out and remove', style: TextStyle(color: CassettePalette.of(context).red))),
                  ],
                ),
              ),
            ActionRow(icon: CupertinoIcons.add, label: 'Add a server', onTap: () => openSignIn(context)),
          ]),
          if (servers.isNotEmpty) const GroupedSection(children: [_WifiOnlySwitch()]),
        ],
      ),
    );
  }

  static Future<void> _confirmRemove(BuildContext context, WidgetRef ref, AbsServer s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Sign out of ${s.displayName}?'),
        content: const Text('Its books and downloads disappear from Cassette on this device. Nothing on the server changes, and you can add it again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
              style: destructiveButtonStyle(context), onPressed: () => Navigator.pop(context, true), child: const Text('Sign out')),
        ],
      ),
    );
    if (ok == true) await ref.read(absServersProvider.notifier).remove(s.id);
  }
}

/// The sign-in form; with [replacing], for a server already added whose
/// sign-in ran out. Returns the server, or null when cancelled.
Future<AbsServer?> openSignIn(BuildContext context, {AbsServer? replacing}) => Navigator.of(context).push<AbsServer>(
      MaterialPageRoute(fullscreenDialog: true, builder: (_) => SignInScreen(replacing: replacing)),
    );

class SignInScreen extends ConsumerStatefulWidget {
  const SignInScreen({super.key, this.replacing});
  final AbsServer? replacing;

  @override
  ConsumerState<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends ConsumerState<SignInScreen> {
  late final address = TextEditingController(text: widget.replacing?.url ?? '');
  late final username = TextEditingController(text: widget.replacing?.username ?? '');
  final password = TextEditingController();
  var busy = false;
  String? error;

  @override
  void dispose() {
    address.dispose();
    username.dispose();
    password.dispose();
    super.dispose();
  }

  bool get _ready => address.text.trim().isNotEmpty && username.text.trim().isNotEmpty && !busy;

  Future<void> _signIn() async {
    final url = normalizeServerAddress(address.text);
    if (url == null) {
      setState(() => error = 'That isn\'t a server address.');
      return;
    }
    // A password over plain http to a server away from home can be read on the way.
    if (url.scheme == 'http' && !isLocalHost(url.host)) {
      final go = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('This connection isn\'t private'),
          content: Text('${url.host} uses http, not https, so your password and listening could be read on the way. Sign in anyway?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Sign in anyway')),
          ],
        ),
      );
      if (go != true) return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final server = await ref
          .read(absServersProvider.notifier)
          .signIn(url.toString(), username.text.trim(), password.text, replacing: widget.replacing);
      if (mounted) Navigator.pop(context, server);
    } on AbsException catch (e) {
      if (mounted) setState(() => error = e.message);
    } catch (e) {
      if (mounted) setState(() => error = 'Couldn\'t sign in: $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: CassettePalette.of(context).grouped,
      appBar: AppBar(
        title: Text(widget.replacing == null ? 'Add a Server' : 'Sign In Again'),
        automaticallyImplyLeading: false,
        leadingWidth: BarTextButton.leadingWidth,
        leading: BarTextButton('Cancel', onPressed: () => Navigator.pop(context)),
        actions: [BarTextButton('Sign in', onPressed: _ready ? _signIn : null)],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          GroupedSection(
            footer: 'Your password is sent only to this server. Cassette keeps the sign-in in this device\'s keychain, not the password.',
            children: [
              TextField(
                controller: address,
                enabled: widget.replacing == null && !busy,
                decoration: const InputDecoration(labelText: 'Server address', hintText: '192.168.1.20:13378 or books.example.com'),
                keyboardType: TextInputType.url,
                autocorrect: false,
                onChanged: (_) => setState(() {}),
              ),
              TextField(
                controller: username,
                enabled: !busy,
                decoration: const InputDecoration(labelText: 'User name'),
                autocorrect: false,
                autofillHints: const [AutofillHints.username],
                onChanged: (_) => setState(() {}),
              ),
              TextField(
                controller: password,
                enabled: !busy,
                decoration: const InputDecoration(labelText: 'Password'),
                obscureText: true,
                autofillHints: const [AutofillHints.password],
                onSubmitted: (_) => _ready ? _signIn() : null,
              ),
            ],
          ),
          if (busy) const Padding(padding: EdgeInsets.fromLTRB(36, 16, 36, 0), child: LinearProgressIndicator()),
          if (error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(36, 16, 36, 0),
              child: Text(error!, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.error)),
            ),
        ],
      ),
    );
  }
}

class _WifiOnlySwitch extends ConsumerStatefulWidget {
  const _WifiOnlySwitch();

  @override
  ConsumerState<_WifiOnlySwitch> createState() => _WifiOnlySwitchState();
}

class _WifiOnlySwitchState extends ConsumerState<_WifiOnlySwitch> {
  late var on = ref.read(settingsProvider).downloadOnWifiOnly;

  @override
  Widget build(BuildContext context) => SwitchRow(
        title: 'Download on Wi-Fi only',
        subtitle: 'On mobile data, downloads wait unless you choose Download anyway.',
        value: on,
        onChanged: (v) {
          ref.read(settingsProvider).downloadOnWifiOnly = v;
          setState(() => on = v);
        },
      );
}
