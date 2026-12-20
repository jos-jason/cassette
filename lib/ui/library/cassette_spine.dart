import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models.dart';
import '../../playback/playback_controller.dart';
import '../../providers.dart';
import '../../sources/abs/abs_client.dart';
import '../../sync/sync_providers.dart';
import '../../sources/abs/abs_providers.dart';
import '../cassette/cover_colors.dart';
import '../player/player_screen.dart';
import 'book_tile.dart';
import 'relink_flow.dart';
import '../servers/server_errors.dart';
import 'server_shelf.dart';

/// A book as a cassette box seen side-on, as the Swift app's
/// CassetteSpineView: an outer box with depth lines at the corners, and an
/// inner box (5.5 : 1) with the cover, the title, a divider, the author
/// and a play button, colored from the cover (or the book's own colors),
/// or the book's box art in place of all of that.
///
/// Tap to open the player, the round button to play, long press for the
/// book's menu.
class CassetteSpine extends ConsumerWidget {
  const CassetteSpine({super.key, required this.book, this.collectionId});
  final Book book;

  /// Set inside one of the user's collections, so the menu offers
  /// "Remove from this collection".
  final String? collectionId;

  static const _inset = 12.0;
  static const _line = 1.2;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final lineColor = dark ? Colors.white : Colors.black;
    final textColor = _hex(book.customTextColorHex) ?? lineColor;
    final cover = ref.watch(coverFileProvider(book.id));
    final boxArt = ref.watch(boxArtFileProvider(book.id));
    final fromCover = book.customColorHex == null ? ref.watch(coverColorsProvider(book.id)).value : null;
    final background = _hex(book.customColorHex) ?? fromCover?.background ?? CoverColors.fallback.background;
    final missing = ref.watch(isMissingProvider(book.id));

    final onServer = parseServerBookId(book.id) != null;

    Future<void> open({required bool play}) async {
      if (onServer) return play ? playServerBook(context, ref, book, play: true) : showServerBookSheet(context, book);
      if (missing) return offerRelink(context, ref, book);
      try {
        await ref.read(playbackControllerProvider).open(book, play: play);
        if (!play && context.mounted) await openPlayer(context);
      } on BookUnavailableException {
        if (context.mounted) await offerRelink(context, ref, book);
      } on AbsException catch (e) {
        if (context.mounted) showServerError(context, ref, e, serverId: book.serverId, doing: 'Couldn\'t open "${book.title}"', retry: () => open(play: play));
      }
    }

    final inner = AspectRatio(
      aspectRatio: 5.5,
      child: Stack(fit: StackFit.expand, children: [
        if (boxArt != null)
          Image.file(boxArt, fit: BoxFit.cover, cacheWidth: 1100, errorBuilder: (_, _, _) => ColoredBox(color: background))
        else
          ColoredBox(
            color: background,
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _Cover(file: cover, color: textColor),
              Expanded(child: _Labels(book: book, color: textColor)),
              Container(width: _line, margin: const EdgeInsets.symmetric(vertical: 12), color: textColor.withValues(alpha: 0.6)),
              _Author(author: book.author, color: textColor),
              Center(
                child: Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: _PlayButton(color: textColor, onPressed: () => open(play: true), title: book.title),
                ),
              ),
            ]),
          ),
        if (book.bookNumber.isNotEmpty)
          Positioned(
            top: 2,
            right: 5,
            child: Text(book.bookNumber,
                style: TextStyle(fontSize: 9, fontWeight: FontWeight.w600, fontFamily: 'monospace', color: textColor.withValues(alpha: 0.7))),
          ),
        IgnorePointer(
          child: DecoratedBox(decoration: BoxDecoration(border: Border.all(color: lineColor.withValues(alpha: 0.5), width: _line))),
        ),
      ]),
    );

    return Semantics(
      button: true,
      label: [book.title, if (book.author.isNotEmpty) 'by ${book.author}', if (missing) 'no audio'].join(', '),
      child: GestureDetector(
        onTap: () => open(play: false),
        onLongPress: () => onServer ? showServerBookSheet(context, book) : showBookMenu(context, ref, book, collectionId: collectionId),
        child: Stack(children: [
          CustomPaint(
            foregroundPainter: SpineDepthLines(lineColor),
            child: Container(
              foregroundDecoration: missing ? BoxDecoration(color: (dark ? Colors.black : Colors.white).withValues(alpha: 0.45)) : null,
              padding: const EdgeInsets.all(_inset),
              decoration: BoxDecoration(
                color: dark ? Colors.black : Colors.white,
                border: Border.all(color: lineColor.withValues(alpha: 0.6), width: _line),
              ),
              child: inner,
            ),
          ),
          // Over the dimming: a big see-through cloud with a down arrow.
          if (missing) Positioned.fill(child: Padding(padding: const EdgeInsets.all(_inset), child: NotDownloadedCloud(bookId: book.id))),
          if (book.isFromServer) Positioned(top: _inset + 3, left: _inset + 3, child: _ServerMark(book: book)),
        ]),
      ),
    );
  }

  static Color? _hex(String? hex) => switch (parseHexColor(hex)) { final v? => Color(v), null => null };
}

class _Cover extends StatelessWidget {
  const _Cover({required this.file, required this.color});
  final File? file;
  final Color color;

  @override
  Widget build(BuildContext context) => file == null
      ? SizedBox(width: 50, child: Icon(CupertinoIcons.book_fill, size: 24, color: color.withValues(alpha: 0.5)))
      // The whole cover, top to bottom, at its own shape.
      : Image.file(file!, fit: BoxFit.fitHeight, cacheHeight: 180, errorBuilder: (_, _, _) => const SizedBox(width: 50));
}

