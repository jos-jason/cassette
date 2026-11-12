import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cassette/media/byte_source.dart';
import 'package:cassette/media/metadata/metadata.dart';
import 'package:flutter_test/flutter_test.dart';

// MARK: Byte helpers

List<int> u16(int v) => [v >> 8 & 0xFF, v & 0xFF];
List<int> u32(int v) => [v >> 24 & 0xFF, v >> 16 & 0xFF, v >> 8 & 0xFF, v & 0xFF];
List<int> box(String type, List<int> payload) => [...u32(8 + payload.length), ...latin1.encode(type), ...payload];
ByteSource src(List<int> bytes) => MemoryByteSource(Uint8List.fromList(bytes));

final jpeg = [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4];
final png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 9, 9];

// MARK: MP4 builder

List<int> data(int type, List<int> value) => box('data', [...u32(type), ...u32(0), ...value]);
List<int> item(String key, int type, List<int> value) => box(key, data(type, value));
List<int> textItem(String key, String value) => item(key, 1, utf8.encode(value));

List<int> mp4({List<List<int>> items = const [], List<List<int>> udtaExtra = const [], bool metaFullBox = true}) {
  final ilst = box('ilst', [for (final i in items) ...i]);
  final meta = box('meta', [if (metaFullBox) ...u32(0), ...box('hdlr', List.filled(25, 0)), ...ilst]);
  final moov = box('moov', box('udta', [...meta, for (final b in udtaExtra) ...b]));
  return [...box('ftyp', [...latin1.encode('M4A '), ...u32(0)]), ...box('mdat', List.filled(32, 0)), ...moov];
}

// MARK: ID3 builder

List<int> syncsafe(int v) => [v >> 21 & 0x7F, v >> 14 & 0x7F, v >> 7 & 0x7F, v & 0x7F];
List<int> frame(int major, String id, List<int> body) =>
    [...latin1.encode(id), ...(major == 4 ? syncsafe(body.length) : u32(body.length)), 0, 0, ...body];
List<int> text(int major, String id, String value, {int encoding = 0}) => frame(major, id, [
      encoding,
      ...switch (encoding) {
        0 => latin1.encode(value),
        1 => [0xFF, 0xFE, for (final u in value.codeUnits) ...[u & 0xFF, u >> 8]],
        _ => utf8.encode(value),
      },
    ]);
List<int> apic(int major, int pictureType, String mime, List<int> image, {String description = ''}) =>
    frame(major, 'APIC', [0, ...latin1.encode(mime), 0, pictureType, ...latin1.encode(description), 0, ...image]);
List<int> comm(int major, String description, String value) =>
    frame(major, 'COMM', [3, ...latin1.encode('eng'), ...utf8.encode(description), 0, ...utf8.encode(value)]);
List<int> id3(int major, List<List<int>> frames) {
  final body = [for (final f in frames) ...f, ...List.filled(16, 0)];
  return [...latin1.encode('ID3'), major, 0, 0, ...syncsafe(body.length), ...body, 0xFF, 0xFB, 0x90, 0];
}

