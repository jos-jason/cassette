import '../../data/settings.dart';
import '../../platform/native_files.dart';
import '../casset/casset_import.dart';
import '../importer.dart';
import 'legacy_library.dart';

class LegacyResult {
  const LegacyResult(this.report, this.tooBig, {required this.finished});
  final ImportReport report;

  /// Left without audio because there wasn't room.
  final List<String> tooBig;

  /// The old library was set aside; it won't be brought in again.
  final bool finished;
}

/// Moves the Swift app's library into this one, the first time this app
/// starts after being installed over it (same bundle ID).
///
/// Nothing of the old app's is deleted: its files stay where they were,
/// and its library is renamed in UserDefaults once everything is in. A
/// run that stops halfway just runs again at the next launch, skipping
/// the books it already brought in (they keep their IDs).
class LegacyMigration {
  LegacyMigration(this.importer, this.settings, {this.native = const NativeFiles()});

  final CassetImporter importer;
  final Settings settings;
  final NativeFiles native;

  /// Runs that hit errors try again at the next launch, up to this many.
  static const maxAttempts = 3;

  Future<LegacyResult> run(LegacySnapshot snapshot, {void Function(ImportProgress)? onProgress}) async {
    var finished = false;
    try {
      final library = LegacyLibrary.convert(snapshot);
      final report = await importer.run(library.package(native.copyLegacyFile), onProgress: onProgress, legacy: true);
      settings.legacyAttempts += 1;
      finished = report.failed.isEmpty || settings.legacyAttempts >= maxAttempts;
      return LegacyResult(report, library.tooBig, finished: finished);
    } finally {
      await native.finishLegacyLibrary(archive: finished);
    }
  }

  /// Copies the old app's settings, once. Done before the app starts, so
  /// the player and theme start with them.
  static void copySettings(Settings settings, LegacySnapshot snapshot) {
    if (settings.legacySettingsCopied) return;
    final s = snapshot.settings;
    if (s['casset_sort_preference'] case final String v) settings.sortOptionName = v;
    if (s['appAppearance'] case final String v) settings.appearanceName = v;
    if (s['skipDuration'] case final num v when v >= 1) settings.skipSeconds = v.round();
    if (s['playbackSpeed'] case final num v when v > 0) settings.playbackSpeed = v.toDouble();
    if (s['cassetteMode'] case final String v) settings.cassetteStyle = v;
    if (s['showCoverOnCassette'] case final bool v) settings.showCoverOnCassette = v;
    if (s['showChapterTicker'] case final bool v) settings.showChapterTicker = v;
    if (s['useSimpleLibrary'] case final bool v) settings.useSimpleLibrary = v;
    if (s['colorIntensity'] case final num v) settings.colorIntensity = v.toDouble().clamp(0, 1);
    settings.legacySettingsCopied = true;
  }
}
