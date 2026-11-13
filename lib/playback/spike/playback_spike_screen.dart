import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../audio_handler.dart';
import 'spike_checks.dart';

/// Run the checks automatically on launch, against the first audio file in
/// the spike folder: `flutter run --dart-define=SPIKE_AUTORUN=true`.
const _autorun = bool.fromEnvironment('SPIKE_AUTORUN');

/// Spike S1 test bench: pick or drop in a long audiobook, play it, and run
/// seek/speed checks. Temporary; replaced by the real player in Phase 3.
class PlaybackSpikeScreen extends StatefulWidget {
  const PlaybackSpikeScreen({super.key, required this.handler});

  final CassetteAudioHandler handler;

  /// Files dropped here are listed on the screen (handy on simulators).
  static Future<Directory> spikeFolder() async {
    final dir = Directory(p.join((await getApplicationSupportDirectory()).path, 'spike'));
    await dir.create(recursive: true);
    return dir;
  }

  @override
  State<PlaybackSpikeScreen> createState() => _PlaybackSpikeScreenState();
}

class _PlaybackSpikeScreenState extends State<PlaybackSpikeScreen> {
  CassetteAudioHandler get handler => widget.handler;

  List<File> _files = [];
  String? _folder;
  String? _loaded;
  String? _error;
  bool _running = false;
  final _results = <CheckResult>[];
  StreamSubscription<String>? _errors;

  @override
  void initState() {
    super.initState();
    _errors = handler.errors.stream.listen((e) => setState(() => _error = e));
    _scan().then((_) async {
      if (_autorun && _files.isNotEmpty) {
        await _load(_files.first);
        await _runChecks();
      }
    });
  }

  @override
  void dispose() {
    _errors?.cancel();
    super.dispose();
  }

  Future<void> _scan() async {
    final dir = await PlaybackSpikeScreen.spikeFolder();
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => const {'.m4b', '.m4a', '.mp3'}.contains(p.extension(f.path).toLowerCase()))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    debugPrint('[spike] folder ${dir.path}: ${files.length} file(s)');
    setState(() {
      _folder = dir.path;
      _files = files;
    });
  }

  Future<void> _pick() async {
    final files = await FilePicker.pickFiles(type: FileType.audio);
    final path = files.isEmpty ? null : files.single.path;
    if (path != null) await _load(File(path));
  }

  Future<void> _load(File file) async {
    setState(() {
      _error = null;
      _results.clear();
    });
    try {
      final watch = Stopwatch()..start();
      final duration = await handler.load(PlayableBook.single(
        id: file.path,
        file: file,
        title: p.basenameWithoutExtension(file.path),
        author: 'Cassette spike',
      ));
      debugPrint('[spike] loaded ${p.basename(file.path)} in ${watch.elapsedMilliseconds}ms, '
          'duration $duration');
      setState(() => _loaded = p.basename(file.path));
    } catch (e) {
      setState(() => _error = 'Could not load: $e');
    }
  }

  Future<void> _runChecks() async {
    setState(() {
      _running = true;
      _results.clear();
    });
    await runPlaybackChecks(handler, onResult: (r) => setState(() => _results.add(r)));
    setState(() => _running = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Playback spike')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(children: [
            FilledButton.icon(
              onPressed: _pick,
              icon: const Icon(Icons.folder_open),
              label: const Text('Open audio file…'),
            ),
            const SizedBox(width: 8),
            OutlinedButton(onPressed: _scan, child: const Text('Rescan folder')),
          ]),
          if (_folder != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: SelectableText('Spike folder: $_folder', style: theme.textTheme.bodySmall),
            ),
          for (final f in _files)
            ListTile(
              dense: true,
              leading: const Icon(Icons.audiotrack),
              title: Text(p.basename(f.path)),
              onTap: () => _load(f),
            ),
          const Divider(height: 32),
          if (_error != null)
            Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
          if (_loaded != null) ...[
            Text(_loaded!, style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            _Transport(handler: handler),
            const SizedBox(height: 16),
            FilledButton.tonal(
              onPressed: _running ? null : _runChecks,
              child: Text(_running ? 'Running checks…' : 'Run seek + speed checks'),
            ),
          ],
          for (final r in _results)
            ListTile(
              dense: true,
              leading: Icon(r.ok ? Icons.check_circle : Icons.error,
                  color: r.ok ? Colors.green : theme.colorScheme.error),
              title: Text(r.name),
              subtitle: Text(r.detail),
            ),
        ],
      ),
    );
  }
}

/// Play/pause, skip, a position slider and speed chips. Listens to the
/// position stream itself so only this widget rebuilds on each tick.
class _Transport extends StatelessWidget {
  const _Transport({required this.handler});

  final CassetteAudioHandler handler;

  static const speeds = [0.75, 1.0, 1.25, 1.5, 2.0, 3.0];

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StreamBuilder<Duration>(
          stream: handler.positionStream,
          builder: (context, snap) {
            final pos = snap.data ?? Duration.zero;
            final total = handler.duration ?? Duration.zero;
            final max = total.inMilliseconds.toDouble();
            return Column(children: [
              Slider(
                value: pos.inMilliseconds.clamp(0, max).toDouble(),
                max: max <= 0 ? 1 : max,
                onChanged: (v) => handler.seek(Duration(milliseconds: v.round())),
              ),
              Text('${_fmt(pos)} / ${_fmt(total)}'),
            ]);
          },
        ),
        StreamBuilder<bool>(
          stream: handler.playingStream,
          builder: (context, snap) {
            final playing = snap.data ?? false;
            return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              IconButton(onPressed: handler.rewind, icon: const Icon(Icons.replay_30), iconSize: 36),
              IconButton.filled(
                onPressed: playing ? handler.pause : handler.play,
                icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                iconSize: 48,
              ),
              IconButton(onPressed: handler.fastForward, icon: const Icon(Icons.forward_30), iconSize: 36),
            ]);
          },
        ),
        StreamBuilder(
          stream: handler.playbackState.map((s) => s.speed).distinct(),
          builder: (context, snap) => Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            children: [
              for (final s in speeds)
                ChoiceChip(
                  label: Text('${s}x'),
                  selected: (snap.data ?? 1.0) == s,
                  onSelected: (_) => handler.setSpeed(s),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

String _fmt(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '$h:$m:$s';
}
