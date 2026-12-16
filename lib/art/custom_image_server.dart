import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'image_generator.dart';

/// What kind of server the user's own is.
enum ImageServerFormat {
  /// An OpenAI-style images API (`/v1/images/generations`): LocalAI,
  /// Open WebUI and others.
  openai('OpenAI-style images API', 1408, 256),

  /// AUTOMATIC1111 or Forge (`/sdapi/v1/txt2img`).
  a1111('AUTOMATIC1111 / Forge', 1408, 256);

  const ImageServerFormat(this.label, this.width, this.height);
  final String label;
  final int width, height;
}

enum ImageServerAuth { none, token, basic }

/// The user's own image server, without its secret (a token or a
/// password, which is kept in the keychain).
class CustomImageConfig {
  const CustomImageConfig({
    required this.address,
    this.format = ImageServerFormat.openai,
    this.auth = ImageServerAuth.none,
    this.username = '',
    this.model = '',
    this.width = 1408,
    this.height = 256,
  });

  final String address;
  final ImageServerFormat format;
  final ImageServerAuth auth;
  final String username;
  final String model;
  final int width, height;

  Map<String, Object?> toJson() => {
        'address': address,
        'format': format.name,
        'auth': auth.name,
        'username': username,
        'model': model,
        'width': width,
        'height': height,
      };

  static CustomImageConfig? fromJson(Object? json) {
    if (json is! Map || json['address'] is! String) return null;
    int size(Object? v, int fallback) => v is int && v > 0 ? v : fallback;
    return CustomImageConfig(
      address: json['address'] as String,
      format: ImageServerFormat.values.asNameMap()[json['format']] ?? ImageServerFormat.openai,
      auth: ImageServerAuth.values.asNameMap()[json['auth']] ?? ImageServerAuth.none,
      username: json['username'] as String? ?? '',
      model: json['model'] as String? ?? '',
      width: size(json['width'], 1408),
      height: size(json['height'], 256),
    );
  }
}

/// The address as a clean base URL: a scheme is added if missing, a
/// trailing slash dropped. Null when it can't be an address.
Uri? cleanAddress(String input) {
  var text = input.trim();
  if (text.isEmpty) return null;
  if (!RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(text)) text = 'http://$text';
  final uri = Uri.tryParse(text);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) return null;
  return Uri(scheme: uri.scheme, host: uri.host, port: uri.hasPort ? uri.port : null, path: uri.path.replaceAll(RegExp(r'/+$'), ''));
}

/// A name or number only this network can reach: a home address,
/// `.local`, a bare host name, or Tailscale's range.
bool isLocalHost(String host) {
  final h = host.toLowerCase();
  if (h == 'localhost' || h.endsWith('.local') || h.endsWith('.lan') || h.endsWith('.home.arpa') || !h.contains('.') && !h.contains(':')) return true;
  if (h == '::1') return true;
  final parts = h.split('.');
  if (parts.length != 4) return false;
  final n = [for (final p in parts) int.tryParse(p) ?? -1];
  if (n.any((v) => v < 0 || v > 255)) return false;
  return n[0] == 10 ||
      n[0] == 127 ||
      (n[0] == 192 && n[1] == 168) ||
      (n[0] == 172 && n[1] >= 16 && n[1] <= 31) ||
      (n[0] == 169 && n[1] == 254) ||
      (n[0] == 100 && n[1] >= 64 && n[1] <= 127);
}

/// Plain http to somewhere on the internet sends the login in the open.
bool isInsecureRemote(Uri address) => address.scheme == 'http' && !isLocalHost(address.host);

/// Whether a server answered like the kind the user chose.
class ConnectionResult {
  const ConnectionResult(this.ok, this.message);
  final bool ok;
  final String message;
}

/// Makes pictures with the user's own server.
class CustomImageGenerator implements ImageGenerator {
  CustomImageGenerator(this.config, {this.secret, http.Client? client, this.timeout = const Duration(minutes: 5)})
      : _http = client ?? http.Client();

  final CustomImageConfig config;

  /// The token, or the password for [CustomImageConfig.username].
  final String? secret;
  final http.Client _http;
  final Duration timeout;

  Map<String, String> get _headers => {
        if (config.auth == ImageServerAuth.token && (secret ?? '').isNotEmpty) 'authorization': 'Bearer $secret',
        if (config.auth == ImageServerAuth.basic)
          'authorization': 'Basic ${base64Encode(utf8.encode('${config.username}:${secret ?? ''}'))}',
      };

  Uri _uri(String path) {
    final base = cleanAddress(config.address);
    if (base == null) throw ImageGenerationException(ImageFailure.wrongServer);
    return base.replace(path: '${base.path}$path');
  }

