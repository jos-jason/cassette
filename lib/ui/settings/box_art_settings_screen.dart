import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../art/art_providers.dart';
import '../../art/custom_image_server.dart';
import '../../sync/sync_providers.dart';
import '../common/ios_widgets.dart';
import '../sync/sync_screen.dart';
import '../theme.dart';

/// How box art is made: Gemini with the user's own key, the Cassette
/// server they sync with, or an image server of their own.
class BoxArtSettingsScreen extends ConsumerStatefulWidget {
  const BoxArtSettingsScreen({super.key});

  @override
  ConsumerState<BoxArtSettingsScreen> createState() => _BoxArtSettingsScreenState();
}

class _BoxArtSettingsScreenState extends ConsumerState<BoxArtSettingsScreen> {
  final key = TextEditingController();
  var hidden = true;

  late final _saved = ref.read(customImageConfigProvider);
  late final address = TextEditingController(text: _saved?.address ?? '');
  late final username = TextEditingController(text: _saved?.username ?? '');
  late final secret = TextEditingController();
  late final model = TextEditingController(text: _saved?.model ?? '');
  late final width = TextEditingController(text: '${_saved?.width ?? 1408}');
  late final height = TextEditingController(text: '${_saved?.height ?? 256}');
  late var format = _saved?.format ?? ImageServerFormat.openai;
  late var auth = _saved?.auth ?? ImageServerAuth.none;
  ConnectionResult? tested;
  var testing = false;

