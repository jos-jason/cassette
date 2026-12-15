import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Why a picture couldn't be made, in words fit for the screen.
enum ImageFailure { noKey, badKey, quota, blocked, noImage, network, other }

class ImageGenerationException implements Exception {
  ImageGenerationException(this.failure, [this.detail]);
  final ImageFailure failure;
  final String? detail;

  String get message => switch (failure) {
        ImageFailure.noKey => 'Add your Gemini key first.',
        ImageFailure.badKey => 'Google didn\'t accept the key. Check it in the box art settings.',
        ImageFailure.quota => 'Google says the key is out of quota, or is being used too fast. Try again later.',
        ImageFailure.blocked => 'Google wouldn\'t make a picture from that prompt. Try different words.',
        ImageFailure.noImage => 'Google replied without a picture. Try again.',
        ImageFailure.network => 'Couldn\'t reach Google. Check the connection and try again.',
        ImageFailure.other => detail == null ? 'Something went wrong making the picture.' : 'Something went wrong: $detail',
      };

  @override
  String toString() => message;
}

/// Makes a picture from a prompt with Google's Gemini image model, using
/// the user's own key. The widest shape the model offers is asked for; the
/// caller crops it to the box-art shape.
class GeminiImageService {
  GeminiImageService({http.Client? client, this.timeout = const Duration(seconds: 120), Uri? baseUrl})
      : _http = client ?? http.Client(),
        _base = baseUrl ?? Uri.parse('https://generativelanguage.googleapis.com/v1beta');

  static const model = 'gemini-3.1-flash-image';
  static const aspectRatio = '8:1';

  final http.Client _http;
  final Uri _base;
  final Duration timeout;

  /// The request body, for tests and for reading.
  static Map<String, Object?> requestBody(String prompt) => {
        'contents': [
          {
            'parts': [
              {'text': prompt},
            ],
          },
        ],
        'generationConfig': {
          'responseModalities': ['IMAGE'],
          'imageConfig': {'aspectRatio': aspectRatio},
        },
      };

  /// The picture's bytes (PNG or JPEG), as Google sent them.
  Future<Uint8List> generate({required String apiKey, required String prompt}) async {
    if (apiKey.trim().isEmpty) throw ImageGenerationException(ImageFailure.noKey);
    final http.Response response;
    try {
      response = await _http
          .post(
            Uri.parse('$_base/models/$model:generateContent'),
            headers: {'content-type': 'application/json', 'x-goog-api-key': apiKey.trim()},
            body: jsonEncode(requestBody(prompt)),
          )
          .timeout(timeout);
    } on SocketException {
      throw ImageGenerationException(ImageFailure.network);
    } on TimeoutException {
      throw ImageGenerationException(ImageFailure.network);
    } on http.ClientException {
      throw ImageGenerationException(ImageFailure.network);
    }

    Object? json;
    try {
      json = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      json = null;
    }
    final map = json is Map<String, dynamic> ? json : const <String, dynamic>{};

    if (response.statusCode != 200) {
      final error = map['error'];
      final message = error is Map ? error['message'] as String? : null;
      final status = error is Map ? error['status'] as String? : null;
      if (response.statusCode == 401 || response.statusCode == 403 || (response.statusCode == 400 && (message ?? '').contains('API key'))) {
        throw ImageGenerationException(ImageFailure.badKey);
      }
      if (response.statusCode == 429 || status == 'RESOURCE_EXHAUSTED') throw ImageGenerationException(ImageFailure.quota);
      throw ImageGenerationException(ImageFailure.other, message ?? 'HTTP ${response.statusCode}');
    }

    final feedback = map['promptFeedback'];
    if (feedback is Map && feedback['blockReason'] != null) throw ImageGenerationException(ImageFailure.blocked);
    final candidates = map['candidates'];
    if (candidates is List) {
      for (final c in candidates) {
        if (c is! Map) continue;
        final parts = (c['content'] as Map?)?['parts'];
        if (parts is List) {
          for (final part in parts) {
            // The REST reply spells it inlineData; accept the snake_case form too.
            final data = part is Map ? (part['inlineData'] ?? part['inline_data']) : null;
            final b64 = data is Map ? data['data'] as String? : null;
            if (b64 != null && b64.isNotEmpty) {
              try {
                return base64Decode(b64);
              } on FormatException {
                throw ImageGenerationException(ImageFailure.noImage);
              }
            }
          }
        }
      }
      final reason = candidates.whereType<Map>().map((c) => c['finishReason']).firstWhere((r) => r != null, orElse: () => null);
      if (reason is String && (reason.contains('SAFETY') || reason == 'PROHIBITED_CONTENT' || reason == 'BLOCKLIST')) {
        throw ImageGenerationException(ImageFailure.blocked);
      }
    }
    throw ImageGenerationException(ImageFailure.noImage);
  }
}
