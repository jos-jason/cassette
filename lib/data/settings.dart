import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../domain/sorting.dart';

/// Light/dark appearance. Storage names match the Swift app's `AppAppearance`.
enum AppAppearance { system, light, dark }

/// Per-device preferences. Not synced: speed and skip length are often
/// device-specific (car vs. desk), and the device ID must never be shared.
class Settings {
  Settings(this._prefs);

  final SharedPreferences _prefs;

  static Future<Settings> load() async => Settings(await SharedPreferences.getInstance());

  /// Stable random ID for this install; the sync clock's node ID.
  String get deviceId {
    var id = _prefs.getString(_deviceIdKey);
    if (id == null) {
      // Short is fine: it only breaks ties between identical timestamps.
      id = const Uuid().v4().replaceAll('-', '').substring(0, 12);
      _prefs.setString(_deviceIdKey, id);
    }
    return id;
  }

  BookSortOption get sortOption => BookSortOption.fromStorageName(_prefs.getString(_sortKey));
  set sortOption(BookSortOption v) => _prefs.setString(_sortKey, v.storageName);

  /// The chosen app icon's name (`AppIconChoice`).
  String get appIcon => _prefs.getString(_appIconKey) ?? 'original';
  set appIcon(String v) => _prefs.setString(_appIconKey, v);

  AppAppearance get appearance =>
      AppAppearance.values.asNameMap()[_prefs.getString(_appearanceKey)] ?? AppAppearance.dark;
  set appearance(AppAppearance v) => _prefs.setString(_appearanceKey, v.name);

  /// Seconds skipped by the forward/back buttons (Swift default: 30).
  int get skipSeconds => _prefs.getInt(_skipKey) ?? 30;
  set skipSeconds(int v) => _prefs.setInt(_skipKey, v);

  double get playbackSpeed => _prefs.getDouble(_speedKey) ?? 1.0;
  set playbackSpeed(double v) => _prefs.setDouble(_speedKey, v);

  /// Cassette style on the player: `classic`, `realistic` or `bold`
  /// (the Swift app's `cassetteMode` values).
  String get cassetteStyle => _prefs.getString(_cassetteKey) ?? 'classic';
  set cassetteStyle(String v) => _prefs.setString(_cassetteKey, v);

  bool get showCoverOnCassette => _prefs.getBool(_coverOnCassetteKey) ?? true;
  set showCoverOnCassette(bool v) => _prefs.setBool(_coverOnCassetteKey, v);

  bool get showChapterTicker => _prefs.getBool(_tickerKey) ?? true;
  set showChapterTicker(bool v) => _prefs.setBool(_tickerKey, v);

  /// The plain list instead of cassette spines in the library.
  bool get useSimpleLibrary => _prefs.getBool(_simpleLibraryKey) ?? false;
  set useSimpleLibrary(bool v) => _prefs.setBool(_simpleLibraryKey, v);

  /// How dark (0) or bright (1) spine colors taken from covers are.
  double get colorIntensity => _prefs.getDouble(_intensityKey) ?? 0.5;
  set colorIntensity(double v) => _prefs.setDouble(_intensityKey, v);

  /// Desktop: leave imported audio where it is instead of copying it (D1).
  bool get linkInPlace => _prefs.getBool(_linkKey) ?? false;
  set linkInPlace(bool v) => _prefs.setBool(_linkKey, v);

  /// The Swift app's stored names, when moving its settings over.
  set sortOptionName(String v) => _prefs.setString(_sortKey, v);
  set appearanceName(String v) {
    if (AppAppearance.values.asNameMap().containsKey(v)) _prefs.setString(_appearanceKey, v);
  }

  /// The Swift app's settings were brought over (see `LegacyMigration`).
  bool get legacySettingsCopied => _prefs.getBool(_legacySettingsKey) ?? false;
  set legacySettingsCopied(bool v) => _prefs.setBool(_legacySettingsKey, v);

  /// How many times bringing in the Swift app's library has run.
  int get legacyAttempts => _prefs.getInt(_legacyAttemptsKey) ?? 0;
  set legacyAttempts(int v) => _prefs.setInt(_legacyAttemptsKey, v);

  /// The book loaded in the player, reopened (paused) at launch.
  String? get lastBookId => _prefs.getString(_lastBookKey);
  set lastBookId(String? v) => v == null ? _prefs.remove(_lastBookKey) : _prefs.setString(_lastBookKey, v);

  // Key names match the Swift app's UserDefaults keys where one existed.
  /// The library shown: null for the books on this device, or
  /// `<server id>/<library id>` for an Audiobookshelf library.
  String? get librarySource => _prefs.getString(_sourceKey);
  set librarySource(String? v) => v == null ? _prefs.remove(_sourceKey) : _prefs.setString(_sourceKey, v);

  /// For stores that keep their own keys here (the Audiobookshelf servers).
  SharedPreferences get prefs => _prefs;

  /// Downloads from servers wait for Wi-Fi (or a cable); on by default on
  /// phones, where mobile data costs.
  bool get downloadOnWifiOnly => _prefs.getBool(_wifiOnlyKey) ?? (Platform.isIOS || Platform.isAndroid);
  set downloadOnWifiOnly(bool v) => _prefs.setBool(_wifiOnlyKey, v);

