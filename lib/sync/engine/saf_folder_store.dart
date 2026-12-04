import 'package:flutter/services.dart';

import 'folder_store.dart';

/// Android: a folder the user picked with the system's folder picker
/// (the Storage Access Framework). It has no path to open; every call goes
/// to the native side (android/.../MainActivity.kt), which holds the
/// permission the picker gave the app and keeps it across restarts.
///
/// Anything the system's document providers report as an error (the
/// provider's app was removed, or the permission taken back) comes out as
/// a [PlatformException]; [rootExists] is false then, so sync says the
/// folder is missing, not empty.
class SafFolderStore extends FolderStore {
  SafFolderStore(this.uri, {this.name, MethodChannel? channel}) : _channel = channel ?? const MethodChannel('cassette/files');

  /// The tree URI the picker returned (`content://…`).
  final String uri;
  final String? name;
  final MethodChannel _channel;

  @override
  String get id => 'folder:$uri';

  @override
  String get label => name ?? 'the sync folder';

  Future<T?> _call<T>(String method, [Map<String, Object?> args = const {}]) =>
      _channel.invokeMethod<T>(method, {'uri': uri, ...args});

  @override
  Future<bool> rootExists() async {
    try {
      return await _call<bool>('safRootExists') ?? false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<List<FolderEntry>> list(String dir) async {
    final rows = await _call<List<Object?>>('safList', {'path': dir}) ?? const [];
    return [
      for (final r in rows.cast<Map<Object?, Object?>>())
        FolderEntry(
          r['name']! as String,
          (r['size'] as num?)?.toInt() ?? 0,
          DateTime.fromMillisecondsSinceEpoch((r['modified'] as num?)?.toInt() ?? 0),
        ),
    ];
  }

  @override
  Future<bool> exists(String path) async => await _call<bool>('safExists', {'path': path}) ?? false;

  @override
  Future<int> size(String path) async {
    final n = await _call<int>('safSize', {'path': path});
    if (n == null) throw PlatformException(code: 'missing', message: 'No file at $path');
    return n;
  }

  @override
  Future<List<int>> read(String path, int from, int to) async =>
      await _call<Uint8List>('safRead', {'path': path, 'from': from, 'to': to}) ?? Uint8List(0);

  @override
  Future<void> append(String path, List<int> bytes) =>
      _call<void>('safAppend', {'path': path, 'bytes': bytes is Uint8List ? bytes : Uint8List.fromList(bytes)});

  @override
  Future<void> rename(String from, String to) => _call<void>('safRename', {'from': from, 'to': to});

  @override
  Future<void> delete(String path) => _call<void>('safDelete', {'path': path});
}
