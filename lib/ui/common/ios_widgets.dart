import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart'
    show CupertinoIcons, CupertinoSlidingSegmentedControl;
import 'package:flutter/material.dart';

import '../theme.dart';

/// The pieces of iOS the Swift app gets for free from SwiftUI: inset
/// grouped lists, round bar buttons, large titles, sheets with a title bar.

/// One row of an inset grouped card. Rows paint their own part of the card,
/// so long lists can still be built lazily.
class GroupedRow extends StatelessWidget {
  const GroupedRow({
    super.key,
    required this.child,
    this.first = false,
    this.last = false,
    this.indent = 20,
    this.color,
    this.margin = const EdgeInsets.symmetric(horizontal: 16),
  });
  final Widget child;
  final bool first, last;

  /// Where the line under the row starts.
  final double indent;
  final Color? color;
  final EdgeInsets margin;

  static const radius = Radius.circular(24);

  @override
  Widget build(BuildContext context) {
    final c = CassettePalette.of(context);
    return Padding(
      padding: margin,
      child: ClipRRect(
        borderRadius: BorderRadius.vertical(
          top: first ? radius : Radius.zero,
          bottom: last ? radius : Radius.zero,
        ),
        child: Material(
          color: c.cell,
          child: Ink(
            color: color,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                child,
                if (!last)
                  Padding(
                    padding: EdgeInsets.only(left: indent, right: 20),
                    child: const Divider(),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A section of a grouped list or form: gray header, card of rows, footer.
class GroupedSection extends StatelessWidget {
  const GroupedSection({
    super.key,
    this.header,
    this.footer,
    required this.children,
    this.indent = 20,
    this.margin = const EdgeInsets.symmetric(horizontal: 16),
  });
  final String? header;
  final String? footer;
  final List<Widget> children;
  final double indent;
  final EdgeInsets margin;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Text fields in a form have no box of their own.
    final form = theme.copyWith(
      inputDecorationTheme: theme.inputDecorationTheme.copyWith(
        filled: false,
        border: InputBorder.none,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 20,
          vertical: 10,
        ),
      ),
    );
    return Theme(
      data: form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (header != null) SectionHeader(header!),
          if (header == null) const SizedBox(height: 16),
          for (final (i, child) in children.indexed)
            GroupedRow(
              first: i == 0,
              last: i == children.length - 1,
              indent: indent,
              margin: margin,
              child: child,
            ),
          if (footer != null) SectionFooter(footer!),
        ],
      ),
    );
  }
}

class SectionHeader extends StatelessWidget {
  const SectionHeader(
    this.text, {
    super.key,
    this.padding = const EdgeInsets.fromLTRB(36, 20, 36, 8),
    this.trailing,
  });
  final String text;
  final EdgeInsets padding;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.titleMedium
        ?.copyWith(color: CassettePalette.of(context).secondary);
    return Padding(
      padding: padding,
      child: Row(
        children: [
          Expanded(child: Text(text, style: style)),
          ?trailing,
        ],
      ),
    );
  }
}

class SectionFooter extends StatelessWidget {
  const SectionFooter(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(36, 8, 36, 0),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 13),
    ),
  );
}

/// A round bar button.
class BarButton extends StatelessWidget {
  const BarButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.color,
    this.child,
  });
  final IconData? icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final Color? color;
  final Widget? child;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    padding: EdgeInsets.zero,
    icon: Opacity(
      opacity: onPressed == null ? 0.35 : 1,
      child: BarCircle(icon: icon, color: color, child: child),
    ),
  );
}

/// Several bar buttons sharing one capsule.
class BarCapsule extends StatelessWidget {
  const BarCapsule({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = CassettePalette.of(context);
    return Center(
      child: Container(
        margin: const EdgeInsets.only(right: 12),
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 2),
        decoration: BoxDecoration(
          color: c.glass,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: c.glassBorder),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: children),
      ),
    );
  }
}