  /// The folder this device syncs through, or null when it doesn't sync.
  String? get syncFolder => _prefs.getString(_syncFolderKey);
  set syncFolder(String? v) => v == null ? _prefs.remove(_syncFolderKey) : _prefs.setString(_syncFolderKey, v);

  /// What the system needs to give the app the sync folder back after a
  /// restart (iOS, macOS), and the name to show for it.
  String? get syncFolderBookmark => _prefs.getString(_syncFolderBookmarkKey);
  set syncFolderBookmark(String? v) => v == null ? _prefs.remove(_syncFolderBookmarkKey) : _prefs.setString(_syncFolderBookmarkKey, v);
  String? get syncFolderName => _prefs.getString(_syncFolderNameKey);
  set syncFolderName(String? v) => v == null ? _prefs.remove(_syncFolderNameKey) : _prefs.setString(_syncFolderNameKey, v);

  /// The Cassette server account this device syncs with (JSON, no
  /// secrets), or null.
  Object? get serverAccount {
    final s = _prefs.getString(_serverAccountKey);
    if (s == null) return null;
    try {
      return jsonDecode(s);
    } on FormatException {
      return null;
    }
  }

  set serverAccount(Object? v) => v == null ? _prefs.remove(_serverAccountKey) : _prefs.setString(_serverAccountKey, jsonEncode(v));

  /// How box art is made: `gemini`, `cassette` (the sync server) or
  /// `custom` (the server below); null picks the first that works.
  /// Whether to ask GitHub for a newer version at launch.
  bool get checkForUpdates => _prefs.getBool('check_for_updates') ?? true;
  set checkForUpdates(bool value) => _prefs.setBool('check_for_updates', value);

  String? get imageProvider => _prefs.getString('image_provider');
  set imageProvider(String? v) => v == null ? _prefs.remove('image_provider') : _prefs.setString('image_provider', v);

  /// The user's own image server (JSON, no secrets), or null.
  Object? get customImageServer {
    final s = _prefs.getString('image_custom_server');
    if (s == null) return null;
    try {
      return jsonDecode(s);
    } on FormatException {
      return null;
    }
  }

  set customImageServer(Object? v) => v == null ? _prefs.remove('image_custom_server') : _prefs.setString('image_custom_server', jsonEncode(v));

  /// What the other devices call this one ("from your iPhone"), or null
  /// for the kind of device it is.
  String? get deviceName => _prefs.getString(_deviceNameKey);
  set deviceName(String? v) => v == null ? _prefs.remove(_deviceNameKey) : _prefs.setString(_deviceNameKey, v);

  DateTime? get lastSynced => switch (_prefs.getInt(_lastSyncedKey)) {
        final ms? => DateTime.fromMillisecondsSinceEpoch(ms),
        null => null,
      };
  set lastSynced(DateTime? v) => v == null ? _prefs.remove(_lastSyncedKey) : _prefs.setInt(_lastSyncedKey, v.millisecondsSinceEpoch);

  /// Books whose audio this device doesn't send to the sync folder.
  Set<String> get noUploadBooks => (_prefs.getStringList(_noUploadKey) ?? const []).toSet();
  set noUploadBooks(Set<String> v) => _prefs.setStringList(_noUploadKey, v.toList());

  /// Sending audio to the sync folder is paused.
  bool get uploadsPaused => _prefs.getBool(_uploadsPausedKey) ?? false;
  set uploadsPaused(bool v) => _prefs.setBool(_uploadsPausedKey, v);

  /// This device was offline for longer than deletions are kept, so
  /// something deleted elsewhere may have come back. Cleared when read.
  bool get awayTooLong => _prefs.getBool(_awayKey) ?? false;
  set awayTooLong(bool v) => _prefs.setBool(_awayKey, v);

  static const _noUploadKey = 'no_upload_books';
  static const _uploadsPausedKey = 'uploads_paused';
  static const _awayKey = 'away_too_long';
  static const _syncFolderKey = 'sync_folder';
  /// The library shows only books whose audio is on this device.
  bool get onlyDownloaded => _prefs.getBool(_onlyDownloadedKey) ?? false;
  set onlyDownloaded(bool v) => _prefs.setBool(_onlyDownloadedKey, v);

  static const _onlyDownloadedKey = 'only_downloaded';
  static const _syncFolderBookmarkKey = 'sync_folder_bookmark';
  static const _syncFolderNameKey = 'sync_folder_name';
  static const _serverAccountKey = 'sync_server';
  static const _deviceNameKey = 'device_name';
  static const _lastSyncedKey = 'last_synced';
  static const _wifiOnlyKey = 'download_wifi_only';
  static const _sourceKey = 'library_source';
  static const _deviceIdKey = 'device_id';
  static const _legacySettingsKey = 'legacy_settings_copied';
  static const _legacyAttemptsKey = 'legacy_attempts';
  static const _sortKey = 'casset_sort_preference';
  static const _appIconKey = 'app_icon';
  static const _appearanceKey = 'appAppearance';
  static const _skipKey = 'skipDuration';
  static const _speedKey = 'playbackSpeed';
  static const _lastBookKey = 'last_book_id';
  static const _linkKey = 'link_in_place';
  static const _cassetteKey = 'cassetteMode';
  static const _coverOnCassetteKey = 'showCoverOnCassette';
  static const _tickerKey = 'showChapterTicker';
  static const _simpleLibraryKey = 'useSimpleLibrary';
  static const _intensityKey = 'colorIntensity';
}
