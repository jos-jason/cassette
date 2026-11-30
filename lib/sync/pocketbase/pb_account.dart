import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import 'pb_client.dart';
import 'pocketbase_backend.dart';

/// Signing in to a Cassette server (PocketBase), and staying signed in.
/// Only the sign-in token is kept, in the keychain, never the password.

/// The server account this device syncs with. No secrets.
class PbAccount {
  const PbAccount({required this.url, required this.email, required this.userId});

  /// The address, without a trailing slash.
  final String url;
  final String email;
  final String userId;

  Map<String, String> toJson() => {'url': url, 'email': email, 'userId': userId};

  static PbAccount? fromJson(Object? j) => j is Map && j['url'] is String && j['email'] is String && j['userId'] is String
      ? PbAccount(url: j['url'] as String, email: j['email'] as String, userId: j['userId'] as String)
      : null;

  /// The same library on the same server, whatever else changed.
  bool isSame(PbAccount other) => url == other.url && userId == other.userId;
}

/// Where the sign-in token is kept: the system keychain in the app,
/// memory in tests.
abstract class PbTokenStore {
  Future<String?> read(PbAccount account);
  Future<void> write(PbAccount account, String token);
  Future<void> delete(PbAccount account);
}

class SecurePbTokenStore implements PbTokenStore {
  // As for the Audiobookshelf sign-ins: the sandboxed Mac app has no
  // keychain group; the login keychain works without one.
  static const _storage = FlutterSecureStorage(mOptions: MacOsOptions(usesDataProtectionKeychain: false));
  static String _key(PbAccount a) => 'pb_token_${a.userId}';

  @override
  Future<String?> read(PbAccount account) => _storage.read(key: _key(account));

  @override
  Future<void> write(PbAccount account, String token) => _storage.write(key: _key(account), value: token);

  @override
  Future<void> delete(PbAccount account) => _storage.delete(key: _key(account));
}

class MemoryPbTokenStore implements PbTokenStore {
  final tokens = <String, String>{};
  @override
  Future<String?> read(PbAccount a) async => tokens[a.userId];
  @override
  Future<void> write(PbAccount a, String token) async => tokens[a.userId] = token;
  @override
  Future<void> delete(PbAccount a) async => tokens.remove(a.userId);
}

/// The sign-in has run out or was taken away.
class SignInNeeded extends ServerProblem {
  const SignInNeeded() : super('Your sign-in to the server has run out. Sign in again.');
}

/// Checks the server at [url] and signs in. Returns the account and its
/// token. Throws [ServerProblem] with words to show.
Future<(PbAccount, String)> signInToServer(Uri url, String email, String password, {http.Client? client}) async {
  final pb = PbClient(url, client: client);
  try {
    await checkCassetteServer(pb);
    try {
      await pb.signIn(email, password);
    } on PbException catch (e) {
      if (e.status == 429) throw const ServerProblem('Too many tries. Wait a minute and try again.');
      if (e.status == 400 || e.status == 401 || e.status == 403) throw const ServerProblem('Wrong email or password.');
      rethrow;
    }
    final base = url.toString().replaceAll(RegExp(r'/$'), '');
    return (PbAccount(url: base, email: email, userId: pb.userId!), pb.token!);
  } on ServerProblem {
    rethrow;
  } on Object catch (e) {
    if (isRetryable(e)) throw const ServerProblem('Can\'t reach that server. Check the address and your connection.');
    rethrow;
  } finally {
    if (client == null) pb.close();
  }
}

/// A signed-in connection, and the backend that uses it.
class PbSession {
  PbSession(this.account, this.tokens, {http.Client? client, Duration retryDelay = const Duration(milliseconds: 500)}) {
    pb = PbClient(Uri.parse(account.url), client: client)
      ..userId = account.userId
      ..loadToken = () => tokens.read(account);
    backend = PocketBaseBackend(pb, retryDelay: retryDelay);
  }

  final PbAccount account;
  final PbTokenStore tokens;
  late final PbClient pb;
  late final PocketBaseBackend backend;

  /// Before each sync: the server is still one this app can use, and the
  /// sign-in still works (and is renewed, so a device that syncs now and
  /// then stays signed in). Without this a run-out sign-in would look
  /// like an empty server, since PocketBase treats it as nobody's.
  Future<void> prepare() async {
    await checkCassetteServer(pb);
    pb.token ??= await tokens.read(account);
    if (pb.token == null) throw const SignInNeeded();
    final Map<String, dynamic> r;
    try {
      r = await pb.json('POST', '/api/collections/users/auth-refresh');
    } on PbException catch (e) {
      if (e.status == 400 || e.status == 401 || e.status == 403 || e.status == 404) throw const SignInNeeded();
      rethrow;
    }
    final token = r['token'] as String?;
    if (token != null && token != pb.token) {
      pb.token = token;
      await tokens.write(account, token);
    }
  }

  void close() => pb.close();
}