/// A button inside a [BarCapsule].
class CapsuleButton extends StatelessWidget {
  const CapsuleButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.color,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final Color? color;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    padding: EdgeInsets.zero,
    constraints: const BoxConstraints.tightFor(width: 44, height: 38),
    style: IconButton.styleFrom(
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    icon: Icon(
      icon,
      size: 21,
      color: color ?? CassettePalette.of(context).label,
    ),
  );
}

/// The text button of a title bar ("Done", "Cancel", "Save"), in a capsule.
class BarTextButton extends StatelessWidget {
  const BarTextButton(
    this.label, {
    super.key,
    required this.onPressed,
    this.alignment = Alignment.center,
  });
  final String label;
  final VoidCallback? onPressed;

  /// Where it sits in the room it's given (the edges, in a [SheetHeader]).
  final Alignment alignment;

  /// Room for it as an `AppBar.leading`.
  static const leadingWidth = 104.0;

  @override
  Widget build(BuildContext context) {
    final c = CassettePalette.of(context);
    return Align(
      alignment: alignment,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: FilledButton(
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            backgroundColor: c.glass,
            foregroundColor: c.label,
            disabledBackgroundColor: c.glass,
            disabledForegroundColor: c.tertiary,
            side: BorderSide(color: c.glassBorder),
            textStyle: Theme.of(context).textTheme.bodyLarge,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            minimumSize: const Size(56, 40),
          ),
          child: Text(label, maxLines: 1, softWrap: false),
        ),
      ),
    );
  }
}

/// A sheet's title bar, as a SwiftUI `NavigationStack` in a sheet has.
class SheetHeader extends StatelessWidget {
  const SheetHeader(this.title, {super.key, this.leading, this.trailing});
  final String title;

  /// Text buttons here take `alignment: Alignment.centerLeft` / `centerRight`.
  final Widget? leading, trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
    child: SizedBox(
      height: 48,
      child: Row(
        children: [
          // Wide enough for "Cancel".
          SizedBox(width: 108, child: leading),
          Expanded(
            child: Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          SizedBox(width: 108, child: trailing),
        ],
      ),
    ),
  );
}

/// A bottom sheet in the elevated colors.
Future<T?> showCassetteSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  bool dragHandle = false,
}) => showModalBottomSheet<T>(
  context: context,
  isScrollControlled: true,
  showDragHandle: dragHandle,
  useSafeArea: true,
  builder: (context) => Theme(
    data: CassetteTheme.sheet(context),
    child: Builder(builder: builder),
  ),
);

/// iOS's segmented control, across the width.
class CassetteSegmented<T extends Object> extends StatelessWidget {
  const CassetteSegmented({
    super.key,
    required this.segments,
    required this.selected,
    required this.onChanged,
  });
  final Map<T, String> segments;
  final T selected;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = CassettePalette.of(context);
    return SizedBox(
      width: double.infinity,
      child: CupertinoSlidingSegmentedControl<T>(
        groupValue: selected,
        backgroundColor: c.fill,
        thumbColor: c.thumb,
        proportionalWidth: false,
        onValueChanged: (v) {
          if (v != null) onChanged(v);
        },
        children: {
          for (final MapEntry(:key, :value) in segments.entries)
            key: Padding(
              padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontSize: 13,
                  fontWeight: key == selected
                      ? FontWeight.w600
                      : FontWeight.w500,
                ),
              ),
            ),
        },
      ),
    );
  }
}

