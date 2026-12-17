import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'app_version.dart';

/// The GitHub repository that holds the downloads, as `owner/name`, set
/// when a release is built (`--dart-define=CASSETTE_RELEASES=…`). Empty,
/// as in every build so far, turns the check off.
const releasesRepository = String.fromEnvironment('CASSETTE_RELEASES');

/// Builds that don't update themselves. iPhone and iPad have TestFlight.
bool get checksForUpdates => releasesRepository.isNotEmpty && !Platform.isIOS;

class Update {
  const Update(this.version, this.page);
  final String version;

  /// The release's page, with its downloads.
  final Uri page;
}

/// Whether version [a] is later than [b] ("2.10.0" is later than "2.9.1").
/// Anything after `-` or `+` is ignored.
bool isNewer(String a, String b) {
  List<int> parts(String v) => [for (final p in v.split(RegExp(r'[-+]')).first.split('.')) int.tryParse(p) ?? 0];
  final x = parts(a), y = parts(b);
  for (var i = 0; i < x.length || i < y.length; i++) {
    final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
    if (d != 0) return d > 0;
  }
  return false;
}

/// The latest release of [repository] if it's newer than [current], null
/// if this is the latest or there are no releases. Throws when it can't
/// find out. Sends nothing but the request itself.
Future<Update?> findUpdate({required String repository, String current = appVersion, http.Client? client}) async {
  final c = client ?? http.Client();
  try {
    final response = await c.get(
      Uri.https('api.github.com', '/repos/$repository/releases/latest'),
      headers: {'Accept': 'application/vnd.github+json', 'User-Agent': 'Cassette'},
    ).timeout(const Duration(seconds: 20));
    if (response.statusCode == 404) return null;
    if (response.statusCode != 200) throw HttpException('GitHub answered ${response.statusCode}');
    final release = jsonDecode(response.body) as Map<String, Object?>;
    final version = (release['tag_name'] as String).replaceFirst(RegExp('^v'), '');
    if (!isNewer(version, current)) return null;
    // Built from the repository, not taken from the reply: the only page
    // this app ever points people to.
    return Update(version, Uri.https('github.com', '/$repository/releases/latest'));
  } finally {
    if (client == null) c.close();
  }
}
