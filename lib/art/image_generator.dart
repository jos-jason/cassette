import 'dart:typed_data';

/// Why a picture couldn't be made, in words fit for the screen.
enum ImageFailure {
  noKey,
  badKey,
  quota,
  blocked,
  noImage,
  network,
  other,
  // A server in between: the sync server or the user's own.
  unreachable,
  signedOut,
  notSetUp,
  tooMany,
  makerLogin,
  wrongServer,
}

class ImageGenerationException implements Exception {
  ImageGenerationException(this.failure, [this.detail]);
  final ImageFailure failure;
  final String? detail;

  String get message => switch (failure) {
        ImageFailure.noKey => 'Add your Gemini key first.',
        ImageFailure.badKey => 'Google didn\'t accept the key. Check it in the box art settings.',
        ImageFailure.quota => 'The image maker says it is out of quota or busy. Try again later.',
        ImageFailure.blocked => 'The image maker wouldn\'t make a picture from that prompt. Try different words.',
        ImageFailure.noImage => 'The image maker replied without a picture. Try again.',
        ImageFailure.network => 'Couldn\'t reach the image maker. Check the connection and try again.',
        ImageFailure.unreachable => 'The server couldn\'t reach the image maker. Check that it is running.',
        ImageFailure.signedOut => 'Sign in to your Cassette server again in Sync, then try again.',
        ImageFailure.notSetUp => 'The server isn\'t set up to make box art. See the server guide, or choose another way in the box art settings.',
        ImageFailure.tooMany => 'Too many pictures just now. Wait a minute and try again.',
        ImageFailure.makerLogin => 'The image maker refused the login. Check it in the box art settings, or on the server.',
        ImageFailure.wrongServer => 'That address answered, but not like an image server of the chosen kind. Check the address and the format.',
        ImageFailure.other => detail == null ? 'Something went wrong making the picture.' : 'Something went wrong: $detail',
      };

  @override
  String toString() => message;
}

/// Something that makes a picture from a prompt: Gemini with a key on
/// this device, the sync server, or the user's own server. The picture
/// comes back as the maker sent it, to be cropped to the box shape.
abstract class ImageGenerator {
  Future<Uint8List> generate(String prompt);
}
