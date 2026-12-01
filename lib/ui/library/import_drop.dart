import 'dart:io';
import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

/// Lets audiobook files and folders be dragged onto the window to add
/// them (desktops only). While something is dragged over, the window
/// says what will happen.
///
/// On macOS a dropped Finder item comes with access for this app run
/// only, so it's held open while [onDrop] works: long enough to read
/// the files, copy them in, or save Cassette's own bookmark to link them
/// in place.
class ImportDropTarget extends StatefulWidget {
  const ImportDropTarget({super.key, required this.onDrop, required this.child, this.enabled});

  /// Gets the dropped paths: files and folders, as dropped.
  final Future<void> Function(List<String> paths) onDrop;
  final Widget child;

  /// Defaults to on for macOS, Windows and Linux.
  final bool? enabled;

  @override
  State<ImportDropTarget> createState() => _ImportDropTargetState();
}

class _ImportDropTargetState extends State<ImportDropTarget> {
  var hovering = false;
  var busy = false;

  bool get _enabled => widget.enabled ?? (Platform.isMacOS || Platform.isWindows || Platform.isLinux);

  Future<void> _done(DropDoneDetails details) async {
    setState(() => hovering = false);
    // One import at a time; a second drop while one runs is ignored.
    if (busy || details.files.isEmpty) return;
    final scoped = <Uint8List>[
      for (final f in details.files)
        if (f.extraAppleBookmark case final b? when b.isNotEmpty) b,
    ];
    busy = true;
    try {
      for (final b in scoped) {
        await DesktopDrop.instance.startAccessingSecurityScopedResource(bookmark: b);
      }
      await widget.onDrop([for (final f in details.files) f.path]);
    } finally {
      for (final b in scoped) {
        await DesktopDrop.instance.stopAccessingSecurityScopedResource(bookmark: b).catchError((Object _) => false);
      }
      busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DropTarget(
      enable: _enabled,
      onDragEntered: (_) => setState(() => hovering = true),
      onDragExited: (_) => setState(() => hovering = false),
      onDragDone: _done,
      child: Stack(
        children: [
          widget.child,
          if (hovering)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  margin: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surface.withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: theme.colorScheme.primary, width: 3),
                  ),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(CupertinoIcons.tray_arrow_down, size: 64, color: theme.colorScheme.primary),
                        const SizedBox(height: 12),
                        Text('Drop to add audiobooks', style: theme.textTheme.headlineSmall),
                        const SizedBox(height: 4),
                        Text('M4B, M4A and MP3 files, or folders of them', style: theme.textTheme.bodyMedium),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
