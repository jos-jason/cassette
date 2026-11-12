import 'package:flutter/material.dart';

/// Placeholder theme. The real cassette look arrives in Phase 4.
abstract final class CassetteTheme {
  static const _seed = Color(0xFFC8553D); // Warm tape-label orange.

  static ThemeData light() => ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: _seed),
        useMaterial3: true,
      );

  static ThemeData dark() => ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: _seed, brightness: Brightness.dark),
        useMaterial3: true,
      );
}