void main() {
  group('MP4 tags', () {
    test('iTunes items, track and disc, JPEG cover', () async {
      final m = await readMetadataFrom(src(mp4(items: [
        textItem('©nam', 'Part 1'),
        textItem('©alb', 'The Book'),
        textItem('©ART', 'An Author'),
        textItem('aART', 'An Author'),
        textItem('©wrt', 'A Narrator'),
        textItem('©gen', 'Audiobooks'),
        textItem('©day', '2019'),
        textItem('desc', 'A description'),
        item('trkn', 0, [...u16(0), ...u16(1), ...u16(2), ...u16(0)]),
        item('disk', 0, [...u16(0), ...u16(3), ...u16(0)]),
        item('covr', 13, jpeg),
      ])));
      expect(m.title, 'Part 1');
      expect(m.album, 'The Book');
      expect(m.artist, 'An Author');
      expect(m.albumArtist, 'An Author');
      expect(m.composer, 'A Narrator');
      expect(m.genre, 'Audiobooks');
      expect(m.year, '2019');
      expect(m.comment, 'A description');
      expect(m.track.toString(), '1/2');
      expect(m.disc.toString(), '3');
      expect(m.artwork!.mimeType, 'image/jpeg');
      expect(m.artwork!.bytes, jpeg);
      expect(m.bookTitle, 'The Book', reason: 'album wins, as in the Swift app');
      expect(m.bookAuthor, 'An Author');
    });

    test('PNG cover is recognised from its bytes even when mislabelled', () async {
      final m = await readMetadataFrom(src(mp4(items: [item('covr', 13, png)])));
      expect(m.artwork!.mimeType, 'image/png');
    });

    test('numeric gnre maps to an ID3v1 genre name', () async {
      final m = await readMetadataFrom(src(mp4(items: [item('gnre', 0, u16(102))])));
      expect(m.genre, 'Speech', reason: 'gnre stores the ID3v1 number plus one');
    });

    test('meta without a full-box header', () async {
      final m = await readMetadataFrom(src(mp4(metaFullBox: false, items: [textItem('©nam', 'QuickTime style')])));
      expect(m.title, 'QuickTime style');
    });

    test('Voice Memos: bare date box, empty values ignored', () async {
      final m = await readMetadataFrom(src(mp4(
        items: [textItem('©nam', 'Recording'), textItem('©alb', '  ')],
        udtaExtra: [box('date', utf8.encode('2024-04-26T23:30:57Z'))],
      )));
      expect(m.title, 'Recording');
      expect(m.album, isNull);
      expect(m.year, '2024-04-26T23:30:57Z');
      expect(m.bookTitle, 'Recording');
    });

    test('no tags', () async {
      final m = await readMetadataFrom(src(mp4()));
      expect(m.title, isNull);
      expect(m.artwork, isNull);
    });
  });

  group('ID3 tags', () {
    test('v2.3 text frames, year, track, front cover', () async {
      final m = await readMetadataFrom(src(id3(3, [
        text(3, 'TIT2', 'Short Title'),
        text(3, 'TALB', 'Short Title: A Longer Subtitle (Unabridged)'),
        text(3, 'TPE1', 'Writer One, Writer Two'),
        text(3, 'TPE2', 'Writer One'),
        text(3, 'TCOM', 'Writer One'),
        text(3, 'TCON', 'Audiobook'),
        text(3, 'TYER', '2016'),
        text(3, 'TRCK', '3/12'),
        apic(3, 3, 'image/png', png),
      ])));
      expect(m.title, 'Short Title');
      expect(m.album, 'Short Title: A Longer Subtitle (Unabridged)');
      expect(m.artist, 'Writer One, Writer Two');
      expect(m.albumArtist, 'Writer One');
      expect(m.composer, 'Writer One');
      expect(m.genre, 'Audiobook');
      expect(m.year, '2016');
      expect((m.track!.number, m.track!.total), (3, 12));
      expect(m.artwork!.mimeType, 'image/png');
      expect(m.artwork!.bytes, png);
    });

    test('v2.4 with UTF-8 and UTF-16 text', () async {
      final m = await readMetadataFrom(src(id3(4, [
        text(4, 'TIT2', 'Le Petit Prince', encoding: 3),
        text(4, 'TPE1', 'Antoine de Saint-Exupéry', encoding: 1),
        text(4, 'TDRC', '1943-04-06', encoding: 3),
      ])));
      expect(m.title, 'Le Petit Prince');
      expect(m.artist, 'Antoine de Saint-Exupéry');
      expect(m.year, '1943-04-06');
    });

    test('numeric genres', () async {
      Future<String?> genre(String tcon) async =>
          (await readMetadataFrom(src(id3(3, [text(3, 'TCON', tcon)])))).genre;
      expect(await genre('(101)'), 'Speech');
      expect(await genre('101'), 'Speech');
      expect(await genre('(101)Spoken Word'), 'Spoken Word');
      expect(await genre('Audiobook'), 'Audiobook');
    });

    test('prefers the front cover, falls back to the first picture', () async {
      final withFront = await readMetadataFrom(src(id3(3, [
        apic(3, 0, 'image/jpeg', jpeg, description: 'other'),
        apic(3, 3, 'image/png', png),
      ])));
      expect(withFront.artwork!.bytes, png);

      final noFront = await readMetadataFrom(src(id3(3, [apic(3, 4, 'image/jpeg', jpeg)])));
      expect(noFront.artwork!.bytes, jpeg);
    });

    test('main comment is the one without a description', () async {
      final m = await readMetadataFrom(src(id3(3, [
        comm(3, 'iTunNORM', ' 0000 0000'),
        comm(3, '', 'The real comment'),
      ])));
      expect(m.comment, 'The real comment');
    });

    test('no tag, and an unknown format', () async {
      expect((await readMetadataFrom(src([0xFF, 0xFB, 0x90, 0, ...List.filled(64, 0)]))).title, isNull);
      expect((await readMetadataFrom(src(utf8.encode('RIFF....WAVEfmt ')))).title, isNull);
    });
  });

  group('folder covers', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('cover_test'));
    tearDown(() => dir.delete(recursive: true));

    Future<void> touch(String name) => File('${dir.path}/$name').writeAsBytes(jpeg);

    test('uses the Swift app\'s name priority, ignoring case', () async {
      await touch('Folder.JPG');
      await touch('cover.png');
      await touch('chapter01.mp3');
      expect((await findFolderCover(dir))!.path.split('/').last, 'cover.png');
    });

    test('none found', () async {
      await touch('random.jpg');
      expect(await findFolderCover(dir), isNull);
    });
  });
}
