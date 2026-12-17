import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// The app's recent messages and errors, kept on the device so that a bug
/// report can carry them. Everything is cleaned by [redact] on the way in,
/// so neither the file nor a report holds addresses, sign-ins, file names
/// or book titles.
class AppLog {
  AppLog({this.file, this.limit = 300, DateTime Function()? now}) : _now = now ?? DateTime.now;

  /// The one the app writes to; [install] gives it its file.
  static AppLog instance = AppLog();

  /// Where the lines are kept between launches; null keeps them in memory.
  final File? file;
  final int limit;
  final DateTime Function() _now;
  final _lines = <String>[];
  Future<void> _writing = Future.value();
  var _dirty = false;

  List<String> get lines => List.unmodifiable(_lines);

  Future<void> load() async {
    try {
      if (file != null && await file!.exists()) {
        final saved = await file!.readAsLines();
        _lines.insertAll(0, saved);
        _trim();
      }
    } catch (_) {
      // An unreadable log is no reason not to start.
    }
  }

  void add(String message) {
    final text = redact(message).trimRight();
    if (text.isEmpty) return;
    _lines.add('${_now().toUtc().toIso8601String()} $text');
    _trim();
    _save();
  }

  void error(Object error, StackTrace? stack) {
    // The top of the trace says where it happened; the rest is framework.
    final trace = stack == null ? '' : '\n${stack.toString().trim().split('\n').take(8).join('\n')}';
    add('ERROR $error$trace');
  }

  void _trim() {
    if (_lines.length > limit) _lines.removeRange(0, _lines.length - limit);
  }

  /// One write at a time, taking in whatever arrived meanwhile.
  void _save() {
    if (file == null || _dirty) return;
    _dirty = true;
    _writing = _writing.then((_) async {
      _dirty = false;
      try {
        await file!.writeAsString('${_lines.join('\n')}\n');
      } catch (_) {
        // Nothing to report it to but this log.
      }
    });
  }

  /// Completes once what's been added is on disk.
  Future<void> flush() => _writing;

  /// Starts keeping [directory]`/log.txt`, and records everything
  /// `debugPrint`ed and every error nothing else catches.
  static Future<void> install(Directory directory) async {
    final log = AppLog(file: File('${directory.path}/log.txt'));
    await log.load();
    instance = log;
    final print = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) log.add(message);
      print(message, wrapWidth: wrapWidth);
    };
    final flutterError = FlutterError.onError;
    FlutterError.onError = (details) {
      log.error(details.exception, details.stack);
      flutterError?.call(details);
    };
    final platformError = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (error, stack) {
      log.error(error, stack);
      return platformError?.call(error, stack) ?? false;
    };
  }

  static final _rules = <(RegExp, String Function(Match))>[
    // A web address says which server is used, and can carry a sign-in.
    (RegExp(r'\b(https?|wss?)://[^\s,)\x27"\]]+', caseSensitive: false), (m) => '${m[1]}://[address]'),
    (RegExp(r'\b(bearer|basic)\s+[A-Za-z0-9._~+/=-]+', caseSensitive: false), (m) => '${m[1]} [hidden]'),
    (RegExp(r'\b(authorization|token|password|secret|api[-_]?key|x-goog-api-key)\b(\x22?\s*[:=]\s*)\x22?[^\s,}\x22]+', caseSensitive: false), (m) => '${m[1]}${m[2]}[hidden]'),
    (RegExp(r'\b[\w.+-]+@[\w-]+\.[\w.-]+'), (_) => '[email]'),
    // Dart's file errors quote the path; paths hold book and user names.
    // Source locations (package:, dart:) are kept.
    (RegExp(r"'(?:file://)?(?:[A-Za-z]:\\|/)[^\n]*?'(?=$|[\s,)])", multiLine: true), (_) => "'[path]'"),
    (RegExp(r'"[^"\n]*"'), (_) => '"[…]"'),
    (RegExp(r'(?<![\w:])(?:file://)?(?:/(?:Users|home|var|private|data|storage|Volumes|tmp)/|[A-Za-z]:\\)[^\n]*'), (_) => '[path]'),
    (RegExp(r'[^\n/\\:]+\.(m4b|m4a|mp3|casset|cassette)\b', caseSensitive: false), (m) => ' [file].${m[1]}'),
    // Host names and addresses left over from network errors.
    (RegExp(r'\b(address|host)(\s*[=:]\s*|\s+lookup:\s*)[^\s,)]+', caseSensitive: false), (m) => '${m[1]}${m[2]}[address]'),
    (RegExp(r'\b\d{1,3}(\.\d{1,3}){3}\b'), (_) => '[address]'),
  ];

  static String redact(String text) {
    var out = text;
    for (final (pattern, replace) in _rules) {
      out = out.replaceAllMapped(pattern, replace);
    }
    return out;
  }
}
