import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import 'collections/collections_screen.dart';
import 'common/cassette_icons.dart';
import 'common/tab_bar.dart';
import 'library/import_drop.dart';
import 'settings/help_screen.dart';
import 'library/import_flow.dart';
import 'library/library_screen.dart';
import 'player/mini_player_bar.dart';
import 'player/player_screen.dart';
import 'theme.dart';

/// From this window width on (desktops, tablets in landscape) the home
/// screen is laid out side by side: see [HomeScreen].
const wideLayoutMinWidth = 900.0;

/// Width of the player docked on the right in the wide layout: room for
/// the 330 pt cover with a margin.
const dockedPlayerWidth = 400.0;

/// The two tabs, Library and Collections, as in the Swift app.
///
/// Narrow (phones): a tab bar floating at the bottom, with the mini player above
/// it; the player opens full screen.
///
/// Wide (from [wideLayoutMinWidth]): a rail on the left, the tab in the
/// middle (pages such as a collection open there, and each tab keeps its
/// own), and the player docked on the right while a book is loaded, so
/// there's no mini player and nothing to open.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  var tab = 0;
  final _tabNavigators = [GlobalKey<NavigatorState>(), GlobalKey<NavigatorState>()];

  static const _tabs = [LibraryScreen(), CollectionsScreen()];

  // Files may have been deleted, moved or put back while the app was away.
  late final _lifecycle = AppLifecycleListener(onResume: () => ref.invalidate(missingBooksProvider));

  @override
  void initState() {
    super.initState();
    _lifecycle;
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  void _select(int i) {
    // Choosing the tab you're on goes back to its first page.
    if (i == tab) _tabNavigators[i].currentState?.popUntil((r) => r.isFirst);
    setState(() => tab = i);
  }

  @override
  Widget build(BuildContext context) {
    // Said once, when the answer comes in after launch.
    ref.listen(updateProvider, (_, next) {
      final update = next.value;
      if (update == null) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Cassette ${update.version} is available.'),
        action: SnackBarAction(label: 'Details', onPressed: () => openHelp(context)),
      ));
    });
    return _screen(context);
  }

  Widget _screen(BuildContext context) => ImportDropTarget(
    // Files dropped anywhere on the window are added to the library.
    onDrop: (paths) => importPaths(context, ref, paths),
    child: MediaQuery.sizeOf(context).width >= wideLayoutMinWidth ? _wide(context) : _narrow(),
  );

  Widget _narrow() => Scaffold(
    // The lists scroll under the floating bars, fading out, as in the
    // Swift app.
    extendBody: true,
    // Each tab keeps its own scroll position.
    body: IndexedStack(index: tab, children: _tabs),
    bottomNavigationBar: Builder(
      builder: (context) {
        final page = CassettePalette.of(context).page;
        return DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [page.withValues(alpha: 0), page]),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Padding(padding: EdgeInsets.fromLTRB(12, 12, 12, 8), child: MiniPlayerBar()),
                CassetteTabBar(selected: tab, onSelected: (i) => setState(() => tab = i)),
              ],
            ),
          ),
        );
      },
    ),
  );

  Widget _wide(BuildContext context) {
    final loaded = ref.watch(nowPlayingProvider).value != null;
    return Scaffold(
      body: Row(
        children: [
          SafeArea(
            right: false,
            child: NavigationRail(
              selectedIndex: tab,
              onDestinationSelected: _select,
              labelType: NavigationRailLabelType.all,
              destinations: const [
                NavigationRailDestination(icon: BooksIcon(), label: Text('Library')),
                NavigationRailDestination(icon: Icon(CupertinoIcons.folder), selectedIcon: Icon(CupertinoIcons.folder_fill), label: Text('Collections')),
              ],
            ),
          ),
          const VerticalDivider(width: 1),
          Expanded(
            child: PlayerDock(
              child: IndexedStack(
                index: tab,
                children: [
                  for (var i = 0; i < _tabs.length; i++)
                    Navigator(
                      key: _tabNavigators[i],
                      onGenerateRoute: (_) => MaterialPageRoute<void>(builder: (_) => _tabs[i]),
                    ),
                ],
              ),
            ),
          ),
          if (loaded) ...[const VerticalDivider(width: 1), const SizedBox(width: dockedPlayerWidth, child: PlayerScreen(docked: true))],
        ],
      ),
    );
  }
}
