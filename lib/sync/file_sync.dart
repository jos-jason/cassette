import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../data/file_store.dart';
import '../data/library_repository.dart';
import '../domain/models.dart';
import '../media/metadata/audio_metadata.dart';
import '../sources/abs/abs_downloads.dart' show DownloadProgress, onMobileDataOnly;
import 'engine/backend.dart';
import 'engine/folder_backend.dart';
import 'sync_service.dart' show describeSyncError;

enum FilePhase {
  /// Nothing to send.
  idle,
  hashing,
  sending,

  /// Audio is waiting for Wi-Fi (the setting) or has been paused.
  waiting,

  /// The last try failed; it tries again, less often each time.
  failing,
}

@immutable
class FileSyncStatus {
  const FileSyncStatus({this.phase = FilePhase.idle, this.filesLeft = 0, this.bytesLeft = 0, this.why, this.error, this.retryAt});

  final FilePhase phase;
  final int filesLeft;
  final int bytesLeft;

  /// Why audio waits ("Waiting for Wi-Fi", "Paused").
  final String? why;
  final String? error;
  final DateTime? retryAt;

  @override
  bool operator ==(Object other) =>
      other is FileSyncStatus &&
      other.phase == phase &&
      other.filesLeft == filesLeft &&
      other.bytesLeft == bytesLeft &&
      other.why == why &&
      other.error == error &&
      other.retryAt == retryAt;

  @override
  int get hashCode => Object.hash(phase, filesLeft, bytesLeft, why, error, retryAt);
}

/// Sends this device's audio and pictures to the sync backend and brings
/// the pictures of other devices' books here (plan §3, "Audio and art
/// files"). Files are named by their SHA-256, so the same file is stored
/// once, and a download is checked against it.
///
/// [run] does, in order: hash audio that has no hash yet (a synced change,
/// so other devices know what to ask for), fetch pictures that arrived,
/// then send what the backend doesn't have: pictures first, then audio,
/// smallest first. Audio waits for Wi-Fi when that setting is on, and can
/// be paused. A failure stops the queue and the next try waits longer
/// (30 s up to 15 minutes); "Sync now" tries at once.
///
/// [downloadBook] brings a book's audio from another device on request.
class FileSync {
  FileSync({
    required this.repo,
    required this.store,
    required this.backend,
    this.wifiOnly,
    this.mobileDataOnly = onMobileDataOnly,
    this.excluded,
    this.paused,
    this.prepare,
    DateTime Function()? now,
    this.firstRetry = const Duration(seconds: 30),
    this.maxRetry = const Duration(minutes: 15),
    this.keepUnusedFor = const Duration(days: 90),
  }) : now = now ?? DateTime.now;

  final LibraryRepository repo;
  final FileStore store;
  final SyncBackend backend;

  /// Whether audio waits for Wi-Fi (the downloads setting).
  final bool Function()? wifiOnly;
  final Future<bool> Function() mobileDataOnly;

  /// Books whose audio this device doesn't send.
  final Set<String> Function()? excluded;

  /// Whether sending audio is paused.
  final bool Function()? paused;

  /// Done before talking to the backend: a server's sign-in is checked
  /// here, since a run-out one would look like an empty server.
  final Future<void> Function()? prepare;
  final DateTime Function() now;
  final Duration firstRetry;
  final Duration maxRetry;

  /// How long a file nothing refers to stays in the folder.
  final Duration keepUnusedFor;

  final status = ValueNotifier<FileSyncStatus>(const FileSyncStatus());

  /// Books being downloaded, or whose download stopped, by ID.
  final progress = ValueNotifier<Map<String, DownloadProgress>>(const {});
  final _cancelled = <String>{};

  Future<void>? _running;
  var _again = false;
  var _stop = false;
  var _failures = 0;
  DateTime? _retryAt;
  DateTime? _swept;

  bool get _wifiOnly => wifiOnly?.call() ?? false;

