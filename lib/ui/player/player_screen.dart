import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models.dart';
import '../../playback/book_chapters.dart';
import '../../providers.dart';
import '../bookmarks/bookmark_widgets.dart';
import '../cassette/cassette_view.dart';
import 'chapters_sheet.dart';
import 'player_settings_sheet.dart';
import 'time_format.dart';

/// Opens the player for the book that's loaded, full screen, unless it's
/// already docked beside [context] (the wide layout).
Future<void> openPlayer(BuildContext context) async {
  if (PlayerDock.isDocked(context)) return;
  await Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(builder: (_) => const PlayerScreen()));
}

/// Wraps the part of the wide layout beside the docked player. Below it
/// the mini player hides and [openPlayer] does nothing, because the
/// player is already on screen.
class PlayerDock extends InheritedWidget {
  const PlayerDock({super.key, required super.child});

  static bool isDocked(BuildContext context) => context.getInheritedWidgetOfExactType<PlayerDock>() != null;

  @override
  bool updateShouldNotify(PlayerDock oldWidget) => false;
}

/// The Now Playing screen, laid out like the Swift app's PlayerView: the
/// title, the cassette (tap it for the cover), back / play / forward, the
/// chapters button, and the current chapter at the bottom. A seek bar is
/// new here; the Swift app has none.
///
/// Fast-changing values (position, playing) are read by small widgets
/// that listen to them directly, so the screen itself rebuilds only when
/// the book or a setting changes.
class PlayerScreen extends ConsumerStatefulWidget {
  const PlayerScreen({super.key, this.docked = false});

