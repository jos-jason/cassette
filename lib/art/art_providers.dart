import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'gemini_image_service.dart';
import 'image_key_vault.dart';

/// The keychain; replaced with [MemoryImageKeyVault] in tests.
final imageKeyVaultProvider = Provider<ImageKeyVault>((ref) => SecureImageKeyVault());

/// The saved Gemini key, or null. Invalidate after changing it.
final geminiKeyProvider = FutureProvider<String?>((ref) => ref.watch(imageKeyVaultProvider).read());

/// Replaced with one on a fake HTTP client in tests.
final geminiImageServiceProvider = Provider<GeminiImageService>((ref) => GeminiImageService());

/// A starting prompt for a book's box art, from what is known about it.
String defaultBoxArtPrompt({required String title, String author = '', String genre = ''}) {
  final by = author.trim().isEmpty ? '' : ' by $author';
  final kind = genre.trim().isEmpty ? '' : ', a $genre audiobook';
  return 'A wide, panoramic illustration to decorate the box of a cassette tape for "$title"$by$kind. '
      'Rich scenery that suits the story, no text, no letters, no borders, with the main subject near the middle.';
}
