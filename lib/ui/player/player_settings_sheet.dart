import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/settings.dart' show AppAppearance;
import '../../providers.dart';
import '../cassette/cassette_view.dart';
import '../common/ios_widgets.dart';
import '../theme.dart';
import 'player_screen.dart' show SleepCountdown;

/// The Swift app's SettingsView: speed, skip length, sleep timer, and how
/// the app looks.
Future<void> showPlayerSettings(BuildContext context) =>
    showCassetteSheet<void>(context, builder: (_) => const _PlayerSettings());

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
    final look = ref.watch(libraryLookProvider);
    final theme = Theme.of(context);
    final c = CassettePalette.of(context);

    return FractionallySizedBox(
      heightFactor: 0.94,
      child: Column(children: [
        SheetHeader('Settings', trailing: BarTextButton('Done', alignment: Alignment.centerRight, onPressed: () => Navigator.pop(context))),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 32),
            children: [
              GroupedSection(header: 'Playback', children: [
                PickerRow<double>(
                  label: 'Playback Speed',
                  value: settings.playbackSpeed,
                  options: {for (final s in speeds) s: speedLabel(s)},
                  onChanged: (s) async {
                    await controller.setSpeed(s);
                    if (mounted) setState(() {});
                  },
                ),
                PickerRow<int>(
                  label: 'Skip Duration',
                  value: settings.skipSeconds,
                  options: {for (final s in skipOptions) s: '${s}s'},
                  onChanged: (v) => setState(() => controller.setSkipSeconds(v)),
                ),
              ]),
              ValueListenableBuilder(
                valueListenable: controller.sleepAt,
                builder: (_, at, _) => GroupedSection(
                  header: 'Sleep Timer',
                  footer: at == null ? 'Playback will automatically pause when the timer expires.' : null,
                  children: at != null
                      ? [
                          ListTile(
                            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                            title: const Text('Time Remaining'),
                            trailing: SleepCountdown(until: at, style: theme.textTheme.bodyLarge),
                          ),
                          ActionRow(label: 'Cancel Timer', destructive: true, onTap: controller.cancelSleepTimer),
                        ]
                      : [
                          PickerRow<int>(
                            label: 'Duration',
                            value: sleepMinutes,
                            options: {for (final m in sleepOptions) m: '$m min'},
                            onChanged: (v) => setState(() => sleepMinutes = v),
                            trailing: OutlinedButton(
                              onPressed: () => controller.startSleepTimer(Duration(minutes: sleepMinutes)),
                              child: const Text('Start'),
                            ),
                          ),
                        ],
                ),
              ),
              GroupedSection(
                header: 'Appearance',
                footer: 'Standard and Bold show a cassette whose tape sags and bounces on play, pause, and skip.',
                children: [
                  SwitchRow(title: 'Simple Library', value: look.simple, onChanged: ref.read(libraryLookProvider.notifier).setSimple),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                    child: CassetteSegmented<String>(
                      segments: {for (final s in CassetteStyle.values) s.name: s.label},
                      selected: settings.cassetteStyle,
                      onChanged: (v) => setState(() => settings.cassetteStyle = v),
                    ),
                  ),
                  SwitchRow(
                    title: 'Show Cover Art on Cassette',
                    value: settings.showCoverOnCassette,
                    onChanged: (v) => setState(() => settings.showCoverOnCassette = v),
                  ),
                  SwitchRow(
                    title: 'Show Chapter Ticker',
                    value: settings.showChapterTicker,
                    onChanged: (v) => setState(() => settings.showChapterTicker = v),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                    child: CassetteSegmented<AppAppearance>(
                      segments: const {AppAppearance.system: 'System', AppAppearance.light: 'Light', AppAppearance.dark: 'Dark'},
                      selected: ref.watch(appearanceProvider),
                      onChanged: ref.read(appearanceProvider.notifier).set,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Cassette Color Intensity', style: theme.textTheme.bodyLarge),
                      Row(children: [
                        Text('Darker', style: theme.textTheme.bodySmall?.copyWith(color: c.secondary)),
                        Expanded(child: Slider(value: look.intensity, onChanged: ref.read(libraryLookProvider.notifier).setIntensity)),
                        Text('Brighter', style: theme.textTheme.bodySmall?.copyWith(color: c.secondary)),
                      ]),
                    ]),
                  ),
                ],
              ),
            ],
          ),
        ),
      ]),
    );
  }
}
