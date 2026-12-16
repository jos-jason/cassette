import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../sync/pocketbase/pb_account.dart';
import '../sync/pocketbase/pb_client.dart';
import '../sync/pocketbase/pocketbase_backend.dart';
import 'image_generator.dart';

/// Makes pictures through the Cassette server this device syncs with
/// (`server/pb_hooks/box_art.pb.js`), using the same sign-in.
class CassetteServerGenerator implements ImageGenerator {
  CassetteServerGenerator(this.session);
  final PbSession session;

  static const wait = Duration(minutes: 4);

  @override
  Future<Uint8List> generate(String prompt) async {
    try {
      await session.prepare();
      final r = await session.pb.json('POST', '/api/cassette/box-art', body: {'prompt': prompt}, timeout: wait);
      final image = r['image'];
      if (image is! String || image.isEmpty) throw ImageGenerationException(ImageFailure.noImage);
      try {
        return base64Decode(image);
      } on FormatException {
        throw ImageGenerationException(ImageFailure.noImage);
      }
    } on SignInNeeded {
      throw ImageGenerationException(ImageFailure.signedOut);
    } on ServerProblem {
      throw ImageGenerationException(ImageFailure.wrongServer);
    } on PbException catch (e) {
      throw _fromServer(e);
    } on SocketException {
      throw ImageGenerationException(ImageFailure.network);
    } on TimeoutException {
      throw ImageGenerationException(ImageFailure.network);
    } on http.ClientException {
      throw ImageGenerationException(ImageFailure.network);
    }
  }

  ImageGenerationException _fromServer(PbException e) {
    Object? json;
    try {
      json = jsonDecode(e.body);
    } on FormatException {
      json = null;
    }
    final code = json is Map ? json['code'] : null;
    final message = json is Map ? json['message'] as String? : null;
    final failure = switch (code) {
      'not_set_up' => ImageFailure.notSetUp,
      'too_many' => ImageFailure.tooMany,
      'maker_login' => ImageFailure.makerLogin,
      'maker_quota' => ImageFailure.quota,
      'blocked' => ImageFailure.blocked,
      'unreachable' => ImageFailure.unreachable,
      'no_image' => ImageFailure.noImage,
      _ => switch (e.status) {
          401 || 403 => ImageFailure.signedOut,
          404 || 501 => ImageFailure.notSetUp,
          429 => ImageFailure.tooMany,
          _ => ImageFailure.other,
        },
    };
    return ImageGenerationException(failure, failure == ImageFailure.other ? (message ?? 'HTTP ${e.status}') : null);
  }
}

/// Whether the server this session is for can make box art.
Future<bool> serverMakesBoxArt(PbSession session) async {
  try {
    final info = await session.pb.json('GET', '/api/cassette/info', timeout: const Duration(seconds: 15));
    return info['boxArt'] == true;
  } catch (_) {
    return false;
  }
}