/// A form row with its choice on the right, opening a menu (SwiftUI's
/// `Picker` in a `Form`).
class PickerRow<T> extends StatelessWidget {
  const PickerRow({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
    this.trailing,
  });
  final String label;
  final T value;
  final Map<T, String> options;
  final ValueChanged<T> onChanged;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = CassettePalette.of(context);
    return MenuAnchor(
      menuChildren: [
        for (final MapEntry(key: option, value: name) in options.entries)
          MenuItemButton(
            trailingIcon: option == value
                ? const Icon(CupertinoIcons.checkmark_alt, size: 18)
                : null,
            onPressed: () => onChanged(option),
            child: Text(name),
          ),
      ],
      builder: (context, menu, _) => InkWell(
        onTap: () => menu.isOpen ? menu.close() : menu.open(),
        child: Padding(
          padding: EdgeInsets.fromLTRB(20, 6, trailing == null ? 20 : 12, 6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Row(
              children: [
                Expanded(child: Text(label, style: theme.textTheme.bodyLarge)),
                Text(
                  options[value] ?? '',
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: c.secondary,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  CupertinoIcons.chevron_up_chevron_down,
                  size: 14,
                  color: c.secondary,
                ),
                if (trailing != null) ...[const SizedBox(width: 12), trailing!],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A switch row of a form.
class SwitchRow extends StatelessWidget {
  const SwitchRow({
    super.key,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => SwitchListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 20),
    title: Text(title),
    subtitle: subtitle == null ? null : Text(subtitle!),
    value: value,
    onChanged: onChanged,
  );
}

/// A tappable form row: icon and label (SwiftUI's `Button` with a `Label`).
class ActionRow extends StatelessWidget {
  const ActionRow({
    super.key,
    required this.label,
    this.icon,
    required this.onTap,
    this.destructive = false,
  });
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final c = CassettePalette.of(context);
    final color = onTap == null ? c.tertiary : (destructive ? c.red : c.label);
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 20),
      leading: icon == null ? null : Icon(icon, color: color, size: 22),
      title: Text(label, style: TextStyle(color: color)),
      onTap: onTap,
    );
  }
}

/// What an empty screen shows: a big gray icon and a line or two.
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.caption,
    this.action,
  });
  final Widget icon;
  final String title;
  final String? caption;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = CassettePalette.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconTheme(
              data: IconThemeData(color: c.secondary, size: 60),
              child: icon,
            ),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w400,
                color: c.secondary,
              ),
            ),
            if (caption != null) ...[
              const SizedBox(height: 16),
              Text(
                caption!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (action != null) ...[const SizedBox(height: 16), action!],
          ],
        ),
      ),
    );
  }
}

/// A screen with a large title that gives way to a small centered one as
/// the content scrolls under the bar (SwiftUI's `.navigationTitle`).
class LargeTitlePage extends StatelessWidget {
  const LargeTitlePage({
    super.key,
    required this.title,
    this.largeTitle,
    this.actions = const [],
    required this.body,
    this.grouped = false,
  });
  final String title;

  /// In place of the plain large title (the library's source menu).
  final Widget? largeTitle;
  final List<Widget> actions;
  final Widget body;

  /// On the gray grouped background, behind cards.
  final bool grouped;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = CassettePalette.of(context);
    final background = grouped ? c.grouped : c.page;
    return Scaffold(
      backgroundColor: background,
      body: SafeArea(
        bottom: false,
        child: NestedScrollView(
          headerSliverBuilder: (context, scrolled) => [
            SliverAppBar(
              pinned: true,
              primary: false,
              backgroundColor: background,
              toolbarHeight: 52,
              title: AnimatedOpacity(
                opacity: scrolled ? 1 : 0,
                duration: const Duration(milliseconds: 150),
                child: scrolled ? Text(title) : const SizedBox.shrink(),
              ),
              actions: actions,
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: DefaultTextStyle.merge(
                  style: theme.textTheme.headlineLarge,
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: largeTitle ?? Text(title),
                  ),
                ),
              ),
            ),
          ],
          body: body,
        ),
      ),
    );
  }
}

/// A frosted capsule or rounded box, as iOS's materials.
class Frosted extends StatelessWidget {
  const Frosted({
    super.key,
    required this.child,
    required this.radius,
    this.color,
    this.bordered = true,
  });
  final Widget child;
  final double radius;
  final Color? color;

  /// A thin glass outline (the tab capsules have one; the mini player
  /// doesn't, as in the Swift app).
  final bool bordered;

  @override
  Widget build(BuildContext context) {
    final c = CassettePalette.of(context);
    final shape = BorderRadius.circular(radius);
    return ClipRRect(
      borderRadius: shape,
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: (color ?? c.glass).withValues(alpha: 0.82),
            borderRadius: shape,
            border: bordered ? Border.all(color: c.glassBorder) : null,
          ),
          child: child,
        ),
      ),
    );
  }
}