  /// Runs once at a time; a call during a run asks for one more after it.
  /// With [force] (Sync now), a failing queue tries straight away.
  Future<void> run({bool force = false}) {
    if (force) _retryAt = null;
    if (_running case final running?) {
      _again = true;
      return running;
    }
    return _running = _loop().whenComplete(() => _running = null);
  }

  Future<void> _loop() async {
    do {
      _again = false;
      await _runOnce();
    } while (_again && !_stop);
  }

  /// Stops sending (when the folder's changed or the app closes).
  void stop() => _stop = true;

  Future<void> _runOnce() async {
    if (_retryAt case final at? when now().isBefore(at)) return;
    try {
      status.value = const FileSyncStatus(phase: FilePhase.hashing);
      await prepare?.call();
      await _hash();
      await _fetchArt();
      await _send();
      _failures = 0;
      _retryAt = null;
      await _sweep();
    } catch (e) {
      _failures++;
      var wait = firstRetry;
      for (var i = 1; i < _failures && wait < maxRetry; i++) {
        wait *= 2;
      }
      if (wait > maxRetry) wait = maxRetry;
      _retryAt = now().add(wait);
      status.value = FileSyncStatus(
        phase: FilePhase.failing,
        filesLeft: status.value.filesLeft,
        bytesLeft: status.value.bytesLeft,
        error: describeFileError(e),
        retryAt: _retryAt,
      );
    }
  }

  // MARK: Hashing

  Future<void> _hash() async {
    for (final f in await repo.ownFilesHere(hashed: false)) {
      final file = store.audioFile(f);
      try {
        if (file == null || !await file.exists()) continue;
        await repo.setFileHash(f.id, await _hashAway(file.path));
      } on FileSystemException catch (e) {
        debugPrint('Could not hash ${f.fileName}: $e');
      }
    }
  }

  // MARK: Pictures from other devices

  Future<void> _fetchArt() async {
    for (final a in await repo.allArt()) {
      if (a.sha256.isEmpty) continue;
      if (a.localPath != null && await store.artFile(a.localPath!).exists()) continue;
      // The same picture may be here already, under another book.
      String? have;
      for (final ext in const ['jpg', 'png']) {
        if (await store.artFile('${a.sha256}.$ext').exists()) have = '${a.sha256}.$ext';
      }
      if (have != null) {
        await repo.setArtLocalPath(a.bookId, a.kind, have);
        continue;
      }
      if (!await backend.hasFile(a.sha256)) continue;
      await store.artDir.create(recursive: true);
      final part = File('${store.artDir.path}/${a.sha256}.part');
      await backend.downloadFile(a.sha256, part);
      if (await hashOfFile(part) != a.sha256) {
        await part.delete();
        continue; // Not all there yet: the next try fetches it again.
      }
      final head = await part.openRead(0, 16).expand((b) => b).toList();
      final ext = Artwork.sniffMime(Uint8List.fromList(head)) == 'image/png' ? 'png' : 'jpg';
      await part.rename('${store.artDir.path}/${a.sha256}.$ext');
      await repo.setArtLocalPath(a.bookId, a.kind, '${a.sha256}.$ext');
    }
  }

  // MARK: Sending

