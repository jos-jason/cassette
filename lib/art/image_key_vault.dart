import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Where the user's own image-generation key is kept: the system keychain
/// in the app, memory in tests. The key stays on this device and never
/// syncs.
abstract class ImageKeyVault {
  Future<String?> read();
  Future<void> write(String key);
  Future<void> delete();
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
}

class MemoryImageKeyVault implements ImageKeyVault {
  MemoryImageKeyVault([this.key]);
  String? key;

  @override
  Future<String?> read() async => key;

  @override
  Future<void> write(String key) async => this.key = key;

  @override
  Future<void> delete() async => key = null;
}
