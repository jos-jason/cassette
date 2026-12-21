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

  /// Whether [pickExports] is the way to choose exports on this Mac: one
  /// panel for files and folders, handing back the originals, which the
  /// general file picker can't do for `.casset` folder packages.
  bool get picksExportsInPlace => Platform.isMacOS;

  /// Switches the app's icon to [name] (`AppIconChoice.name`). The Mac takes
  /// the picture itself, [png], or null for its built-in one.
  Future<void> setAppIcon(String name, {Uint8List? png}) async {
    if (!Platform.isAndroid && !Platform.isIOS && !Platform.isMacOS) return;
    await _channel.invokeMethod<void>('setAppIcon', {'name': name, 'png': png});
  }

  /// iOS and macOS: lets the user choose Cassette exports, including the Swift
  /// app's `.casset` folder packages. Returns paths of copies in the
  /// app's temporary folder (empty if cancelled); delete them after. On
  /// macOS, the chosen originals (never delete those).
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
  Future<String?> createBookmark(String path, {bool writable = false}) async {
    if (!usesBookmarks) return null;
    return _channel.invokeMethod<String>('createBookmark', {'path': path, 'writable': writable});
  }

  /// Finds a linked file again and asks the sandbox for access to it.
  Future<ResolvedBookmark> resolveBookmark(String bookmark, {bool writable = false}) async {
    final r = await _channel.invokeMapMethod<String, Object?>('resolveBookmark', {'bookmark': bookmark, 'writable': writable});
    return ResolvedBookmark(r!['path']! as String, accessible: r['accessible'] == true, refreshed: r['bookmark'] as String?);
  }

  /// iOS and Android: a folder is chosen in the system's picker, not typed.
  bool get picksSyncFolder => Platform.isIOS || Platform.isAndroid;

  /// Android: a folder from the picker is a `content://` address, not a
  /// path, and is read and written through the system.
  static bool isContentFolder(String folder) => folder.startsWith('content://');

  /// The system's picker for the sync folder. Null if cancelled. On iOS
  /// the app keeps access until [closeSyncFolder] or another folder is
  /// picked; on Android the permission lasts until [closeSyncFolder].
  Future<PickedSyncFolder?> pickSyncFolder() async {
    final r = await _channel.invokeMapMethod<String, Object?>('pickSyncFolder');
    if (r == null) return null;
    return PickedSyncFolder(r['path']! as String, r['name']! as String, r['bookmark']! as String);
  }

  /// Gets the sync folder back after a restart, from the bookmark saved
  /// when it was chosen (iOS and macOS). Throws [SyncFolderAccessLost] if
  /// the system won't give it back.
  Future<ResolvedBookmark> openSyncFolder(String bookmark) async {
    try {
      if (Platform.isIOS) {
        final r = await _channel.invokeMapMethod<String, Object?>('openSyncFolder', {'bookmark': bookmark});
        return ResolvedBookmark(r!['path']! as String, accessible: r['accessible'] == true, refreshed: r['bookmark'] as String?);
      }
      return await resolveBookmark(bookmark, writable: true);
    } on PlatformException catch (e) {
      throw SyncFolderAccessLost(e.message ?? 'The folder is no longer available');
    }
  }

  /// Lets go of the folder: [folder] is what was chosen (Android needs
  /// its address to give the permission back).
  Future<void> closeSyncFolder([String? folder]) async {
    if (Platform.isIOS) await _channel.invokeMethod<void>('closeSyncFolder');
    if (Platform.isAndroid && folder != null && isContentFolder(folder)) {
      await _channel.invokeMethod<void>('safRelease', {'uri': folder});
    }
  }

  /// iOS: waits until a file kept only online by iCloud Drive (or another
  /// provider) is on this device.
  Future<void> ensureLocal(String path) async {
    if (!Platform.isIOS) return;
    await _channel.invokeMethod<void>('ensureLocal', {'path': path});
  }
}

/// A folder chosen in the iOS Files picker.
class PickedSyncFolder {
  const PickedSyncFolder(this.path, this.name, this.bookmark);
  final String path;
  final String name;
  final String bookmark;
}

/// The system no longer lets the app use the sync folder.
class SyncFolderAccessLost implements Exception {
  const SyncFolderAccessLost(this.reason);
  final String reason;

  @override
  String toString() => reason;
}