  @override
  void initState() {
    super.initState();
    for (final c in [key, address, username, secret, model, width, height]) {
      c.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    for (final c in [key, address, username, secret, model, width, height]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _saveKey() async {
    await ref.read(imageKeyVaultProvider).write(key.text.trim());
    ref.invalidate(geminiKeyProvider);
    key.clear();
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Key saved on this device.')));
  }

  Future<void> _removeKey() async {
    await ref.read(imageKeyVaultProvider).delete();
    ref.invalidate(geminiKeyProvider);
  }

  /// What the form says, or null while the address can't be one.
  CustomImageConfig? get _form {
    final uri = cleanAddress(address.text);
    if (uri == null) return null;
    return CustomImageConfig(
      address: uri.toString(),
      format: format,
      auth: auth,
      username: auth == ImageServerAuth.basic ? username.text.trim() : '',
      model: model.text.trim(),
      width: int.tryParse(width.text.trim()) ?? format.width,
      height: int.tryParse(height.text.trim()) ?? format.height,
    );
  }

  Future<void> _test() async {
    final config = _form;
    if (config == null) return;
    setState(() {
      testing = true;
      tested = null;
    });
    final typed = secret.text.trim();
    final stored = typed.isNotEmpty ? typed : await ref.read(imageKeyVaultProvider).readCustom();
    final result = await CustomImageGenerator(config, secret: stored).test();
    if (mounted) {
      setState(() {
        testing = false;
        tested = result;
      });
    }
  }

  Future<void> _saveServer() async {
    final config = _form;
    if (config == null) return;
    final vault = ref.read(imageKeyVaultProvider);
    if (auth == ImageServerAuth.none) {
      await vault.deleteCustom();
    } else if (secret.text.trim().isNotEmpty) {
      await vault.writeCustom(secret.text.trim());
    }
    ref.invalidate(customSecretProvider);
    ref.read(customImageConfigProvider.notifier).set(config);
    secret.clear();
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Server saved on this device.')));
  }

  Widget _geminiSection(bool hasKey) => GroupedSection(
        header: 'Gemini key',
        footer: 'Pictures are made by Google\'s Gemini image model with your own key, so Google bills you for each one. '
            'Check Google\'s price list for the current cost. The key stays on this device, in its secure storage, and never syncs.',
        children: [
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            leading: Icon(hasKey ? CupertinoIcons.checkmark_circle : CupertinoIcons.circle),
            title: Text(hasKey ? 'A key is saved' : 'No key saved'),
          ),
          TextField(
            controller: key,
            obscureText: hidden,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: hasKey ? 'Replace the key' : 'Paste your Gemini key',
              suffixIcon: IconButton(
                tooltip: hidden ? 'Show' : 'Hide',
                icon: Icon(hidden ? CupertinoIcons.eye : CupertinoIcons.eye_slash),
                onPressed: () => setState(() => hidden = !hidden),
              ),
            ),
          ),
          ActionRow(icon: CupertinoIcons.checkmark, label: 'Save key', onTap: key.text.trim().isEmpty ? null : _saveKey),
          if (hasKey) ActionRow(icon: CupertinoIcons.trash, label: 'Remove key', destructive: true, onTap: _removeKey),
        ],
      );

  Widget _cassetteSection() {
    final signedIn = ref.watch(pbAccountProvider) != null;
    final makes = ref.watch(syncServerMakesBoxArtProvider);
    final (icon, text) = !signedIn
        ? (CupertinoIcons.circle, 'Not signed in to a Cassette server')
        : makes.isLoading
            ? (CupertinoIcons.ellipsis_circle, 'Asking your server…')
            : makes.value == true
                ? (CupertinoIcons.checkmark_circle, 'Your server can make box art')
                : (CupertinoIcons.exclamationmark_circle, 'Your server isn\'t set up to make box art');
    return GroupedSection(
      header: 'Cassette server',
      footer: 'Your sync server makes the pictures, so a Gemini key or the address of your model lives only there and every device that syncs can use it. '
          'The server guide (in the server folder) says how to set it up.',
      children: [
        ListTile(contentPadding: const EdgeInsets.symmetric(horizontal: 20), leading: Icon(icon), title: Text(text)),
        if (!signedIn) ActionRow(icon: CupertinoIcons.arrow_2_circlepath, label: 'Sync…', onTap: () => openSyncScreen(context)),
        if (signedIn && !makes.isLoading)
          ActionRow(icon: CupertinoIcons.refresh, label: 'Check again', onTap: () => ref.invalidate(syncServerMakesBoxArtProvider)),
      ],
    );
  }

  Widget _customSection(bool hasSecret) {
    final uri = cleanAddress(address.text);
    final insecure = uri != null && isInsecureRemote(uri);
    final c = CassettePalette.of(context);
    return Column(children: [
      GroupedSection(
        header: 'Your image server',
        footer: 'The address, format and login stay on this device and never sync. '
            '${insecure ? 'This address is on the internet and not encrypted (http), so the login would cross the network in the open. Use https if you can.' : 'On your home network, plain http is fine.'}',
        children: [
          TextField(
            controller: address,
            keyboardType: TextInputType.url,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: 'Address',
              hintText: 'http://192.168.1.20:8080',
              errorText: address.text.trim().isNotEmpty && uri == null ? 'That doesn\'t look like an address' : null,
            ),
          ),
          PickerRow<ImageServerFormat>(
            label: 'Format',
            value: format,
            options: {for (final f in ImageServerFormat.values) f: f.label},
            onChanged: (v) => setState(() {
              format = v;
              tested = null;
            }),
          ),
          PickerRow<ImageServerAuth>(
            label: 'Login',
            value: auth,
            options: const {
              ImageServerAuth.none: 'None',
              ImageServerAuth.token: 'A token',
              ImageServerAuth.basic: 'Username and password',
            },
            onChanged: (v) => setState(() {
              auth = v;
              tested = null;
            }),
          ),
          if (auth == ImageServerAuth.basic)
            TextField(
              controller: username,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(labelText: 'Username'),
            ),
          if (auth != ImageServerAuth.none)
            TextField(
              controller: secret,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: auth == ImageServerAuth.token
                    ? (hasSecret ? 'Replace the token' : 'Token')
                    : (hasSecret ? 'Replace the password' : 'Password'),
              ),
            ),
          TextField(
            controller: model,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(labelText: 'Model name (if it needs one)'),
          ),
          Row(children: [
            for (final (controller, label) in [(width, 'Width'), (height, 'Height')])
              Expanded(
                child: TextField(
                  controller: controller,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: InputDecoration(labelText: '$label (px)'),
                ),
              ),
          ]),
        ],
      ),
      GroupedSection(
        footer: 'The picture should be wide: a shape near 5.5 : 1 loses the least when it is cropped to the box.',
        children: [
          ActionRow(icon: CupertinoIcons.wifi, label: testing ? 'Testing…' : 'Test connection', onTap: _form == null || testing ? null : _test),
          if (tested case final t?)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              leading: Icon(t.ok ? CupertinoIcons.checkmark_circle : CupertinoIcons.exclamationmark_circle, color: t.ok ? null : c.red),
              title: Text(t.message),
            ),
          ActionRow(icon: CupertinoIcons.checkmark, label: 'Save server', onTap: _form == null ? null : _saveServer),
        ],
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final c = CassettePalette.of(context);
    final choice = ref.watch(imageProviderProvider);
    final savedKey = ref.watch(geminiKeyProvider).value;
    final hasKey = savedKey != null && savedKey.isNotEmpty;
    final hasSecret = (ref.watch(customSecretProvider).value ?? '').isNotEmpty;
    final active = ref.watch(activeImageMakerProvider);
    final showGemini = choice == ImageProviderChoice.auto || choice == ImageProviderChoice.gemini;
    return Scaffold(
      backgroundColor: c.grouped,
      appBar: AppBar(title: const Text('Box art generation')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          GroupedSection(
            header: 'Make pictures with',
            footer: choice == ImageProviderChoice.auto
                ? 'Automatic uses your Cassette server if it can make box art, otherwise the Gemini key on this device.'
                : null,
            children: [
              PickerRow<ImageProviderChoice>(
                label: 'Maker',
                value: choice,
                options: {for (final p in ImageProviderChoice.values) p: p.label},
                onChanged: (v) => ref.read(imageProviderProvider.notifier).set(v),
              ),
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                leading: Icon(active.value != null ? CupertinoIcons.checkmark_circle : CupertinoIcons.circle),
                title: Text(active.isLoading ? 'Checking…' : (active.value?.description ?? 'Nothing is set up yet.')),
              ),
            ],
          ),
          if (showGemini) _geminiSection(hasKey),
          if (choice == ImageProviderChoice.cassette || choice == ImageProviderChoice.auto) _cassetteSection(),
          if (choice == ImageProviderChoice.custom) _customSection(hasSecret),
        ],
      ),
    );
  }
}

void openBoxArtSettings(BuildContext context) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const BoxArtSettingsScreen()));