  /// Shown beside the library in the wide layout, rather than as its own
  /// page, so there's nothing to close.
  final bool docked;

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen> {
  var bounces = 0;
  var showArt = false;

  void _bounce() => setState(() => bounces++);

  @override
  Widget build(BuildContext context) {
    final loaded = ref.watch(nowPlayingProvider).value;
    final books = ref.watch(booksProvider).value ?? const <Book>[];
    final book = books.where((b) => b.id == loaded?.id).firstOrNull ?? loaded;
    final controller = ref.watch(playbackControllerProvider);
    final handler = ref.watch(audioHandlerProvider);
    final settings = ref.watch(settingsProvider);
    final theme = Theme.of(context);

    if (book == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('Nothing is playing.')),
      );
    }
    final cover = ref.watch(coverFileProvider(book.id));
    final skip = settings.skipSeconds;
    final style = CassetteStyle.values.firstWhere((s) => s.name == settings.cassetteStyle, orElse: () => CassetteStyle.classic);
    // As in the Swift app, the Bold cassette takes the middle of the cover.
    final tint = style == CassetteStyle.bold ? ref.watch(coverCenterColorProvider(book.id)).value : null;
    final blurred = style == CassetteStyle.classic && settings.showCoverOnCassette && cover != null
        ? ref.watch(blurredCoverProvider((book.id, const Size(310, 170)))).value
        : null;

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leading: widget.docked ? null : IconButton(icon: const Icon(Icons.keyboard_arrow_down), tooltip: 'Close', onPressed: () => Navigator.pop(context)),
        actions: [
          IconButton(
            tooltip: 'Player settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () async {
              await showPlayerSettings(context);
              if (mounted) setState(() {}); // style, ticker, skip may have changed
            },
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: box.maxHeight),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  // A newer place from listening elsewhere (another device,
                  // or a server book's server).
                  ValueListenableBuilder<Duration?>(
                    valueListenable: controller.newerPlace,
                    builder: (context, place, _) => place == null
                        ? const SizedBox.shrink()
                        : Card(
                            margin: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                            child: ListTile(
                              leading: const Icon(Icons.cloud_sync_outlined),
                              title: Text('Jump to ${formatClock(place)}?'),
                              subtitle: Text(switch (controller.newerPlaceFrom) {
                                final name? => 'From your $name',
                                null => 'Where you got to on another device',
                              }),
                              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                                TextButton(onPressed: controller.stayHere, child: const Text('Stay')),
                                FilledButton(onPressed: controller.jumpToNewerPlace, child: const Text('Jump')),
                              ]),
                            ),
                          ),
                  ),
                  const Padding(padding: EdgeInsets.only(top: 4), child: BookmarkTimeline()),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 40),
                    child: Text(
                      book.title.toUpperCase(),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelLarge?.copyWith(letterSpacing: 3, color: theme.colorScheme.onSurface.withValues(alpha: 0.7)),
                    ),
                  ),
                  const SizedBox(height: 24),
                  GestureDetector(
                    onTap: cover == null ? null : () => setState(() => showArt = !showArt),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
                      child: FittedBox(
                        child: showArt && cover != null
                            ? _CoverArt(file: cover, blurred: ref.watch(blurredCoverProvider((book.id, const Size(330, 330)))).value)
                            : StreamBuilder<bool>(
                                stream: handler.playingStream,
                                initialData: handler.playing,
                                builder: (_, playing) => CassetteView(
                                  isPlaying: playing.data!,
                                  speed: settings.playbackSpeed,
                                  style: style,
                                  cover: settings.showCoverOnCassette && cover != null ? FileImage(cover) : null,
                                  blurredCover: blurred,
                                  tint: tint,
                                  bounceTrigger: bounces,
                                  reelFps: 30, // see the S5 notes in the plan
                                ),
                              ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Padding(padding: EdgeInsets.symmetric(horizontal: 24), child: _SeekBar()),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        tooltip: 'Previous chapter',
                        icon: const Icon(Icons.skip_previous_rounded),
                        onPressed: () {
                          controller.previousChapter();
                          _bounce();
                        },
                      ),
                      const SizedBox(width: 12),
                      IconButton(
                        tooltip: 'Back $skip seconds',
                        iconSize: 32,
                        icon: Icon(_backIcon(skip)),
                        onPressed: () {
                          controller.skipBackward();
                          _bounce();
                        },
                      ),
                      const SizedBox(width: 20),
                      StreamBuilder<bool>(
                        stream: handler.playingStream,
                        initialData: handler.playing,
                        builder: (_, snap) => IconButton.filledTonal(
                          tooltip: snap.data! ? 'Pause' : 'Play',
                          iconSize: 36,
                          padding: const EdgeInsets.all(14),
                          icon: Icon(snap.data! ? Icons.pause_rounded : Icons.play_arrow_rounded),
                          onPressed: controller.togglePlay, // the cassette bounces by itself
                        ),
                      ),
                      const SizedBox(width: 20),
                      IconButton(
                        tooltip: 'Forward $skip seconds',
                        iconSize: 32,
                        icon: Icon(_forwardIcon(skip)),
                        onPressed: () {
                          controller.skipForward();
                          _bounce();
                        },
                      ),
                      const SizedBox(width: 12),
                      IconButton(
                        tooltip: 'Next chapter',
                        icon: const Icon(Icons.skip_next_rounded),
                        onPressed: () {
                          controller.nextChapter();
                          _bounce();
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const _SleepIndicator(),
                      IconButton(tooltip: 'Add bookmark', icon: const Icon(Icons.bookmark_add_outlined), onPressed: () => showBookmarkEditor(context)),
                      const SizedBox(width: 28),
                      IconButton(tooltip: 'Bookmarks & chapters', icon: const Icon(Icons.format_list_bulleted), onPressed: () => showChapters(context)),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (settings.showChapterTicker)
                    const Padding(padding: EdgeInsets.fromLTRB(32, 0, 32, 28), child: _ChapterTicker())
                  else
                    const SizedBox(height: 48),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  static IconData _backIcon(int s) => switch (s) {
    5 => Icons.replay_5,
    10 => Icons.replay_10,
    30 => Icons.replay_30,
    _ => Icons.replay,
  };
  static IconData _forwardIcon(int s) => switch (s) {
    5 => Icons.forward_5,
    10 => Icons.forward_10,
    30 => Icons.forward_30,
    _ => Icons.forward,
  };
}

/// The cover in place of the cassette (tap the cassette), as in the
/// Swift app's art-only view.
/// As the Swift app's art view: the cover blurred to fill the square
/// behind the whole cover, fitted, with a frame.
class _CoverArt extends StatelessWidget {
  const _CoverArt({required this.file, this.blurred});
  final File file;
  final ui.Image? blurred;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 330,
    child: Stack(
      fit: StackFit.expand,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(28),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (blurred != null) RawImage(image: blurred, fit: BoxFit.cover),
              Image.file(file, fit: BoxFit.contain),
            ],
          ),
        ),
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(28),
              border: Border.all(color: Theme.of(context).brightness == Brightness.dark ? Colors.white : Colors.black, width: 4),
            ),
          ),
        ),
      ],
    ),
  );
}

/// Position, a draggable bar, and time left. Only this widget listens to
/// the position.
class _SeekBar extends ConsumerStatefulWidget {
  const _SeekBar();

