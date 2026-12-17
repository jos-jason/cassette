import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import '../ui/bookmarks/bookmark_widgets.dart';
import '../ui/library/import_flow.dart';
import '../ui/player/player_settings_sheet.dart';

/// What the menu bar shows that changes while the app runs.
@immutable
class MenuState {
  const MenuState({this.hasBook = false, this.playing = false, this.speed = 1, this.sleepLength});

  final bool hasBook;
  final bool playing;
  final double speed;

  /// The length the running sleep timer was set to; null when it's off.
  final Duration? sleepLength;

  @override
  bool operator ==(Object other) =>
      other is MenuState && other.hasBook == hasBook && other.playing == playing && other.speed == speed && other.sleepLength == sleepLength;

  @override
  int get hashCode => Object.hash(hasBook, playing, speed, sleepLength);
}

/// What the menu bar's items do.
class MenuActions {
  const MenuActions({
    required this.settings,
    required this.addBooks,
    required this.addFolder,
    required this.importExport,
    required this.togglePlay,
    required this.skipBackward,
    required this.skipForward,
    required this.previousChapter,
    required this.nextChapter,
    required this.setSpeed,
    required this.startSleepTimer,
    required this.cancelSleepTimer,
    required this.addBookmark,
  });

  final VoidCallback settings, addBooks, addFolder, importExport;
  final VoidCallback togglePlay, skipBackward, skipForward, previousChapter, nextChapter, cancelSleepTimer, addBookmark;
  final ValueChanged<double> setSpeed;
  final ValueChanged<Duration> startSleepTimer;
}

/// The Mac's menu bar.
///
/// Its key equivalents fire even while text is being typed, so none of
/// them is a key that typing uses: Space and the arrows stay with
/// [PlaybackShortcuts], which steps aside for text fields.
List<PlatformMenu> buildMacMenu(MenuState state, MenuActions actions) {
  /// Greyed out without a book.
  VoidCallback? needsBook(VoidCallback action) => state.hasBook ? action : null;
  // The system menu has no check mark to set from here, so it's in the label.
  String checked(bool on, String label) => on ? '✓ $label' : label;

  PlatformMenuItem provided(PlatformProvidedMenuItemType type) => PlatformProvidedMenuItem(type: type);

  return [
    // The first menu is the app's own, titled with its name by the system.
    PlatformMenu(label: 'Cassette', menus: [
      PlatformMenuItemGroup(members: [provided(PlatformProvidedMenuItemType.about)]),
      PlatformMenuItemGroup(members: [
        PlatformMenuItem(label: 'Settings…', shortcut: const SingleActivator(LogicalKeyboardKey.comma, meta: true), onSelected: actions.settings),
      ]),
      PlatformMenuItemGroup(members: [provided(PlatformProvidedMenuItemType.servicesSubmenu)]),
      PlatformMenuItemGroup(members: [
        provided(PlatformProvidedMenuItemType.hide),
        provided(PlatformProvidedMenuItemType.hideOtherApplications),
        provided(PlatformProvidedMenuItemType.showAllApplications),
      ]),
      PlatformMenuItemGroup(members: [provided(PlatformProvidedMenuItemType.quit)]),
    ]),
    PlatformMenu(label: 'File', menus: [
      PlatformMenuItem(label: 'Add Books…', shortcut: const SingleActivator(LogicalKeyboardKey.keyO, meta: true), onSelected: actions.addBooks),
      PlatformMenuItem(label: 'Add Folder…', shortcut: const SingleActivator(LogicalKeyboardKey.keyO, meta: true, shift: true), onSelected: actions.addFolder),
      PlatformMenuItem(label: 'Import Export…', onSelected: actions.importExport),
    ]),
    PlatformMenu(label: 'Playback', menus: [
      PlatformMenuItemGroup(members: [
        PlatformMenuItem(
          label: state.playing ? 'Pause' : 'Play',
          shortcut: const SingleActivator(LogicalKeyboardKey.keyP, meta: true, alt: true),
          onSelected: needsBook(actions.togglePlay),
        ),
        PlatformMenuItem(
          label: 'Skip Back',
          shortcut: const SingleActivator(LogicalKeyboardKey.arrowLeft, meta: true, alt: true),
          onSelected: needsBook(actions.skipBackward),
        ),
        PlatformMenuItem(
          label: 'Skip Forward',
          shortcut: const SingleActivator(LogicalKeyboardKey.arrowRight, meta: true, alt: true),
          onSelected: needsBook(actions.skipForward),
        ),
      ]),
      PlatformMenuItemGroup(members: [
        PlatformMenuItem(label: 'Previous Chapter', onSelected: needsBook(actions.previousChapter)),
        PlatformMenuItem(label: 'Next Chapter', onSelected: needsBook(actions.nextChapter)),
      ]),
      PlatformMenuItemGroup(members: [
        PlatformMenu(label: 'Speed', menus: [
          for (final s in speeds) PlatformMenuItem(label: checked(s == state.speed, speedLabel(s)), onSelected: needsBook(() => actions.setSpeed(s))),
        ]),
        PlatformMenu(label: 'Sleep Timer', menus: [
          PlatformMenuItemGroup(members: [
            for (final m in sleepOptions)
              PlatformMenuItem(
                label: checked(state.sleepLength == Duration(minutes: m), '$m Minutes'),
                onSelected: needsBook(() => actions.startSleepTimer(Duration(minutes: m))),
              ),
          ]),
          PlatformMenuItemGroup(members: [
            PlatformMenuItem(label: 'Cancel Timer', onSelected: state.sleepLength == null ? null : actions.cancelSleepTimer),
          ]),
        ]),
      ]),
      PlatformMenuItemGroup(members: [
        PlatformMenuItem(label: 'Add Bookmark…', shortcut: const SingleActivator(LogicalKeyboardKey.keyD, meta: true), onSelected: needsBook(actions.addBookmark)),
      ]),
    ]),
    PlatformMenu(label: 'Window', menus: [
      PlatformMenuItemGroup(members: [
        provided(PlatformProvidedMenuItemType.minimizeWindow),
        provided(PlatformProvidedMenuItemType.zoomWindow),
        provided(PlatformProvidedMenuItemType.toggleFullScreen),
      ]),
      PlatformMenuItemGroup(members: [provided(PlatformProvidedMenuItemType.arrangeWindowsInFront)]),
    ]),
  ];
}