  Future<void> _send() async {
    final toSend = <_Item>[];
    final seen = <String>{};
    for (final a in await repo.allArt()) {
      final path = a.localPath;
      if (path == null || a.sha256.isEmpty || !seen.add(a.sha256)) continue;
      final file = store.artFile(path);
      if (await file.exists()) toSend.add(_Item(a.sha256, file, await file.length(), audio: false));
    }
    final skip = excluded?.call() ?? const <String>{};
    for (final f in await repo.ownFilesHere(hashed: true)) {
      final sha = f.sha256!;
      if (skip.contains(f.bookId) || !seen.add(sha)) continue;
      final file = store.audioFile(f);
      if (file == null || !await file.exists()) continue;
      final size = await file.length();
      // Changed since it was hashed: sending it would store the wrong
      // bytes under that name. The next hash round deals with it.
      if (f.sizeBytes > 0 && size != f.sizeBytes) continue;
      toSend.add(_Item(sha, file, size, audio: true));
    }
    final missing = <_Item>[];
    for (final i in toSend) {
      if (!await backend.hasFile(i.sha256)) missing.add(i);
    }
    missing.sort((a, b) => a.audio != b.audio ? (a.audio ? 1 : -1) : a.size.compareTo(b.size));

    var left = missing.length, bytes = missing.fold<int>(0, (s, i) => s + i.size);
    void show({String? why}) => status.value = left <= 0
        ? const FileSyncStatus()
        : FileSyncStatus(phase: why == null ? FilePhase.sending : FilePhase.waiting, filesLeft: left, bytesLeft: bytes, why: why);
    show();

    String? waitingFor;
    if (missing.any((i) => i.audio)) {
      if (paused?.call() ?? false) {
        waitingFor = 'Paused';
      } else if (_wifiOnly && await _onMobileData()) {
        waitingFor = 'Waiting for Wi-Fi';
      }
    }
    for (final i in missing) {
      if (i.audio && waitingFor != null) break;
      if (_stop) return;
      var sent = 0;
      try {
        await backend.uploadFile(i.sha256, i.file, cancelled: () => _stop || (i.audio && (paused?.call() ?? false)), onBytes: (n) {
          sent += n;
          status.value = FileSyncStatus(phase: FilePhase.sending, filesLeft: left, bytesLeft: (bytes - sent).clamp(0, bytes));
        });
      } on FileTransferCancelled {
        waitingFor = _stop ? null : 'Paused';
        break;
      }
      left--;
      bytes -= i.size;
      show();
    }
    if (waitingFor != null) show(why: waitingFor);
  }

  Future<bool> _onMobileData() async {
    try {
      return await mobileDataOnly();
    } catch (_) {
      return false; // Can't tell: go ahead.
    }
  }

  // MARK: Clearing out

  /// Deletes files nothing refers to any more, once they've been unused
  /// for [keepUnusedFor] (a device that's been away can still be about
  /// to say it needs one). At most once a day.
  Future<void> _sweep() async {
    final at = now();
    if (_swept != null && at.difference(_swept!) < const Duration(days: 1)) return;
    _swept = at;
    final known = await repo.knownHashes();
    for (final f in await backend.listFiles()) {
      if (!known.contains(f.sha256) && at.difference(f.modified) > keepUnusedFor) await backend.deleteFile(f.sha256);
    }
  }

  /// Bytes the backend holds, for the Sync screen.
  Future<int> spaceUsed() async {
    await prepare?.call();
    return (await backend.listFiles()).fold<int>(0, (s, f) => s + f.size);
  }

  // MARK: Downloading a book's audio

  bool isDownloading(String bookId) {
    final p = progress.value[bookId];
    return p != null && !p.failed;
  }

  void _set(String bookId, DownloadProgress? p) {
    final next = Map.of(progress.value);
    p == null ? next.remove(bookId) : next[bookId] = p;
    progress.value = next;
  }

  /// Whether [book]'s audio can be fetched from the backend now: every
  /// file has a hash and is stored.
  Future<bool> canDownload(Book book) async {
    final files = await repo.getBookFiles(book.id);
    if (files.isEmpty) return false;
    for (final f in files) {
      if (f.sha256 == null || !await backend.hasFile(f.sha256!)) return false;
    }
    return true;
  }