  @override
  ConsumerState<_SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends ConsumerState<_SeekBar> {
  double? dragging;

  @override
  Widget build(BuildContext context) {
    final handler = ref.watch(audioHandlerProvider);
    final theme = Theme.of(context);
    return StreamBuilder<Duration>(
      stream: handler.positionStream,
      initialData: handler.position,
      builder: (_, snap) {
        final total = handler.duration ?? Duration.zero;
        final ms = total.inMilliseconds;
        final pos = dragging != null ? Duration(milliseconds: dragging!.round()) : snap.data!;
        final style = theme.textTheme.bodySmall?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
        return Column(
          children: [
            SliderTheme(
              data: SliderTheme.of(context).copyWith(trackHeight: 3, thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6)),
              child: Slider(
                value: ms == 0 ? 0 : pos.inMilliseconds.clamp(0, ms).toDouble(),
                max: ms == 0 ? 1 : ms.toDouble(),
                onChanged: ms == 0 ? null : (v) => setState(() => dragging = v),
                onChangeEnd: (v) async {
                  await ref.read(playbackControllerProvider).seek(Duration(milliseconds: v.round()));
                  if (mounted) setState(() => dragging = null);
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(formatClock(pos), style: style),
                  Text('-${formatClock(total - pos)}', style: style),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The chapter playing and where it started, like the Swift app's ticker.
/// It scrolls only when the title is too long to fit, and only while
/// playing, so a paused player draws nothing.
class _ChapterTicker extends ConsumerWidget {
  const _ChapterTicker();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(playbackControllerProvider);
    final handler = ref.watch(audioHandlerProvider);
    final theme = Theme.of(context);
    final style = theme.textTheme.labelLarge?.copyWith(letterSpacing: 3, color: theme.colorScheme.onSurface.withValues(alpha: 0.35));
    return SizedBox(
      height: 20,
      child: ValueListenableBuilder(
        valueListenable: controller.chapters,
        builder: (_, chapters, _) => chapters.isEmpty
            ? const SizedBox()
            : StreamBuilder<int?>(
                // Only rebuild when the chapter changes, not every tick.
                stream: handler.positionStream.map((p) => chapterIndexAt(chapters, p)).distinct(),
                initialData: chapterIndexAt(chapters, handler.position),
                builder: (_, snap) {
                  final i = snap.data;
                  if (i == null) return const SizedBox();
                  final c = chapters[i];
                  return StreamBuilder<bool>(
                    stream: handler.playingStream,
                    initialData: handler.playing,
                    builder: (_, playing) => Marquee(text: '${c.title.toUpperCase()}  ·  ${formatClock(c.start)}', style: style, running: playing.data!),
                  );
                },
              ),
      ),
    );
  }
}

/// A sleep timer badge (time left; tap to change), shown while one is set.
class _SleepIndicator extends ConsumerWidget {
  const _SleepIndicator();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(playbackControllerProvider);
    return ValueListenableBuilder(
      valueListenable: controller.sleepAt,
      builder: (_, at, _) => at == null
          ? const SizedBox()
          : Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ActionChip(
                avatar: const Icon(Icons.bedtime_outlined, size: 18),
                label: SleepCountdown(until: at),
                onPressed: () => showPlayerSettings(context),
              ),
            ),
    );
  }
}

/// "12:34" until [until], ticking once a second while shown.
class SleepCountdown extends StatelessWidget {
  const SleepCountdown({super.key, required this.until, this.style});
  final DateTime until;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => StreamBuilder<int>(
    stream: Stream.periodic(const Duration(seconds: 1), (i) => i),
    builder: (_, _) {
      final left = until.difference(DateTime.now());
      return Text(
        formatClock(left.isNegative ? Duration.zero : left),
        style: (style ?? const TextStyle()).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
      );
    },
  );
}

/// Text that scrolls sideways when it doesn't fit and [running] is true;
/// otherwise it sits still (clipped). Scrolls at about 35 px/s, as the
/// Swift app's MarqueeText.
class Marquee extends StatefulWidget {
  const Marquee({super.key, required this.text, this.style, this.running = true});
  final String text;
  final TextStyle? style;
  final bool running;

  @override
  State<Marquee> createState() => _MarqueeState();
}

class _MarqueeState extends State<Marquee> with SingleTickerProviderStateMixin {
  late final AnimationController _scroll = AnimationController(vsync: this);
  double _overflow = 0;
  double _width = 0;
  static const _gap = 48.0;
  static const _speed = 35.0;

  @override
  void didUpdateWidget(Marquee old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text) _scroll.value = 0;
    _sync();
  }

  void _sync() {
    if (widget.running && _overflow > 0) {
      // One loop moves the text along by its own width plus the gap.
      final distance = _width + _gap;
      if (!_scroll.isAnimating) {
        _scroll.repeat(period: Duration(milliseconds: (distance / _speed * 1000).round()));
      }
    } else {
      _scroll.stop();
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final painter = TextPainter(
        text: TextSpan(text: widget.text, style: widget.style ?? DefaultTextStyle.of(context).style),
        textDirection: Directionality.of(context),
        maxLines: 1,
      )..layout();
      final width = painter.width;
      _width = width;
      final overflow = width - box.maxWidth;
      if ((overflow > 0 ? overflow : 0) != _overflow) {
        _overflow = overflow > 0 ? overflow : 0;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _sync();
        });
      }
      final text = Text(widget.text, style: widget.style, maxLines: 1, softWrap: false);
      if (_overflow == 0) return Center(child: text);
      return ClipRect(
        child: RepaintBoundary(
          child: AnimatedBuilder(
            animation: _scroll,
            builder: (_, child) => Transform.translate(offset: Offset(-(width + _gap) * _scroll.value, 0), child: child),
            child: OverflowBox(
              alignment: Alignment.centerLeft,
              maxWidth: double.infinity,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  text,
                  const SizedBox(width: _gap),
                  text,
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
