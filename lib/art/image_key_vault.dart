import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Where the user's own image-generation key is kept: the system keychain
/// in the app, memory in tests. The key stays on this device and never
/// syncs.
abstract class ImageKeyVault {
  Future<String?> read();
  Future<void> write(String key);
  Future<void> delete();

  /// The token or password for the user's own image server.
  Future<String?> readCustom();
  Future<void> writeCustom(String secret);
  Future<void> deleteCustom();
}

/// Keychain (Apple), Keystore (Android), Credential Manager (Windows),
/// libsecret (Linux).
class SecureImageKeyVault implements ImageKeyVault {
  // The macOS app is sandboxed without a keychain group; the login
  // keychain works without one.
  static const _storage = FlutterSecureStorage(mOptions: MacOsOptions(usesDataProtectionKeychain: false));
  static const _key = 'gemini_api_key';

  @override
  Future<String?> read() => _storage.read(key: _key);

  @override
  Future<void> write(String key) => _storage.write(key: _key, value: key);

  @override
  Future<void> delete() => _storage.delete(key: _key);

  static const _customKey = 'image_server_secret';

  @override
  Future<String?> readCustom() => _storage.read(key: _customKey);

  @override
  Future<void> writeCustom(String secret) => _storage.write(key: _customKey, value: secret);

  @override
  Future<void> deleteCustom() => _storage.delete(key: _customKey);
}

class MemoryImageKeyVault implements ImageKeyVault {
  MemoryImageKeyVault([this.key]);
  String? key;
  String? custom;

  @override
  Future<String?> read() async => key;

  @override
  Future<void> write(String key) async => this.key = key;

  @override
  Future<void> delete() async => key = null;

  @override
  Future<String?> readCustom() async => custom;

  @override
  Future<void> writeCustom(String secret) async => custom = secret;

  @override
  Future<void> deleteCustom() async => custom = null;
}
