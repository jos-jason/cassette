import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import '../sync/sync_providers.dart';
import 'cassette_server_generator.dart';
import 'custom_image_server.dart';
import 'gemini_image_service.dart';
import 'image_generator.dart';
import 'image_key_vault.dart';

/// The keychain; replaced with [MemoryImageKeyVault] in tests.
final imageKeyVaultProvider = Provider<ImageKeyVault>((ref) => SecureImageKeyVault());

/// The saved Gemini key, or null. Invalidate after changing it.
final geminiKeyProvider = FutureProvider<String?>((ref) => ref.watch(imageKeyVaultProvider).read());

/// The saved token or password for the user's own server, or null.
final customSecretProvider = FutureProvider<String?>((ref) => ref.watch(imageKeyVaultProvider).readCustom());

/// Replaced with one on a fake HTTP client in tests.
final geminiImageServiceProvider = Provider<GeminiImageService>((ref) => GeminiImageService());

/// How box art is made. [auto] uses the first of the sync server, then
/// the Gemini key on this device, that works.
enum ImageProviderChoice {
  auto('Automatic'),
  gemini('Google Gemini, with a key on this device'),
  cassette('My Cassette server'),
  custom('My own image server');

  const ImageProviderChoice(this.label);
  final String label;
}

class ImageProviderNotifier extends Notifier<ImageProviderChoice> {
  @override
  ImageProviderChoice build() => switch (ref.watch(settingsProvider).imageProvider) {
        'gemini' => ImageProviderChoice.gemini,
        'cassette' => ImageProviderChoice.cassette,
        'custom' => ImageProviderChoice.custom,
        _ => ImageProviderChoice.auto,
      };

  void set(ImageProviderChoice v) {
    ref.read(settingsProvider).imageProvider = v == ImageProviderChoice.auto ? null : v.name;
    state = v;
  }
}

final imageProviderProvider = NotifierProvider<ImageProviderNotifier, ImageProviderChoice>(ImageProviderNotifier.new);

class CustomImageConfigNotifier extends Notifier<CustomImageConfig?> {
  @override
  CustomImageConfig? build() => CustomImageConfig.fromJson(ref.watch(settingsProvider).customImageServer);

  void set(CustomImageConfig? v) {
    ref.read(settingsProvider).customImageServer = v?.toJson();
    state = v;
  }
}

final customImageConfigProvider = NotifierProvider<CustomImageConfigNotifier, CustomImageConfig?>(CustomImageConfigNotifier.new);

/// Whether the sync server this device signs in to can make box art;
/// false when there isn't one.
final syncServerMakesBoxArtProvider = FutureProvider<bool>((ref) async {
  final session = ref.watch(pbSessionProvider);
  return session != null && await serverMakesBoxArt(session);
});

/// What box art will be made with right now.
class ActiveImageMaker {
  const ActiveImageMaker(this.kind, this.generator);
  final ImageProviderChoice kind;
  final ImageGenerator generator;

  String get description => switch (kind) {
        ImageProviderChoice.cassette => 'Made by your Cassette server.',
        ImageProviderChoice.custom => 'Made by your own image server.',
        _ => 'Made by Google Gemini, with your own key.',
      };
}

/// The maker the choice and what is set up add up to, or null when
/// nothing is ready.
final activeImageMakerProvider = FutureProvider<ActiveImageMaker?>((ref) async {
  final choice = ref.watch(imageProviderProvider);
  final key = await ref.watch(geminiKeyProvider.future);
  final secret = await ref.watch(customSecretProvider.future);
  final custom = ref.watch(customImageConfigProvider);
  final session = ref.watch(pbSessionProvider);

  ActiveImageMaker? gemini() => (key ?? '').isEmpty ? null : ActiveImageMaker(ImageProviderChoice.gemini, GeminiGenerator(ref.read(geminiImageServiceProvider), key!));
  ActiveImageMaker? cassette() => session == null ? null : ActiveImageMaker(ImageProviderChoice.cassette, CassetteServerGenerator(session));
  ActiveImageMaker? own() => custom == null ? null : ActiveImageMaker(ImageProviderChoice.custom, CustomImageGenerator(custom, secret: secret));

  switch (choice) {
    case ImageProviderChoice.gemini:
      return gemini();
    case ImageProviderChoice.cassette:
      return cassette();
    case ImageProviderChoice.custom:
      return own();
    case ImageProviderChoice.auto:
      if (session != null && await ref.watch(syncServerMakesBoxArtProvider.future)) return cassette();
      return gemini();
  }
});

/// A starting prompt for a book's box art, from what is known about it.
String defaultBoxArtPrompt({required String title, String author = '', String genre = ''}) {
  final by = author.trim().isEmpty ? '' : ' by $author';
  final kind = genre.trim().isEmpty ? '' : ', a $genre audiobook';
  return 'A wide, panoramic illustration to decorate the box of a cassette tape for "$title"$by$kind. '
      'Rich scenery that suits the story, no text, no letters, no borders, with the main subject near the middle.';
}
