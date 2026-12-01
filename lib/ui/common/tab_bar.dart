import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../theme.dart';
import 'cassette_icons.dart';
import 'ios_widgets.dart';

/// The Swift app's tab bar: two floating capsules, the chosen one in black
/// or white and the other gray.
class CassetteTabBar extends StatelessWidget {
  const CassetteTabBar({super.key, required this.selected, required this.onSelected});
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(40, 0, 40, 4),
        child: Row(children: [
          Expanded(child: _tab(context, 0, 'Library', (color) => BooksIcon(size: 22, color: color))),
          const SizedBox(width: 12),
          Expanded(child: _tab(context, 1, 'Collections', (color) => Icon(CupertinoIcons.folder, size: 22, color: color))),
        ]),
      );

  Widget _tab(BuildContext context, int i, String label, Widget Function(Color) icon) {
    final c = CassettePalette.of(context);
    final on = i == selected;
    final color = on ? c.label : c.secondary;
    return Semantics(
      button: true,
      selected: on,
      child: Frosted(
        radius: 28,
        // The chosen capsule is a touch brighter, as the pressed glass is.
        color: on ? Color.alphaBlend(c.fill, c.glass) : null,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => onSelected(i),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                icon(color),
                const SizedBox(height: 4),
                Text(label, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
