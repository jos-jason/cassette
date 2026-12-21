import 'dart:io';

import 'package:flutter/services.dart';

import 'native_files.dart';

/// The icons the user can pick in Settings (made by tool/make_icons.py).
enum AppIconChoice {
  original('Original'),
  watercolor('Watercolor'),
  round('Round');

  const AppIconChoice(this.label);
  final String label;

  String get asset => 'assets/app_icons/$name.png';

  /// What this device offers: empty where the icon can't be changed, and
  /// the round one is for Android launchers.
  static List<AppIconChoice> get available => Platform.isAndroid
      ? values
      : Platform.isIOS || Platform.isMacOS
          ? const [original, watercolor]
          : const [];
}

Future<void> applyAppIcon(AppIconChoice choice, {NativeFiles files = const NativeFiles()}) async {
  Uint8List? png;
  if (Platform.isMacOS && choice != AppIconChoice.original) {
    png = (await rootBundle.load(choice.asset)).buffer.asUint8List();
  }
  await files.setAppIcon(choice.name, png: png);
}
