import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers.dart';
import 'player_screen.dart';

/// The bar at the bottom of the library while a book is loaded: cover,
/// title, a thin progress line, and back / play-pause / forward, as in
/// the Swift app's MiniPlayerBar.
///
/// Only the progress line listens to the position, so ticking time
/// redraws that line and nothing else.
class MiniPlayerBar extends ConsumerWidget {
  const MiniPlayerBar({super.key, this.onTap});

  /// Defaults to opening the player screen.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Hidden beside the docked player (the wide layout) and with nothing loaded.
    if (PlayerDock.isDocked(context)) return const SizedBox.shrink();
    final loaded = ref.watch(nowPlayingProvider).value;
    if (loaded == null) return const SizedBox.shrink();
    // The library's copy, so edits (a new title) show straight away.
    final book = ref.watch(booksProvider).value?.where((b) => b.id == loaded.id).firstOrNull ?? loaded;
    final controller = ref.watch(playbackControllerProvider);
    final handler = ref.watch(audioHandlerProvider);
    final cover = ref.watch(coverFileProvider(book.id));
    final skip = ref.watch(settingsProvider).skipSeconds;
    final theme = Theme.of(context);

    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      elevation: 2,
      child: InkWell(
        onTap: onTap ?? () => openPlayer(context),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox.square(
                  dimension: 40,
                  child: cover == null
                      ? ColoredBox(
                          color: theme.colorScheme.surfaceContainerHighest,
                          child: Icon(Icons.menu_book, size: 18, color: theme.colorScheme.outline),
                        )
                      : Image.file(cover, fit: BoxFit.cover, cacheWidth: 120, errorBuilder: (_, _, _) => const SizedBox()),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(book.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyMedium),
                    const SizedBox(height: 6),
                    const _ProgressLine(),
                  ],
                ),
              ),
              IconButton(tooltip: 'Back $skip seconds', icon: Icon(_backIcon(skip)), onPressed: controller.skipBackward),
              StreamBuilder<bool>(
                stream: handler.playingStream,
                initialData: handler.playing,
                builder: (_, snap) => IconButton(
                  tooltip: snap.data! ? 'Pause' : 'Play',
                  iconSize: 30,
                  icon: Icon(snap.data! ? Icons.pause_rounded : Icons.play_arrow_rounded),
                  onPressed: controller.togglePlay,
                ),
              ),
              IconButton(tooltip: 'Forward $skip seconds', icon: Icon(_forwardIcon(skip)), onPressed: controller.skipForward),
            ],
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

class _ProgressLine extends ConsumerWidget {
  const _ProgressLine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final handler = ref.watch(audioHandlerProvider);
    final theme = Theme.of(context);
    return StreamBuilder<Duration>(
      stream: handler.positionStream,
      initialData: handler.position,
      builder: (_, snap) {
        final total = handler.duration ?? Duration.zero;
        final value = total > Duration.zero ? (snap.data!.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0) : 0.0;
        return ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(
            value: value,
            minHeight: 3,
            backgroundColor: theme.colorScheme.onSurface.withValues(alpha: 0.12),
            color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
          ),
        );
      },
    );
  }
}
