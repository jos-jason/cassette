import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// An error response from PocketBase.
class PbException implements Exception {
  PbException(this.status, this.body);
  final int status;
  final String body;

  /// A unique index rejected the record, so an identical one exists.
  bool get isNotUnique => status == 400 && body.contains('validation_not_unique');

  /// Worth trying again: the server or a proxy was briefly unavailable.
  bool get isTransient => status >= 500 || status == 429 || status == 408;

  @override
  String toString() => 'PocketBase $status: $body';
}

/// The small slice of the PocketBase REST API that sync needs, over
/// plain HTTP so it runs anywhere Dart does (app, CLI tools, tests).
class PbClient {
  PbClient(this.base, {http.Client? client}) : _http = client ?? http.Client();

  final Uri base;
  final http.Client _http;
  String? token;
  String? userId;

  /// Reads a kept sign-in before the first request that needs it.
  Future<String?> Function()? loadToken;

  static const requestTimeout = Duration(minutes: 2);

  Uri uri(String path, [Map<String, String>? query]) =>
      base.replace(path: '${base.path.replaceAll(RegExp(r'/$'), '')}$path', queryParameters: query);

  Future<Map<String, dynamic>> json(String method, String path,
      {Map<String, String>? query, Object? body, Duration? timeout}) async =>
      (await jsonAny(method, path, query: query, body: body, timeout: timeout)) as Map<String, dynamic>;

  /// Like [json], for an answer that may be a list (the batch API's is).
  Future<Object?> jsonAny(String method, String path, {Map<String, String>? query, Object? body, Duration? timeout}) async {
    final req = http.Request(method, uri(path, query));
    if (body != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    return _decode(await _send(req, timeout: timeout));
  }

  Future<Map<String, dynamic>> multipart(String path,
      {required Map<String, String> fields, required String fileField, required String filename, required List<int> bytes}) async {
    final req = http.MultipartRequest('POST', uri(path))
      ..fields.addAll(fields)
      ..files.add(http.MultipartFile.fromBytes(fileField, bytes, filename: filename));
    return _decode(await _send(req)) as Map<String, dynamic>;
  }

  Future<List<int>> bytes(String path, {Map<String, String>? query}) async {
    final res = await _send(http.Request('GET', uri(path, query)));
    if (res.statusCode != 200) throw PbException(res.statusCode, utf8.decode(res.bodyBytes, allowMalformed: true));
    return res.bodyBytes;
  }

  Future<void> signIn(String email, String password) async {
    final r = await json('POST', '/api/collections/users/auth-with-password',
        body: {'identity': email, 'password': password});
    token = r['token'] as String;
    userId = (r['record'] as Map)['id'] as String;
  }

  Future<http.Response> _send(http.BaseRequest req, {Duration? timeout}) async {
    final limit = timeout ?? requestTimeout;
    if (token == null && loadToken != null) token = await loadToken!();
    if (token case final t?) req.headers['Authorization'] = t;
    return http.Response.fromStream(await _http.send(req).timeout(limit)).timeout(limit);
  }

  Object? _decode(http.Response res) {
    final text = utf8.decode(res.bodyBytes, allowMalformed: true);
    if (res.statusCode < 200 || res.statusCode >= 300) throw PbException(res.statusCode, text);
    return text.isEmpty ? <String, dynamic>{} : jsonDecode(text);
  }

  void close() => _http.close();
}

/// Whether [e] is a network hiccup or a transient server error, as
/// opposed to a request the server will keep refusing.
bool isRetryable(Object e) =>
    e is SocketException ||
    e is HttpException ||
    e is http.ClientException ||
    e is TimeoutException ||
    e is HandshakeException ||
    (e is PbException && e.isTransient);

/// Runs [action], retrying network errors with exponential backoff
/// (by default 0.5 s, 1 s, 2 s ... capped at [maxDelay]). [onRetry] is
/// told about each failed attempt.
Future<T> withRetry<T>(Future<T> Function() action,
    {int attempts = 8,
    Duration firstDelay = const Duration(milliseconds: 500),
    Duration maxDelay = const Duration(seconds: 15),
    void Function(Object error)? onRetry}) async {
  var delay = firstDelay;
  for (var i = 1;; i++) {
    try {
      return await action();
    } catch (e) {
      if (i >= attempts || !isRetryable(e)) rethrow;
      onRetry?.call(e);
      await Future<void>.delayed(delay);
      delay = delay * 2 > maxDelay ? maxDelay : delay * 2;
    }
  }
}
