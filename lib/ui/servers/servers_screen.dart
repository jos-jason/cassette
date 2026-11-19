import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers.dart';
import '../../sources/abs/abs_client.dart';
import '../../sources/abs/abs_models.dart';
import '../../sources/abs/abs_providers.dart';
import '../library/format.dart';

/// The Audiobookshelf servers signed in to: add one, sign in again, or
/// sign out (which forgets its books on this device, not on the server).
class ServersScreen extends ConsumerWidget {
  const ServersScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final servers = ref.watch(absServersProvider);
    final used = ref.watch(absUsedSpaceProvider).value ?? const {};
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Audiobookshelf servers')),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Text(
              'Listen to books on Audiobookshelf servers, yours or someone else\'s, next to the books on this device. '
              'Each server needs an account on it.',
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          for (final s in servers)
            ListTile(
              leading: const Icon(Icons.dns_outlined),
              title: Text(s.displayName),
              subtitle: Text([
                s.username,
                if (s.serverVersion.isNotEmpty) 'version ${s.serverVersion}',
                if (!s.canDownload) 'can\'t download',
                if ((used[s.id] ?? 0) > 0) '${formatBytes(used[s.id]!)} downloaded',
              ].join(' · ')),
              trailing: PopupMenuButton<String>(
                tooltip: 'More',
                onSelected: (v) async {
                  if (v == 'signin') await openSignIn(context, replacing: s);
                  if (v == 'remove' && context.mounted) await _confirmRemove(context, ref, s);
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'signin', child: Text('Sign in again…')),
                  PopupMenuItem(value: 'remove', child: Text('Sign out and remove')),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(onPressed: () => openSignIn(context), icon: const Icon(Icons.add), label: const Text('Add a server')),
            ),
          ),
          if (servers.isNotEmpty) const _WifiOnlySwitch(),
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
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Sign out')),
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
      appBar: AppBar(
        title: Text(widget.replacing == null ? 'Add a server' : 'Sign in again'),
        leading: IconButton(icon: const Icon(Icons.close), tooltip: 'Cancel', onPressed: () => Navigator.pop(context)),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(onPressed: _ready ? _signIn : null, child: const Text('Sign in')),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: address,
            enabled: widget.replacing == null && !busy,
            decoration: const InputDecoration(labelText: 'Server address', hintText: '192.168.1.20:13378 or books.example.com'),
            keyboardType: TextInputType.url,
            autocorrect: false,
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: username,
            enabled: !busy,
            decoration: const InputDecoration(labelText: 'User name'),
            autocorrect: false,
            autofillHints: const [AutofillHints.username],
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: password,
            enabled: !busy,
            decoration: const InputDecoration(labelText: 'Password'),
            obscureText: true,
            autofillHints: const [AutofillHints.password],
            onSubmitted: (_) => _ready ? _signIn() : null,
          ),
          const SizedBox(height: 16),
          if (busy) const LinearProgressIndicator(),
          if (error != null) Text(error!, style: TextStyle(color: theme.colorScheme.error)),
          const SizedBox(height: 16),
          Text(
            'Your password is sent only to this server. Cassette keeps the sign-in in this device\'s keychain, not the password.',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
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
  Widget build(BuildContext context) => SwitchListTile(
        secondary: const Icon(Icons.wifi),
        title: const Text('Download on Wi-Fi only'),
        subtitle: const Text('On mobile data, downloads wait unless you choose Download anyway.'),
        value: on,
        onChanged: (v) {
          ref.read(settingsProvider).downloadOnWifiOnly = v;
          setState(() => on = v);
        },
      );
}
