import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers.dart';
import '../cassette/cassette_view.dart';
import 'player_screen.dart' show SleepCountdown;

/// The Swift app's player settings: speed, skip length, sleep timer, and
/// how the cassette looks.
Future<void> showPlayerSettings(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const _PlayerSettings(),
    );

const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0, 3.5, 4.0];
const skipOptions = [10, 15, 30, 45, 60];
const sleepOptions = [5, 10, 15, 30, 45, 60, 90, 120];

String speedLabel(double s) => s == 1 ? '1×' : '${s.toString().replaceAll(RegExp(r'\.0$'), '')}×';

class _PlayerSettings extends ConsumerStatefulWidget {
  const _PlayerSettings();

  @override
  ConsumerState<_PlayerSettings> createState() => _PlayerSettingsState();
}

class _PlayerSettingsState extends ConsumerState<_PlayerSettings> {
  var sleepMinutes = 30;

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(playbackControllerProvider);
    final settings = ref.watch(settingsProvider);
    final theme = Theme.of(context);

    Widget header(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(0, 16, 0, 8),
          child: Text(text, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
        );

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          children: [
            header('Speed'),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final s in speeds)
                ChoiceChip(
                  label: Text(speedLabel(s)),
                  selected: settings.playbackSpeed == s,
                  onSelected: (_) async {
                    await controller.setSpeed(s);
                    setState(() {});
                  },
                ),
            ]),
            header('Skip'),
            SegmentedButton<int>(
              showSelectedIcon: false, // a checkmark doesn't fit five segments on a phone
              segments: [for (final s in skipOptions) ButtonSegment(value: s, label: Text('${s}s'))],
              selected: {settings.skipSeconds},
              onSelectionChanged: (v) => setState(() => controller.setSkipSeconds(v.single)),
            ),
            header('Sleep timer'),
            ValueListenableBuilder(
              valueListenable: controller.sleepAt,
              builder: (_, at, _) => at != null
                  ? Row(children: [
                      const Icon(Icons.bedtime_outlined),
                      const SizedBox(width: 12),
                      const Text('Pausing in '),
                      SleepCountdown(until: at, style: theme.textTheme.titleMedium),
                      const Spacer(),
                      TextButton(
                        onPressed: controller.cancelSleepTimer,
                        child: Text('Cancel timer', style: TextStyle(color: theme.colorScheme.error)),
                      ),
                    ])
                  : Row(children: [
                      DropdownButton<int>(
                        value: sleepMinutes,
                        items: [for (final m in sleepOptions) DropdownMenuItem(value: m, child: Text('$m min'))],
                        onChanged: (v) => setState(() => sleepMinutes = v ?? sleepMinutes),
                      ),
                      const SizedBox(width: 12),
                      FilledButton.tonal(
                        onPressed: () => controller.startSleepTimer(Duration(minutes: sleepMinutes)),
                        child: const Text('Start'),
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: Text('Playback pauses when it runs out.', style: theme.textTheme.bodySmall)),
                    ]),
            ),
            header('Cassette'),
            SegmentedButton<String>(
              segments: [for (final s in CassetteStyle.values) ButtonSegment(value: s.name, label: Text(s.label))],
              selected: {settings.cassetteStyle},
              onSelectionChanged: (v) => setState(() => settings.cassetteStyle = v.single),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Show cover art on the cassette'),
              value: settings.showCoverOnCassette,
              onChanged: (v) => setState(() => settings.showCoverOnCassette = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Show the chapter ticker'),
              value: settings.showChapterTicker,
              onChanged: (v) => setState(() => settings.showChapterTicker = v),
            ),
            header('Library'),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Simple library'),
              subtitle: const Text('A plain list instead of cassettes'),
              value: ref.watch(libraryLookProvider).simple,
              onChanged: ref.read(libraryLookProvider.notifier).setSimple,
            ),
            Text('Cassette color intensity', style: theme.textTheme.bodyMedium),
            Row(children: [
              Text('Darker', style: theme.textTheme.bodySmall),
              Expanded(
                child: Slider(
                  value: ref.watch(libraryLookProvider).intensity,
                  onChanged: ref.read(libraryLookProvider.notifier).setIntensity,
                ),
              ),
              Text('Brighter', style: theme.textTheme.bodySmall),
            ]),
          ],
        ),
      ),
    );
  }
}