/// Title (bold, smaller the longer it is) and subtitle, with the Swift
/// app's sizes.
class _Labels extends StatelessWidget {
  const _Labels({required this.book, required this.color});
  final Book book;
  final Color color;

  double get _titleSize {
    final n = book.title.length;
    if (book.subtitle.isNotEmpty) return n > 50 ? 12 : n > 30 ? 14 : 16;
    return n > 60 ? 15 : n > 40 ? 17 : 20;
  }

  double get _subtitleSize {
    final n = book.subtitle.length;
    return n > 60 ? 8 : n > 40 ? 9 : 10;
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(book.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: _titleSize, fontWeight: FontWeight.bold, height: 1.1, color: color)),
            if (book.subtitle.isNotEmpty)
              Text(book.subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: _subtitleSize, fontWeight: FontWeight.w500, color: color.withValues(alpha: 0.7))),
          ],
        ),
      );
}

/// The author over two lines: first name, then the rest.
class _Author extends StatelessWidget {
  const _Author({required this.author, required this.color});
  final String author;
  final Color color;

  @override
  Widget build(BuildContext context) {
    if (author.isEmpty) return const SizedBox(width: 16);
    final space = author.indexOf(' ');
    final parts = space < 0 ? [author] : [author.substring(0, space), author.substring(space + 1)];
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 96),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final p in parts)
              Text(p,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w500, color: color.withValues(alpha: 0.8))),
          ],
        ),
      ),
    );
  }
}

class _PlayButton extends StatelessWidget {
  const _PlayButton({required this.color, required this.onPressed, required this.title});
  final Color color;
  final VoidCallback onPressed;
  final String title;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: 'Play $title',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.all(6), // a bigger target than the 28 pt circle
            child: Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: color.withValues(alpha: 0.8), width: 1.2)),
              child: Icon(CupertinoIcons.play_fill, size: 12, color: color),
            ),
          ),
        ),
      );
}

/// Short diagonal lines from the corners, up and to the right, that give
/// the box its depth (the Swift app's overlay Path, same points).
class SpineDepthLines extends CustomPainter {
  SpineDepthLines(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const inset = CassetteSpine._inset, len = 8.0;
    final w = size.width, h = size.height;
    final paint = Paint()
      ..color = color.withValues(alpha: 0.35)
      ..strokeWidth = 0.8;
    for (final (x, y) in [(0.0, 0.0), (w, 0.0), (inset, inset), (w - inset, inset), (0.0, h), (w, h), (w - inset, h - inset)]) {
      canvas.drawLine(Offset(x, y), Offset(x + len, y - len), paint);
    }
  }

  @override
  bool shouldRepaint(SpineDepthLines old) => old.color != color;
}

/// Over a cover whose audio is in the cloud but not on this device: a big,
/// see-through cloud with a down arrow, so it reads as "tap to download".
/// Once a download has started it turns into a spinning ring (filling as the
/// download goes) around the arrow, until the audio is here.
class NotDownloadedCloud extends ConsumerWidget {
  const NotDownloadedCloud({super.key, required this.bookId, this.size});
  final String bookId;

  /// Fixed size, or null to fill the space it's given.
  final double? size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final color = (dark ? Colors.white : Colors.black).withValues(alpha: 0.55);
    final files = ref.watch(fileSyncProvider);
    Widget mark(Widget Function(double? size) build) =>
        ExcludeSemantics(child: size == null ? FittedBox(fit: BoxFit.contain, child: Padding(padding: const EdgeInsets.all(6), child: build(64))) : Center(child: build(size)));
    if (files == null) return mark((s) => Icon(Icons.cloud_download_outlined, size: s, color: color));
    return ValueListenableBuilder(
      valueListenable: files.progress,
      builder: (context, downloads, _) {
        final p = downloads[bookId];
        if (p == null || p.failed) return mark((s) => Icon(Icons.cloud_download_outlined, size: s, color: color));
        // total is 0 until the sizes are known: spin without a fraction.
        final fraction = (p.fraction ?? 0) > 0 ? p.fraction : null;
        return mark((s) => SizedBox.square(
              dimension: s,
              child: Stack(alignment: Alignment.center, children: [
                Padding(
                  padding: EdgeInsets.all(s! * 0.05),
                  child: CircularProgressIndicator(value: fraction, strokeWidth: s * 0.06, color: color, backgroundColor: color.withValues(alpha: 0.2)),
                ),
                Icon(Icons.arrow_downward, size: s * 0.45, color: color),
              ]),
            ));
      },
    );
  }
}

/// On a spine whose book is on an Audiobookshelf server: which one.
class _ServerMark extends ConsumerWidget {
  const _ServerMark({required this.book});
  final Book book;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final server = ref.watch(absServersProvider).where((s) => s.id == book.serverId).firstOrNull?.displayName ?? 'Server';
    return ValueListenableBuilder(
      valueListenable: ref.watch(absDownloadsProvider).progress,
      builder: (context, downloads, _) {
        final download = downloadLabel(book, downloads[book.id]);
        final name = download == null ? server : '$server · $download';
        final icon = book.audioStatus == AudioStatus.local && download == 'Downloaded' ? Icons.download_done : Icons.cloud_outlined;
        return _mark(theme, name, icon);
      },
    );
  }

  Widget _mark(ThemeData theme, String name, IconData icon) {
    return DecoratedBox(
      decoration: BoxDecoration(color: theme.colorScheme.secondaryContainer, borderRadius: BorderRadius.circular(4)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 11, color: theme.colorScheme.onSecondaryContainer),
          const SizedBox(width: 3),
          Text(name, style: TextStyle(fontSize: 9, fontWeight: FontWeight.w600, color: theme.colorScheme.onSecondaryContainer)),
        ]),
      ),
    );
  }
}