  /// Brings [book]'s audio here. Returns what went wrong in plain words,
  /// or null when it worked. A stopped download carries on from its
  /// `.part` files next time. With [anyNetwork], also on mobile data.
  Future<String?> downloadBook(Book book, {bool anyNetwork = false}) async {
    if (isDownloading(book.id)) return null;
    _cancelled.remove(book.id);
    if (!anyNetwork && _wifiOnly && await _onMobileData()) return 'You\'re on mobile data, and downloads wait for Wi-Fi.';
    final files = await repo.getBookFiles(book.id);
    if (files.isEmpty || files.any((f) => f.sha256 == null)) return _notSent;
    _set(book.id, const DownloadProgress(done: 0, total: 0));
    try {
      await prepare?.call();
      for (final f in files) {
        if (!await backend.hasFile(f.sha256!)) {
          _set(book.id, null);
          return _notSent;
        }
      }
      final total = files.fold<int>(0, (s, f) => s + f.sizeBytes);
      var done = 0;
      final relative = [for (final f in files) store.managedPath(book.id, f.ordinal, f.fileName)];
      for (final (i, f) in files.indexed) {
        final dest = store.managedFile(relative[i]);
        if (await dest.exists() && (f.sizeBytes <= 0 || await dest.length() == f.sizeBytes)) {
          done += f.sizeBytes;
          continue;
        }
        await dest.parent.create(recursive: true);
        final part = File('${dest.path}.part');
        var counted = 0;
        await backend.downloadFile(f.sha256!, part, cancelled: () => _cancelled.contains(book.id), onBytes: (n) {
          counted += n;
          _set(book.id, DownloadProgress(done: done + counted, total: total));
        });
        if (await _hashAway(part.path) != f.sha256) {
          await part.delete();
          throw FileNotComplete(f.fileName);
        }
        await part.rename(dest.path);
        done += f.sizeBytes;
      }
      for (final (i, f) in files.indexed) {
        await repo.updateFileLocation(f.id, relative[i]);
      }
      final b = await repo.getBook(book.id);
      if (b != null && b.audioStatus != AudioStatus.local) await repo.saveBook(b.copyWith(audioStatus: AudioStatus.local));
      _set(book.id, null);
      return null;
    } on FileTransferCancelled {
      await store.deleteBookAudio(book.id);
      _set(book.id, null);
      return null;
    } catch (e) {
      // The parts so far stay, for the next try.
      _set(book.id, null);
      return describeFileError(e);
    }
  }

  static const _notSent = 'This book\'s audio hasn\'t been sent yet. Open Cassette on the device that has it, and it will be.';

  /// Stops a download and throws away what it got.
  void cancel(String bookId) {
    if (isDownloading(bookId)) _cancelled.add(bookId);
  }

  /// Removes a downloaded book's audio from this device, keeping the
  /// book. Only when its files are in the backend, so it can come back.
  Future<bool> removeDownload(Book book) async {
    if (!await canDownload(book)) return false;
    for (final f in await repo.getBookFiles(book.id)) {
      await repo.clearFileLocation(f.id);
    }
    await store.deleteBookAudio(book.id);
    final b = await repo.getBook(book.id);
    if (b != null) await repo.saveBook(b.copyWith(audioStatus: AudioStatus.remoteOnly));
    return true;
  }

  void dispose() {
    _stop = true;
    status.dispose();
    progress.dispose();
  }
}

/// Hashes a file in another isolate, so a big audiobook doesn't hold up
/// the screen. (Top level, so the closure carries only the path.)
Future<String> _hashAway(String path) => Isolate.run(() => hashOfFile(File(path)));

class _Item {
  const _Item(this.sha256, this.file, this.size, {required this.audio});
  final String sha256;
  final File file;
  final int size;
  final bool audio;
}

/// A downloaded file didn't match its hash: not all of it arrived (the
/// folder's provider may still be bringing it).
class FileNotComplete implements Exception {
  const FileNotComplete(this.name);
  final String name;

  @override
  String toString() => '"$name" didn\'t arrive completely. Try again in a moment.';
}

/// A problem with files, in plain words.
String describeFileError(Object e) => switch (e) {
      FileNotComplete() => e.toString(),
      SyncFileMissing() => 'A file hasn\'t arrived yet. Try again in a moment.',
      SyncFolderMissing(:final path) => "Can't find the sync folder at $path. Is it still there? If not, choose it again on the Sync screen.",
      FileSystemException(:final message, :final osError) =>
        osError?.errorCode == 28 ? 'There isn\'t enough space.' : 'Couldn\'t use a file: ${osError?.message ?? message}.',
      // The server's and the network's, in the same words as for sync.
      _ => describeSyncError(e),
    };
