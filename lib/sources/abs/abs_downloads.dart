import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

import '../../data/file_store.dart';
import '../../data/library_repository.dart';
import '../../domain/models.dart';
import 'abs_client.dart';

/// The device is only on mobile data, and downloads wait for Wi-Fi.
class AbsWaitingForWifi extends AbsException {
  const AbsWaitingForWifi() : super('You\'re on mobile data, and downloads wait for Wi-Fi.');
}

/// Whether the only connection is mobile data (no Wi-Fi, no cable).
Future<bool> onMobileDataOnly() async {
  final r = await Connectivity().checkConnectivity();
  return r.contains(ConnectivityResult.mobile) && !r.any((c) => c == ConnectivityResult.wifi || c == ConnectivityResult.ethernet);
}

/// How a book's download is going.
class DownloadProgress {
  const DownloadProgress({required this.done, required this.total, this.error});
  final int done;
  final int total;

  /// Why it stopped, when it did; the files so far are kept, and trying
  /// again carries on from them.
  final Object? error;

  double? get fraction => total <= 0 ? null : (done / total).clamp(0, 1);
  bool get failed => error != null;
}

/// Downloads books from their Audiobookshelf servers into the library
/// folder, so they play without a connection. Each file is written to a
/// `.part` file first and renamed when complete; an interrupted download
/// carries on from where it stopped (the server takes range requests).
class AbsDownloads {
  AbsDownloads({required this.repo, required this.store, required this.client, this.wifiOnly, this.mobileDataOnly = onMobileDataOnly});

  final LibraryRepository repo;
  final FileStore store;
  final Future<AbsClient> Function(String serverId) client;

  /// Whether downloads wait for Wi-Fi (the setting); null: never.
  final bool Function()? wifiOnly;
  final Future<bool> Function() mobileDataOnly;

  /// Books downloading, or whose download stopped with an error, by ID.
  final progress = ValueNotifier<Map<String, DownloadProgress>>(const {});
  final _cancelled = <String>{};

  /// Why the last download of a book was refused (the server said no), for
  /// the message; it isn't shown as a stopped download.
  final lastError = <String, Object>{};

  bool isRunning(String bookId) {
    final p = progress.value[bookId];
    return p != null && !p.failed;
  }

  void _set(String bookId, DownloadProgress? p) {
    final next = Map.of(progress.value);
    p == null ? next.remove(bookId) : next[bookId] = p;
    progress.value = next;
  }

  /// Downloads [book]'s files. Returns when it's done, stopped or failed
  /// (the error is also kept in [progress]). With [anyNetwork], also on
  /// mobile data when downloads otherwise wait for Wi-Fi.
  Future<void> download(Book book, {bool anyNetwork = false}) async {
    if (!book.isFromServer || isRunning(book.id)) return;
    _cancelled.remove(book.id);
    lastError.remove(book.id);
    if (!anyNetwork && (wifiOnly?.call() ?? false)) {
      try {
        if (await mobileDataOnly()) {
          lastError[book.id] = const AbsWaitingForWifi();
          return;
        }
      } catch (_) {} // can't tell: go ahead
    }
    _set(book.id, const DownloadProgress(done: 0, total: 0));
    try {
      final c = await client(book.serverId!);
      // The server decides (its owner may have changed what's allowed).
      final files = await c.audioFiles(book.serverItemId!);
      if (files.isEmpty) throw const AbsException('The server has no audio for this book.');
      final total = files.fold<int>(0, (s, f) => s + f.size);
      var done = 0;
      final relative = [for (final (i, f) in files.indexed) store.managedPath(book.id, i, f.fileName)];
      for (final r in relative) {
        final dest = store.managedFile(r), part = File('${dest.path}.part');
        done += await dest.exists() ? await dest.length() : (await part.exists() ? await part.length() : 0);
      }
      await _setStatus(book.id, AudioStatus.downloading);
      _set(book.id, DownloadProgress(done: done, total: total));

      for (final (i, f) in files.indexed) {
        final dest = store.managedFile(relative[i]);
        if (await dest.exists() && (f.size <= 0 || await dest.length() == f.size)) continue;
        final part = File('${dest.path}.part');
        await c.downloadFile(book.serverItemId!, f.ino, part, cancelled: () => _cancelled.contains(book.id), onBytes: (n) {
          done += n;
          _set(book.id, DownloadProgress(done: done, total: total));
        });
        if (f.size > 0 && await part.length() != f.size) throw AbsException('"${f.fileName}" didn\'t download completely. Try again.');
        await part.rename(dest.path);
      }

      final previous = await repo.getBookFiles(book.id);
      await repo.saveBookFiles(book.id, [
        for (final (i, f) in files.indexed)
          BookFile(
            id: previous.length == files.length ? previous[i].id : LibraryRepository.newId(),
            bookId: book.id,
            ordinal: i,
            fileName: f.fileName,
            title: files.length > 1 ? f.fileName.replaceAll(RegExp(r'\.[^.]+$'), '') : '',
            sizeBytes: f.size,
            duration: f.duration,
            localPath: relative[i],
          ),
      ]);
      await _setStatus(book.id, AudioStatus.local);
      _set(book.id, null);
    } on AbsDownloadCancelled {
      await _discard(book.id);
      _set(book.id, null);
    } catch (e) {
      // The parts so far are kept for the next try. A refusal isn't a
      // stopped download: nothing to carry on.
      await _setStatus(book.id, AudioStatus.remoteOnly);
      final refused = e is AbsException && e is! AbsUnreachableException;
      _set(book.id, DownloadProgress(done: progress.value[book.id]?.done ?? 0, total: progress.value[book.id]?.total ?? 0, error: e));
      if (refused) lastError[book.id] = e;
      if (refused) _set(book.id, null);
    }
  }

  /// Stops a download and throws away what it got.
  void cancel(String bookId) {
    if (isRunning(bookId)) {
      _cancelled.add(bookId);
    } else {
      _set(bookId, null);
    }
  }

  /// Deletes a book's downloaded files; it streams again.
  Future<void> remove(Book book) async {
    cancel(book.id);
    await _discard(book.id);
    _set(book.id, null);
  }

  Future<void> _discard(String bookId) async {
    await store.deleteBookAudio(bookId);
    await repo.saveBookFiles(bookId, const []);
    await _setStatus(bookId, AudioStatus.remoteOnly);
  }

  Future<void> _setStatus(String bookId, AudioStatus status) async {
    final b = await repo.getBook(bookId);
    if (b != null && b.audioStatus != status) await repo.saveBook(b.copyWith(audioStatus: status));
  }

  /// Bytes downloaded from each server (by server ID), for Settings.
  static Future<Map<String, int>> usedSpace(LibraryRepository repo) async {
    final books = await repo.watchBooks().first;
    final out = <String, int>{};
    for (final b in books) {
      if (!b.isFromServer || b.audioStatus != AudioStatus.local) continue;
      final files = await repo.getBookFiles(b.id);
      out[b.serverId!] = (out[b.serverId!] ?? 0) + files.fold<int>(0, (s, f) => s + f.sizeBytes);
    }
    return out;
  }
}