  Future<http.Response> _send(Future<http.Response> Function() request) async {
    try {
      return await request().timeout(timeout);
    } on SocketException {
      throw ImageGenerationException(ImageFailure.network);
    } on TimeoutException {
      throw ImageGenerationException(ImageFailure.network);
    } on http.ClientException {
      throw ImageGenerationException(ImageFailure.network);
    } on HandshakeException {
      throw ImageGenerationException(ImageFailure.network, 'secure connection failed');
    }
  }

  Never _fail(http.Response r) {
    switch (r.statusCode) {
      case 401 || 403:
        throw ImageGenerationException(ImageFailure.makerLogin);
      case 404 || 405:
        throw ImageGenerationException(ImageFailure.wrongServer);
      case 429:
        throw ImageGenerationException(ImageFailure.quota);
      default:
        throw ImageGenerationException(ImageFailure.other, 'HTTP ${r.statusCode}');
    }
  }

  Object? _json(http.Response r) {
    try {
      return jsonDecode(utf8.decode(r.bodyBytes));
    } on FormatException {
      return null;
    }
  }

  @override
  Future<Uint8List> generate(String prompt) async {
    final isOpenAi = config.format == ImageServerFormat.openai;
    final body = isOpenAi
        ? {
            'prompt': prompt,
            'n': 1,
            'size': '${config.width}x${config.height}',
            'response_format': 'b64_json',
            if (config.model.isNotEmpty) 'model': config.model,
          }
        : {
            'prompt': prompt,
            'width': config.width,
            'height': config.height,
            'steps': 25,
            if (config.model.isNotEmpty) 'override_settings': {'sd_model_checkpoint': config.model},
          };
    final uri = _uri(isOpenAi ? '/v1/images/generations' : '/sdapi/v1/txt2img');
    final r = await _send(() => _http.post(uri, headers: {..._headers, 'content-type': 'application/json'}, body: jsonEncode(body)));
    if (r.statusCode != 200) _fail(r);
    final json = _json(r);
    if (json is! Map) throw ImageGenerationException(ImageFailure.wrongServer);

    if (isOpenAi) {
      final first = (json['data'] is List && (json['data'] as List).isNotEmpty) ? (json['data'] as List).first : null;
      if (first is Map) {
        if (first['b64_json'] case final String b64 when b64.isNotEmpty) return _decode(b64);
        // Some servers only give a link to the picture.
        if (first['url'] case final String link when link.isNotEmpty) return _download(Uri.parse(link), uri);
      }
    } else if (json['images'] case final List images when images.isNotEmpty && images.first is String) {
      return _decode(images.first as String);
    }
    throw ImageGenerationException(ImageFailure.noImage);
  }

  Uint8List _decode(String b64) {
    // Some servers send a data URL.
    final comma = b64.indexOf(',');
    try {
      return base64Decode(b64.startsWith('data:') && comma >= 0 ? b64.substring(comma + 1) : b64);
    } on FormatException {
      throw ImageGenerationException(ImageFailure.noImage);
    }
  }

  Future<Uint8List> _download(Uri link, Uri server) async {
    // The login goes only to the server it was given for.
    final same = link.host == server.host && link.port == server.port;
    final r = await _send(() => _http.get(link, headers: same ? _headers : const {}));
    if (r.statusCode != 200 || r.bodyBytes.isEmpty) throw ImageGenerationException(ImageFailure.noImage);
    return r.bodyBytes;
  }

  /// Asks the server something harmless, to tell the user whether the
  /// address, the format and the login look right.
  Future<ConnectionResult> test() async {
    final isOpenAi = config.format == ImageServerFormat.openai;
    final Uri uri;
    try {
      uri = _uri(isOpenAi ? '/v1/models' : '/sdapi/v1/options');
    } on ImageGenerationException {
      return const ConnectionResult(false, 'That doesn\'t look like an address.');
    }
    final http.Response r;
    try {
      r = await _send(() => _http.get(uri, headers: _headers)).timeout(const Duration(seconds: 15));
    } on ImageGenerationException {
      return const ConnectionResult(false, 'Couldn\'t reach it. Check the address, the port and that the server is on.');
    } on TimeoutException {
      return const ConnectionResult(false, 'Couldn\'t reach it. Check the address, the port and that the server is on.');
    }
    return switch (r.statusCode) {
      >= 200 && < 300 => const ConnectionResult(true, 'Reached it, and the login (if any) was accepted.'),
      401 || 403 => const ConnectionResult(false, 'Reached it, but it refused the login.'),
      404 when isOpenAi => const ConnectionResult(true, 'Reached it. It doesn\'t list its models, which is fine; try Generate to be sure.'),
      404 => const ConnectionResult(false, 'Reached something, but it isn\'t AUTOMATIC1111 / Forge. Check the address and the format.'),
      final c => ConnectionResult(false, 'Reached it, but it answered $c.'),
    };
  }
}
