import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// The Swift app's look: black and white, taken from the iOS system colors
/// it uses. There is no accent color (its asset catalog sets none, and the
/// views use `.primary`), so "primary" here is black in light mode and
/// white in dark. The only other colors are iOS's own: green switches, red
/// for destructive actions, the bookmark colors, and whatever comes out of
/// a book's cover.
class CassettePalette extends ThemeExtension<CassettePalette> {
  const CassettePalette({
    required this.page,
    required this.grouped,
    required this.cell,
    required this.label,
    required this.secondary,
    required this.tertiary,
    required this.separator,
    required this.fill,
    required this.thumb,
    required this.glass,
    required this.glassBorder,
    required this.green,
    required this.red,
  });

  /// iOS `systemBackground`.
  final Color page;

  /// `systemGroupedBackground`: behind grouped lists and forms.
  final Color grouped;

  /// A grouped list's card.
  final Color cell;

  /// `label`, `secondaryLabel`, `tertiaryLabel`.
  final Color label, secondary, tertiary;

  final Color separator;

  /// Gray fill of bordered buttons, switch tracks and segmented controls.
  final Color fill;

  /// The raised segment of a segmented control.
  final Color thumb;

  /// Bar buttons, the tab bar and the mini player (iOS's materials).
  final Color glass, glassBorder;

  final Color green, red;

  static const light = CassettePalette(
    page: Color(0xFFFFFFFF),
    grouped: Color(0xFFF2F2F7),
    cell: Color(0xFFFFFFFF),
    label: Color(0xFF000000),
    secondary: Color(0xFF8A8A8E),
    tertiary: Color(0xFFC4C4C6),
    separator: Color(0xFFC6C6C8),
    fill: Color(0x1F767680),
    thumb: Color(0xFFFFFFFF),
    glass: Color(0xFFF7F7F9),
    glassBorder: Color(0x14000000),
    green: Color(0xFF34C759),
    red: Color(0xFFFF3B30),
  );

  static const dark = CassettePalette(
    page: Color(0xFF000000),
    grouped: Color(0xFF000000),
    cell: Color(0xFF1C1C1E),
    label: Color(0xFFFFFFFF),
    secondary: Color(0xFF98989F),
    tertiary: Color(0xFF5A5A5F),
    separator: Color(0xFF38383A),
    fill: Color(0x3D767680),
    thumb: Color(0xFF636366),
    glass: Color(0xFF1C1C1E),
    glassBorder: Color(0x24FFFFFF),
    green: Color(0xFF30D158),
    red: Color(0xFFFF453A),
  );

  /// Dark sheets sit a step above the page (iOS's "elevated" colors).
  static const darkSheet = CassettePalette(
    page: Color(0xFF1C1C1E),
    grouped: Color(0xFF1C1C1E),
    cell: Color(0xFF2C2C2E),
    label: Color(0xFFFFFFFF),
    secondary: Color(0xFF98989F),
    tertiary: Color(0xFF5A5A5F),
    separator: Color(0xFF444446),
    fill: Color(0x52767680),
    thumb: Color(0xFF6C6C70),
    glass: Color(0xFF2C2C2E),
    glassBorder: Color(0x24FFFFFF),
    green: Color(0xFF30D158),
    red: Color(0xFFFF453A),
  );

  static const lightSheet = CassettePalette(
    page: Color(0xFFF2F2F7),
    grouped: Color(0xFFF2F2F7),
    cell: Color(0xFFFFFFFF),
    label: Color(0xFF000000),
    secondary: Color(0xFF8A8A8E),
    tertiary: Color(0xFFC4C4C6),
    separator: Color(0xFFC6C6C8),
    fill: Color(0x1F767680),
    thumb: Color(0xFFFFFFFF),
    glass: Color(0xFFFFFFFF),
    glassBorder: Color(0x14000000),
    green: Color(0xFF34C759),
    red: Color(0xFFFF3B30),
  );

  /// Falls back to the plain palette under a theme that isn't ours (tests).
  static CassettePalette of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<CassettePalette>() ?? (theme.brightness == Brightness.dark ? dark : light);
  }

  @override
  CassettePalette copyWith() => this;

  @override
  CassettePalette lerp(CassettePalette? other, double t) {
    if (other == null) return this;
    Color mix(Color a, Color b) => Color.lerp(a, b, t)!;
    return CassettePalette(
      page: mix(page, other.page),
      grouped: mix(grouped, other.grouped),
      cell: mix(cell, other.cell),
      label: mix(label, other.label),
      secondary: mix(secondary, other.secondary),
      tertiary: mix(tertiary, other.tertiary),
      separator: mix(separator, other.separator),
      fill: mix(fill, other.fill),
      thumb: mix(thumb, other.thumb),
      glass: mix(glass, other.glass),
      glassBorder: mix(glassBorder, other.glassBorder),
      green: mix(green, other.green),
      red: mix(red, other.red),
    );
  }
}

abstract final class CassetteTheme {
  static ThemeData light() => _build(Brightness.light, CassettePalette.light);

  static ThemeData dark() => _build(Brightness.dark, CassettePalette.dark);

