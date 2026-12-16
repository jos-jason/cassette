import 'dart:typed_data';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../art/art_providers.dart';
import '../../art/box_art_crop.dart';
import '../../art/gemini_image_service.dart';
import '../common/ios_widgets.dart';
import '../settings/box_art_settings_screen.dart';
import '../theme.dart';

/// What the user chose to keep: the picture (already 5.5 : 1) and the
/// prompt that made it.
typedef GeneratedBoxArt = ({Uint8List bytes, String prompt});

/// Asks for a prompt, makes a picture with Gemini, shows it, and returns
/// it if the user keeps it.
Future<GeneratedBoxArt?> generateBoxArt(BuildContext context, {required String initialPrompt}) =>
    Navigator.of(context).push<GeneratedBoxArt>(
      MaterialPageRoute(fullscreenDialog: true, builder: (_) => GenerateBoxArtScreen(initialPrompt: initialPrompt)),
    );

class GenerateBoxArtScreen extends ConsumerStatefulWidget {
  const GenerateBoxArtScreen({super.key, required this.initialPrompt});
  final String initialPrompt;

  @override
  ConsumerState<GenerateBoxArtScreen> createState() => _GenerateBoxArtScreenState();
}

class _GenerateBoxArtScreenState extends ConsumerState<GenerateBoxArtScreen> {
  late final prompt = TextEditingController(text: widget.initialPrompt);
  Uint8List? result;
  String? madeWith;
  String? error;
  var working = false;

  @override
  void dispose() {
    prompt.dispose();
    super.dispose();
  }

  Future<void> _generate() async {
    final maker = ref.read(activeImageMakerProvider).value;
    final text = prompt.text.trim();
    setState(() {
      working = true;
      error = null;
    });
    try {
      if (maker == null) throw ImageGenerationException(ImageFailure.noKey);
      final raw = await maker.generator.generate(text);
      final cropped = await cropToAspect(raw);
      if (!mounted) return;
      setState(() {
        result = cropped;
        madeWith = text;
      });
    } on ImageGenerationException catch (e) {
      if (mounted) setState(() => error = e.message);
    } catch (_) {
      // A reply that isn't a picture.
      if (mounted) setState(() => error = ImageGenerationException(ImageFailure.noImage).message);
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = CassettePalette.of(context);
    final maker = ref.watch(activeImageMakerProvider);
    final ready = maker.value;
    final canGenerate = ready != null && !working && prompt.text.trim().isNotEmpty;
    return Scaffold(
      backgroundColor: c.grouped,
      appBar: AppBar(
        title: const Text('Generate Box Art'),
        automaticallyImplyLeading: false,
        leadingWidth: BarTextButton.leadingWidth,
        leading: BarTextButton('Cancel', onPressed: () => Navigator.pop(context)),
        actions: [
          BarTextButton('Use', onPressed: result == null || working ? null : () => Navigator.pop(context, (bytes: result!, prompt: madeWith!))),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          if (maker.hasValue && ready == null)
            GroupedSection(
              footer: 'Pictures are made with your own Gemini key, your Cassette server, or an image server you run.',
              children: [ActionRow(icon: CupertinoIcons.lock, label: 'Choose how to make box art…', onTap: () => openBoxArtSettings(context))],
            ),
          GroupedSection(
            header: 'Prompt',
            footer: '${ready == null ? '' : '${ready.description} '}Describe the picture. It is made very wide and Cassette crops the middle to fit the box.',
            children: [
              TextField(
                controller: prompt,
                minLines: 4,
                maxLines: 8,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(hintText: 'What should the box look like?'),
              ),
              ActionRow(
                icon: CupertinoIcons.sparkles,
                label: result == null ? 'Generate' : 'Try again',
                onTap: canGenerate ? _generate : null,
              ),
            ],
          ),
          if (working) const Padding(padding: EdgeInsets.fromLTRB(36, 16, 36, 0), child: LinearProgressIndicator()),
          if (error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(36, 16, 36, 0),
              child: Text(error!, style: TextStyle(color: c.red)),
            ),
          if (result != null)
            GroupedSection(
              header: 'Preview',
              footer: 'Nothing is kept until you press Use, then Save on the book.',
              children: [
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: AspectRatio(aspectRatio: boxArtAspect, child: Image.memory(result!, fit: BoxFit.cover, gaplessPlayback: true)),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
