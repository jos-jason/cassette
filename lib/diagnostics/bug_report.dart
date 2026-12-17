import 'dart:io';

import 'app_version.dart';

/// The text a friend sends when something's wrong: what's running, on
/// what, and the recent log (already cleaned by `AppLog.redact`).
String bugReport({required List<String> log, required int books, required String syncing, DateTime? now}) => [
  'Cassette bug report',
  'Made: ${(now ?? DateTime.now()).toUtc().toIso8601String()}',
  'App: $appVersion',
  'System: ${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
  'Books: $books',
  'Sync: $syncing',
  '',
  'What happened (please describe):',
  '',
  '',
  'Recent log:',
  if (log.isEmpty) '(nothing recorded)' else ...log,
  '',
].join('\n');
