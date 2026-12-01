import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../sources/abs/abs_client.dart' show isLocalHost, normalizeServerAddress;
import '../../sync/pocketbase/pb_account.dart';
import '../../sync/pocketbase/pocketbase_backend.dart';
import '../../sync/sync_providers.dart';
import '../common/ios_widgets.dart';
import '../theme.dart';

void openServerSignIn(BuildContext context, {PbAccount? again}) => Navigator.of(context)
    .push(MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => ServerSignInScreen(again: again)));

/// Signing in to a Cassette server, to sync through it. Accounts are made
/// by whoever runs the server; there's no registering here.
class ServerSignInScreen extends ConsumerStatefulWidget {
  const ServerSignInScreen({super.key, this.again});

  /// Signing in again to this account.
  final PbAccount? again;

  @override
  ConsumerState<ServerSignInScreen> createState() => _ServerSignInScreenState();
}

class _ServerSignInScreenState extends ConsumerState<ServerSignInScreen> {
  late final address = TextEditingController(text: widget.again?.url ?? '');
  late final email = TextEditingController(text: widget.again?.email ?? '');
  final password = TextEditingController();
  var busy = false;
  String? error;

  @override
  void dispose() {
    address.dispose();
    email.dispose();
    password.dispose();
    super.dispose();
  }

  bool get _ready => address.text.trim().isNotEmpty && email.text.trim().isNotEmpty && password.text.isNotEmpty && !busy;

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
          content: Text('${url.host} uses http, not https, so your password and library could be read on the way. Sign in anyway?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Sign in anyway')),
          ],
        ),
      );
      if (go != true || !mounted) return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final (account, token) = await signInToServer(url, email.text.trim(), password.text);
      if (!mounted) return;
      await ref.read(pbAccountProvider.notifier).signedIn(account, token);
      if (mounted) Navigator.pop(context);
    } on ServerProblem catch (e) {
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
        title: Text(widget.again == null ? 'Cassette Server' : 'Sign In Again'),
        automaticallyImplyLeading: false,
        leadingWidth: BarTextButton.leadingWidth,
        leading: BarTextButton('Cancel', onPressed: () => Navigator.pop(context)),
        actions: [BarTextButton('Sign in', onPressed: _ready ? _signIn : null)],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          GroupedSection(
            footer: 'Whoever runs the server makes your account. Your password is sent only to that server. '
                'Cassette keeps the sign-in in this device\'s keychain, not the password.',
            children: [
              TextField(
                controller: address,
                enabled: widget.again == null && !busy,
                decoration: const InputDecoration(labelText: 'Server address', hintText: 'sync.example.com or 192.168.1.20:8090'),
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                smartDashesType: SmartDashesType.disabled,
                onChanged: (_) => setState(() {}),
              ),
              TextField(
                controller: email,
                enabled: widget.again == null && !busy,
                decoration: const InputDecoration(labelText: 'Email'),
                keyboardType: TextInputType.emailAddress,
                autocorrect: false,
                enableSuggestions: false,
                autofillHints: const [AutofillHints.email],
                onChanged: (_) => setState(() {}),
              ),
              TextField(
                controller: password,
                enabled: !busy,
                decoration: const InputDecoration(labelText: 'Password'),
                obscureText: true,
                autofillHints: const [AutofillHints.password],
                onChanged: (_) => setState(() {}),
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
