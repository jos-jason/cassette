import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../art/art_providers.dart';
import '../common/ios_widgets.dart';
import '../theme.dart';

/// Where the user pastes their own Gemini key for box art generation.
class BoxArtSettingsScreen extends ConsumerStatefulWidget {
  const BoxArtSettingsScreen({super.key});

  @override
  ConsumerState<BoxArtSettingsScreen> createState() => _BoxArtSettingsScreenState();
}

class _BoxArtSettingsScreenState extends ConsumerState<BoxArtSettingsScreen> {
  final key = TextEditingController();
  var hidden = true;

  @override
  void initState() {
    super.initState();
    key.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    key.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    await ref.read(imageKeyVaultProvider).write(key.text.trim());
    ref.invalidate(geminiKeyProvider);
    key.clear();
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Key saved on this device.')));
  }

  Future<void> _remove() async {
    await ref.read(imageKeyVaultProvider).delete();
    ref.invalidate(geminiKeyProvider);
  }

  @override
  Widget build(BuildContext context) {
    final c = CassettePalette.of(context);
    final saved = ref.watch(geminiKeyProvider).value;
    final hasKey = saved != null && saved.isNotEmpty;
    return Scaffold(
      backgroundColor: c.grouped,
      appBar: AppBar(title: const Text('Box art generation')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          GroupedSection(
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
              ActionRow(
                icon: CupertinoIcons.checkmark,
                label: 'Save key',
                onTap: key.text.trim().isEmpty ? null : _save,
              ),
              if (hasKey) ActionRow(icon: CupertinoIcons.trash, label: 'Remove key', destructive: true, onTap: _remove),
            ],
          ),
        ],
      ),
    );
  }
}

void openBoxArtSettings(BuildContext context) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const BoxArtSettingsScreen()));
