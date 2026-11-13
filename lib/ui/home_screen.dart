import 'package:flutter/material.dart';

import 'collections/collections_screen.dart';
import 'library/library_screen.dart';
import 'player/mini_player_bar.dart';

/// The two tabs, Library and Collections, as in the Swift app, with the
/// mini player sitting above the tab bar on both.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  var tab = 0;

  @override
  Widget build(BuildContext context) => Scaffold(
        // Each tab keeps its own scroll position.
        body: IndexedStack(index: tab, children: const [LibraryScreen(), CollectionsScreen()]),
        bottomNavigationBar: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(padding: EdgeInsets.fromLTRB(12, 0, 12, 8), child: MiniPlayerBar()),
            NavigationBar(
              selectedIndex: tab,
              onDestinationSelected: (i) => setState(() => tab = i),
              height: 64,
              destinations: const [
                NavigationDestination(icon: Icon(Icons.library_books_outlined), selectedIcon: Icon(Icons.library_books), label: 'Library'),
                NavigationDestination(icon: Icon(Icons.folder_outlined), selectedIcon: Icon(Icons.folder), label: 'Collections'),
              ],
            ),
          ],
        ),
      );
}