/// Puts [buildMacMenu] in the Mac's menu bar, kept up to date with the
/// player. Sits above the navigator, so it reaches pages and dialogs
/// through [navigatorKey].
class MacMenuBar extends ConsumerStatefulWidget {
  const MacMenuBar({super.key, required this.navigatorKey, required this.child});

  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  @override
  ConsumerState<MacMenuBar> createState() => _MacMenuBarState();
}

class _MacMenuBarState extends ConsumerState<MacMenuBar> {
  late final _controller = ref.read(playbackControllerProvider);
  final _subscriptions = <StreamSubscription<Object?>>[];
  var _state = const MenuState();

  /// A sheet or picker opened from the menu is still up.
  var _open = false;

  @override
  void initState() {
    super.initState();
    _subscriptions
      ..add(_controller.currentBookStream.listen((_) => _update()))
      ..add(_controller.handler.playingStream.listen((_) => _update()))
      // Among other things, a change of speed.
      ..add(_controller.handler.changes.listen((_) => _update()));
    _controller.sleepAt.addListener(_update);
    _state = _now();
  }

  @override
  void dispose() {
    for (final s in _subscriptions) {
      unawaited(s.cancel());
    }
    _controller.sleepAt.removeListener(_update);
    super.dispose();
  }

  MenuState _now() => MenuState(
    hasBook: _controller.currentBook != null,
    playing: _controller.isPlaying,
    speed: _controller.settings.playbackSpeed,
    sleepLength: _controller.sleepLength,
  );

  /// The player changes often; the menu is only rebuilt when it shows
  /// something different.
  void _update() {
    final next = _now();
    if (next != _state && mounted) setState(() => _state = next);
  }

  /// Runs [show] over the app, one at a time: choosing an item again
  /// while its sheet is up does nothing.
  Future<void> _present(Future<void> Function(BuildContext context) show) async {
    final context = widget.navigatorKey.currentState?.overlay?.context;
    if (context == null || _open) return;
    _open = true;
    try {
      await show(context);
    } finally {
      _open = false;
    }
  }

  @override
  Widget build(BuildContext context) => PlatformMenuBar(
    menus: buildMacMenu(
      _state,
      MenuActions(
        settings: () => _present(showPlayerSettings),
        addBooks: () => _present((c) => startImport(c, ref, folder: false)),
        addFolder: () => _present((c) => startImport(c, ref, folder: true)),
        importExport: () => _present((c) => pickExportToImport(c, ref)),
        togglePlay: _controller.togglePlay,
        skipBackward: _controller.skipBackward,
        skipForward: _controller.skipForward,
        previousChapter: _controller.previousChapter,
        nextChapter: _controller.nextChapter,
        setSpeed: (speed) async {
          await _controller.setSpeed(speed);
          _update();
        },
        startSleepTimer: _controller.startSleepTimer,
        cancelSleepTimer: _controller.cancelSleepTimer,
        addBookmark: () => _present(showBookmarkEditor),
      ),
    ),
    child: widget.child,
  );
}
