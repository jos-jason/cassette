import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'abs_models.dart';

/// Where sign-in tokens are kept: the system keychain in the app, memory
/// in tests.
abstract class TokenVault {
  Future<AbsTokens?> read(String serverId);
  Future<void> write(String serverId, AbsTokens tokens);
  Future<void> delete(String serverId);
}

/// Keychain (Apple), Keystore (Android), Credential Manager (Windows),
/// libsecret (Linux).
class SecureTokenVault implements TokenVault {
  // The macOS app is sandboxed without a keychain group; the login
  // keychain works without one.
  static const _storage = FlutterSecureStorage(mOptions: MacOsOptions(usesDataProtectionKeychain: false));
  static String _key(String id) => 'abs_tokens_$id';

  @override
  Future<AbsTokens?> read(String serverId) async {
    final s = await _storage.read(key: _key(serverId));
    if (s == null) return null;
    try {
      return AbsTokens.fromJson(jsonDecode(s));
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> write(String serverId, AbsTokens tokens) => _storage.write(key: _key(serverId), value: jsonEncode(tokens.toJson()));

  @override
  Future<void> delete(String serverId) => _storage.delete(key: _key(serverId));
}

class MemoryTokenVault implements TokenVault {
  final tokens = <String, AbsTokens>{};
  @override
  Future<AbsTokens?> read(String serverId) async => tokens[serverId];
  @override
  Future<void> write(String serverId, AbsTokens t) async => tokens[serverId] = t;
  @override
  Future<void> delete(String serverId) async => tokens.remove(serverId);
}

/// The servers signed in to, kept with the other settings (no secrets).
class AbsServerList {
  AbsServerList(this._prefs);
  final SharedPreferences _prefs;
  static const _key = 'abs_servers';

  List<AbsServer> load() {
    final s = _prefs.getString(_key);
    if (s == null) return const [];
    try {
      final j = jsonDecode(s);
      return [if (j is List) for (final e in j) ?AbsServer.fromJson(e)];
    } on FormatException {
      return const [];
    }
  }

  Future<void> save(List<AbsServer> servers) => _prefs.setString(_key, jsonEncode([for (final s in servers) s.toJson()]));
}

/// What was last seen of each server, so its shelves open at once and
/// without a connection:
///
/// ```
/// <root>/<server id>/libraries.json
/// <root>/<server id>/<library id>.json         its books
/// <root>/<server id>/covers/<item id>-<updated ms>.jpg
/// ```
class AbsCache {
  AbsCache(this.root);
  final Directory root;

  Directory _dir(String serverId) => Directory(p.join(root.path, serverId));

  Future<List<AbsLibrary>?> libraries(String serverId) async {
    final j = await _read(p.join(_dir(serverId).path, 'libraries.json'));
    return j is List ? [for (final e in j) ?AbsLibrary.fromJson(e)] : null;
  }

  Future<void> saveLibraries(String serverId, List<AbsLibrary> libraries) =>
      _write(p.join(_dir(serverId).path, 'libraries.json'), [for (final l in libraries) l.toJson()]);

  Future<List<AbsBook>?> books(String serverId, String libraryId) async {
    final j = await _read(p.join(_dir(serverId).path, '$libraryId.json'));
    return j is List ? [for (final e in j) ?AbsBook.fromJson(e)] : null;
  }

  Future<void> saveBooks(String serverId, String libraryId, List<AbsBook> books) =>
      _write(p.join(_dir(serverId).path, '$libraryId.json'), [for (final b in books) b.toJson()]);

  /// The cover file for this version of a book (a new one is fetched when
  /// the server changes the book).
  File coverFile(String serverId, String itemId, int updatedMs) => File(p.join(_dir(serverId).path, 'covers', '$itemId-$updatedMs.jpg'));

  /// Saves a cover and removes the book's older ones.
  Future<File> saveCover(String serverId, String itemId, int updatedMs, Uint8List bytes) async {
    final file = coverFile(serverId, itemId, updatedMs);
    await file.parent.create(recursive: true);
    await for (final e in file.parent.list()) {
      if (e is File && p.basename(e.path).startsWith('$itemId-') && e.path != file.path) await e.delete();
    }
    final part = File('${file.path}.part');
    await part.writeAsBytes(bytes, flush: true);
    return part.rename(file.path);
  }

  /// Forgets a server (signing out).
  Future<void> clear(String serverId) async {
    final d = _dir(serverId);
    if (await d.exists()) await d.delete(recursive: true);
  }

  Future<Object?> _read(String path) async {
    final f = File(path);
    if (!await f.exists()) return null;
    try {
      return jsonDecode(await f.readAsString());
    } on FormatException {
      return null;
    }
  }

  Future<void> _write(String path, Object? value) async {
    final f = File(path);
    await f.parent.create(recursive: true);
    final part = File('$path.part');
    await part.writeAsString(jsonEncode(value), flush: true);
    await part.rename(path);
  }
}
