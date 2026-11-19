import 'dart:io';

import 'package:cassette/data/database.dart';
import 'package:cassette/data/file_store.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/sources/abs/abs_client.dart';
import 'package:cassette/sources/abs/abs_downloads.dart';
import 'package:cassette/sources/abs/abs_models.dart';
import 'package:cassette/sources/abs/abs_playback.dart';
import 'package:cassette/sources/abs/server_details.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

AbsBook absBook({String title = 'Two Tides', String author = 'Ada Tester', String series = 'Lighthouse Keepers', String number = '2', Duration duration = const Duration(minutes: 10)}) => AbsBook(
      id: 'item',
      libraryId: 'lib',
      title: title,
      author: author,
      series: series,
      seriesNumber: number,
      genres: const ['Fiction'],
      duration: duration,
      addedAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    );

void main() {
  Book fromServer(AbsBook b) => Book(
        id: 'b',
        title: b.title,
        author: b.author,
        series: b.series,
        bookNumber: b.seriesNumber,
        genre: 'Fiction',
        duration: b.duration,
        dateAdded: DateTime.utc(2026),
        lastInteracted: DateTime.utc(2026),
        audioStatus: AudioStatus.remoteOnly,
        serverId: 's',
        serverItemId: 'item',
        serverDetails: encodeServerDetails(detailsFromServer(b)),
      );

  test('nothing is edited until a field differs from the server\'s', () {
    final book = fromServer(absBook());
    expect(editedFields(book), isEmpty);
    expect(editedFields(book.copyWith(title: 'My Title', series: 'Mine')), {ServerField.title, ServerField.series});
    expect(editedFields(book.copyWith(serverDetails: () => null)), isEmpty, reason: 'no server values kept: nothing to compare');
  });

  test('unedited fields follow the server; edited ones stay', () {
    final edited = fromServer(absBook()).copyWith(title: 'My Title');
    final after = followServer(edited, absBook(title: 'Two Tides (Revised)', author: 'A. Tester', duration: const Duration(minutes: 11)));
    expect(after.title, 'My Title');
    expect(after.author, 'A. Tester');
    expect(after.duration, const Duration(minutes: 11));
    // Still counts as edited against the server's new title.
    expect(editedFields(after), {ServerField.title});
    // And Reset brings back the server's newest.
    final reset = resetToServer(after);
    expect((reset.title, reset.author), ('Two Tides (Revised)', 'A. Tester'));
    expect(editedFields(reset), isEmpty);
  });

  test('a downloaded book keeps the length of its files', () {
    final downloaded = fromServer(absBook()).copyWith(audioStatus: AudioStatus.local, duration: const Duration(minutes: 9));
    expect(followServer(downloaded, absBook(duration: const Duration(minutes: 11))).duration, const Duration(minutes: 9));
  });

  test('a book from before server values were kept takes them without changing what it shows', () {
    final old = fromServer(absBook()).copyWith(title: 'Renamed long ago', serverDetails: () => null);
    final after = followServer(old, absBook(title: 'Server title'));
    expect(after.title, 'Renamed long ago');
    expect(editedFields(after), {ServerField.title});
  });

  test('a shelf refresh updates only the books started from that server', () async {
    final db = CassetteDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db, SyncClock('t'));
    await repo.saveBook(fromServer(absBook()));
    await repo.saveBook(Book(id: 'other', title: 'Other', dateAdded: DateTime.utc(2026), lastInteracted: DateTime.utc(2026), serverId: 'elsewhere', serverItemId: 'item'));
    expect(await followServerBooks(repo, 's', [absBook(author: 'New Author')]), 1);
    expect((await repo.getBook('b'))!.author, 'New Author');
    expect((await repo.getBook('other'))!.author, '');
    expect(await followServerBooks(repo, 's', [absBook(author: 'New Author')]), 0, reason: 'nothing new');
  });

  test('on mobile data with Wi-Fi only, a download waits unless asked to go anyway', () async {
    final tmp = await Directory.systemTemp.createTemp('wifi');
    addTearDown(() => tmp.delete(recursive: true));
    final db = CassetteDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db, SyncClock('t'));
    final book = fromServer(absBook());
    await repo.saveBook(book);
    var asked = 0;
    final downloads = AbsDownloads(
      repo: repo,
      store: FileStore(Directory(p.join(tmp.path, 'app'))),
      client: (_) async {
        asked++;
        throw const AbsUnreachableException('off');
      },
      wifiOnly: () => true,
      mobileDataOnly: () async => true,
    );
    await downloads.download(book);
    expect(downloads.lastError['b'], isA<AbsWaitingForWifi>());
    expect(asked, 0, reason: 'didn\'t start');
    await downloads.download(book, anyNetwork: true);
    expect(asked, 1);
  });
}
