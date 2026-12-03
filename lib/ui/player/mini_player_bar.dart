import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers.dart';
import '../common/ios_widgets.dart';
import '../library/book_tile.dart' show BookCover;
import '../theme.dart';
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

    final c = CassettePalette.of(context);
    Widget transport(String tooltip, IconData icon, double size, VoidCallback onPressed, {double alpha = 0.8}) => IconButton(
          tooltip: tooltip,
          onPressed: onPressed,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 36, height: 44),
          icon: Icon(icon, size: size, color: c.label.withValues(alpha: alpha)),
        );

    return Frosted(
      radius: 16,
      color: c.cell,
      bordered: false,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap ?? () => openPlayer(context),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 4, 8),
            child: Row(
              children: [
                BookCover(file: cover, size: 40, radius: 8),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(book.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyMedium),
                      const SizedBox(height: 4),
                      const _ProgressLine(),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                transport('Back $skip seconds', CupertinoIcons.backward_end_fill, 20, controller.skipBackward),
                StreamBuilder<bool>(
                  stream: handler.playingStream,
                  initialData: handler.playing,
                  builder: (_, snap) => transport(snap.data! ? 'Pause' : 'Play', snap.data! ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill, 22,
                      controller.togglePlay,
                      alpha: 1),
                ),
                transport('Forward $skip seconds', CupertinoIcons.forward_end_fill, 20, controller.skipForward),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ProgressLine extends ConsumerWidget {
  const _ProgressLine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final handler = ref.watch(audioHandlerProvider);
    final c = CassettePalette.of(context);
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
            backgroundColor: c.secondary.withValues(alpha: 0.2),
            color: c.label.withValues(alpha: 0.6),
          ),
        );
      },
    );
  }
}
