import 'dart:io';

import 'package:flutter/services.dart';

/// A linked file found again from its bookmark (macOS).
class ResolvedBookmark {
  const ResolvedBookmark(this.path, {required this.accessible, this.refreshed});
  final String path;

  /// The sandbox let the app read it.
  final bool accessible;

  /// A new bookmark to save, when the old one still worked but was stale.
  final String? refreshed;
}

/// File-system calls that need the platform (ios/Runner/AppDelegate.swift,
/// macos/Runner/MainFlutterWindow.swift). Each does nothing on platforms
/// that don't need it.
class NativeFiles {
  const NativeFiles();

  static const _channel = MethodChannel('cassette/files');

  /// Only the sandboxed macOS app needs bookmarks to keep reading linked
  /// files after a restart. Windows and Linux just use the path.
  bool get usesBookmarks => Platform.isMacOS;

  /// Keeps [dir] (the copied audiobooks) out of iCloud backups on iOS.
  Future<void> excludeFromBackup(Directory dir) async {
    if (!Platform.isIOS) return;
    await _channel.invokeMethod<void>('excludeFromBackup', {'path': dir.path});
  }

  /// Android: asks for permission to read audio (and cover images) from
  /// shared storage, which a folder picked by path needs. True if
  /// granted, or on platforms that don't need it.
  Future<bool> requestMediaAccess() async {
    if (!Platform.isAndroid) return true;
    return await _channel.invokeMethod<bool>('requestMediaAccess') ?? false;
  }

  /// Whether [pickExports] is the way to choose exports here (iOS).
  bool get picksExports => Platform.isIOS;

  /// iOS: lets the user choose Cassette exports, including the Swift
  /// app's `.casset` folder packages. Returns paths of copies in the
  /// app's temporary folder (empty if cancelled); delete them after.
  Future<List<String>> pickExports() async =>
      (await _channel.invokeListMethod<String>('pickExports')) ?? const [];

  /// iOS, when this app was installed over the Swift app: what it left
  /// behind (see `LegacyLibrary` in ios/Runner/AppDelegate.swift), or
  /// null. Opens the old app's files for reading until
  /// [finishLegacyLibrary].
  Future<Map<String, Object?>?> legacyLibrary() async {
    if (!Platform.isIOS) return null;
    return _channel.invokeMapMethod<String, Object?>('legacyLibrary');
  }

  /// Copies one of the old app's files (downloading it from iCloud Drive
  /// if need be; a clone inside the container).
  Future<void> copyLegacyFile(String from, String to) => _channel.invokeMethod<void>('copyLegacyFile', {'from': from, 'to': to});

  /// Closes the old app's files; with [archive], sets its library aside
  /// so it isn't brought in again.
  Future<void> finishLegacyLibrary({required bool archive}) async {
    if (!Platform.isIOS) return;
    await _channel.invokeMethod<void>('finishLegacyLibrary', {'archive': archive});
  }

  /// A bookmark for a file the user just picked, or null where bookmarks
  /// aren't needed.
  Future<String?> createBookmark(String path) async {
    if (!usesBookmarks) return null;
    return _channel.invokeMethod<String>('createBookmark', {'path': path});
  }

  /// Finds a linked file again and asks the sandbox for access to it.
  Future<ResolvedBookmark> resolveBookmark(String bookmark) async {
    final r = await _channel.invokeMapMethod<String, Object?>('resolveBookmark', {'bookmark': bookmark});
    return ResolvedBookmark(r!['path']! as String, accessible: r['accessible'] == true, refreshed: r['bookmark'] as String?);
  }
}