  /// The theme inside a sheet or dialog: the elevated colors.
  static ThemeData sheet(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    return _build(brightness, brightness == Brightness.dark ? CassettePalette.darkSheet : CassettePalette.lightSheet);
  }

  static ThemeData _build(Brightness brightness, CassettePalette c) {
    final dark = brightness == Brightness.dark;
    final ink = c.label;
    final paper = dark ? Colors.black : Colors.white;
    // Opaque versions of the fill, for Material parts that stack.
    final solidFill = Color.alphaBlend(c.fill, c.cell);

    final scheme = ColorScheme(
      brightness: brightness,
      primary: ink,
      onPrimary: paper,
      primaryContainer: solidFill,
      onPrimaryContainer: ink,
      secondary: ink,
      onSecondary: paper,
      secondaryContainer: solidFill,
      onSecondaryContainer: ink,
      tertiary: ink,
      onTertiary: paper,
      tertiaryContainer: solidFill,
      onTertiaryContainer: ink,
      error: c.red,
      onError: Colors.white,
      errorContainer: c.red,
      onErrorContainer: Colors.white,
      surface: c.page,
      onSurface: ink,
      surfaceDim: c.grouped,
      surfaceBright: c.cell,
      surfaceContainerLowest: c.page,
      surfaceContainerLow: c.cell,
      surfaceContainer: c.cell,
      surfaceContainerHigh: c.cell,
      surfaceContainerHighest: solidFill,
      onSurfaceVariant: c.secondary,
      outline: c.secondary,
      outlineVariant: c.separator,
      inverseSurface: dark ? const Color(0xFF2C2C2E) : const Color(0xFF1C1C1E),
      onInverseSurface: Colors.white,
      inversePrimary: Colors.white,
      surfaceTint: Colors.transparent,
      shadow: Colors.black,
      scrim: Colors.black,
    );

    // iOS text styles, so sizes match the Swift views: title2, title3,
    // headline, footnote, body, subheadline, caption, caption2.
    TextStyle text(double size, [FontWeight weight = FontWeight.w400, double spacing = 0]) =>
        TextStyle(fontSize: size, fontWeight: weight, letterSpacing: spacing, height: 1.3, color: ink);
    final textTheme = TextTheme(
      headlineLarge: text(34, FontWeight.w700),
      headlineMedium: text(28, FontWeight.w700),
      headlineSmall: text(22, FontWeight.w700),
      titleLarge: text(20, FontWeight.w600),
      titleMedium: text(17, FontWeight.w600, -0.4),
      titleSmall: text(15, FontWeight.w600, -0.2),
      bodyLarge: text(17, FontWeight.w400, -0.4),
      bodyMedium: text(15, FontWeight.w400, -0.2),
      bodySmall: text(12).copyWith(color: c.secondary),
      labelLarge: text(15, FontWeight.w500),
      labelMedium: text(12, FontWeight.w500),
      labelSmall: text(11, FontWeight.w500),
    );

    const stadium = StadiumBorder();
    ButtonStyle button(Color? bg, Color fg) => ButtonStyle(
      shape: const WidgetStatePropertyAll(stadium),
      backgroundColor: WidgetStateProperty.resolveWith((s) => bg == null ? null : (s.contains(WidgetState.disabled) ? c.fill : bg)),
      foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.disabled) ? c.tertiary : fg),
      iconColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.disabled) ? c.tertiary : fg),
      textStyle: WidgetStatePropertyAll(textTheme.labelLarge),
      elevation: const WidgetStatePropertyAll(0),
    );

    final menuStyle = MenuStyle(
      backgroundColor: WidgetStatePropertyAll(dark ? const Color(0xFF252527) : Colors.white),
      surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
      shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(22), side: BorderSide(color: c.glassBorder))),
      elevation: const WidgetStatePropertyAll(8),
      padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(vertical: 6)),
    );

    final overlay = (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark).copyWith(statusBarColor: Colors.transparent);

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      extensions: [c],
      textTheme: textTheme,
      scaffoldBackgroundColor: c.page,
      canvasColor: c.page,
      // iOS highlights a pressed row with gray; it has no ripples.
      splashFactory: NoSplash.splashFactory,
      highlightColor: c.fill,
      splashColor: Colors.transparent,
      hoverColor: c.fill.withValues(alpha: 0.12),
      focusColor: c.fill,
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: ink,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        titleTextStyle: textTheme.titleMedium,
        systemOverlayStyle: overlay,
      ),
      // The round back and close buttons of iOS bars.
      actionIconTheme: ActionIconThemeData(
        backButtonIconBuilder: (_) => const BarCircle(icon: CupertinoIcons.chevron_back),
        closeButtonIconBuilder: (_) => const BarCircle(icon: CupertinoIcons.xmark),
      ),
      iconTheme: IconThemeData(color: ink),
      iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(highlightColor: c.fill)),
      // FilledButton is the black or white one; OutlinedButton is iOS's gray
      // bordered button (FilledButton.tonal would take the filled colors).
      filledButtonTheme: FilledButtonThemeData(style: button(ink, paper)),
      outlinedButtonTheme: OutlinedButtonThemeData(style: button(c.fill, ink).copyWith(side: const WidgetStatePropertyAll(BorderSide.none))),
      textButtonTheme: TextButtonThemeData(style: button(null, ink)),
      dividerTheme: DividerThemeData(color: c.separator, thickness: 0.5, space: 0.5),
      listTileTheme: ListTileThemeData(
        iconColor: ink,
        textColor: ink,
        titleTextStyle: textTheme.bodyLarge,
        subtitleTextStyle: textTheme.bodyMedium?.copyWith(fontSize: 13, color: c.secondary),
        selectedColor: ink,
        selectedTileColor: c.fill,
        minVerticalPadding: 10,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: const WidgetStatePropertyAll(Colors.white),
        // An invisible icon keeps the thumb the same size on and off, as iOS.
        thumbIcon: const WidgetStatePropertyAll(Icon(Icons.circle, color: Colors.transparent)),
        trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? c.green : solidFill),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
        overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: ink,
        inactiveTrackColor: solidFill,
        thumbColor: Colors.white,
        overlayColor: c.fill,
        trackHeight: 4,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10, elevation: 3),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: ink, linearTrackColor: solidFill, circularTrackColor: Colors.transparent),
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: c.fill,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
        labelStyle: textTheme.bodyLarge?.copyWith(color: c.secondary),
        floatingLabelStyle: textTheme.bodyMedium?.copyWith(color: c.secondary),
        hintStyle: textTheme.bodyLarge?.copyWith(color: c.tertiary),
        helperStyle: textTheme.bodySmall,
        helperMaxLines: 3,
        errorStyle: textTheme.bodySmall?.copyWith(color: c.red),
      ),
      textSelectionTheme: TextSelectionThemeData(cursorColor: ink, selectionColor: c.fill, selectionHandleColor: ink),
      dialogTheme: DialogThemeData(
        backgroundColor: dark ? const Color(0xFF252527) : Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30), side: BorderSide(color: c.glassBorder)),
        titleTextStyle: textTheme.titleMedium,
        contentTextStyle: textTheme.bodyMedium,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: dark ? const Color(0xFF1C1C1E) : const Color(0xFFF2F2F7),
        modalBackgroundColor: dark ? const Color(0xFF1C1C1E) : const Color(0xFFF2F2F7),
        surfaceTintColor: Colors.transparent,
        dragHandleColor: c.tertiary,
        dragHandleSize: const Size(36, 5),
        clipBehavior: Clip.antiAlias,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(32))),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: dark ? const Color(0xFF252527) : Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: menuStyle.shape!.resolve(const {}),
        elevation: 8,
        textStyle: textTheme.bodyLarge,
        labelTextStyle: WidgetStatePropertyAll(textTheme.bodyLarge),
        iconColor: ink,
      ),
      menuTheme: MenuThemeData(style: menuStyle),
      menuButtonTheme: MenuButtonThemeData(
        style: ButtonStyle(
          textStyle: WidgetStatePropertyAll(textTheme.bodyLarge),
          foregroundColor: WidgetStatePropertyAll(ink),
          iconColor: WidgetStatePropertyAll(ink),
          minimumSize: const WidgetStatePropertyAll(Size(200, 44)),
        ),
      ),
      dropdownMenuTheme: DropdownMenuThemeData(menuStyle: menuStyle),
      cardTheme: CardThemeData(
        color: c.cell,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: solidFill,
        side: BorderSide.none,
        shape: stadium,
        labelStyle: textTheme.bodyMedium,
        iconTheme: IconThemeData(color: ink),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: scheme.inverseSurface,
        contentTextStyle: textTheme.bodyMedium?.copyWith(color: Colors.white),
        actionTextColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      bannerTheme: MaterialBannerThemeData(backgroundColor: c.cell, surfaceTintColor: Colors.transparent, contentTextStyle: textTheme.bodyMedium),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: c.page,
        indicatorColor: solidFill,
        selectedIconTheme: IconThemeData(color: ink),
        unselectedIconTheme: IconThemeData(color: c.secondary),
        selectedLabelTextStyle: textTheme.labelSmall,
        unselectedLabelTextStyle: textTheme.labelSmall?.copyWith(color: c.secondary),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(color: scheme.inverseSurface, borderRadius: BorderRadius.circular(8)),
        textStyle: textTheme.labelMedium?.copyWith(color: Colors.white),
      ),
    );
  }
}

/// A prominent button for something that can't be undone.
ButtonStyle destructiveButtonStyle(BuildContext context) =>
    FilledButton.styleFrom(backgroundColor: CassettePalette.of(context).red, foregroundColor: Colors.white);

/// A round translucent bar button's face.
class BarCircle extends StatelessWidget {
  const BarCircle({super.key, required this.icon, this.color, this.child});
  final IconData? icon;
  final Color? color;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final c = CassettePalette.of(context);
    return Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: c.glass, shape: BoxShape.circle, border: Border.all(color: c.glassBorder)),
      child: child ?? Icon(icon, size: 21, color: color ?? c.label),
    );
  }
}
