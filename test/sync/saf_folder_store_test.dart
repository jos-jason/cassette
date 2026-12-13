import 'dart:convert';
import 'dart:io';

import 'package:cassette/sync/engine/backend.dart';
import 'package:crypto/crypto.dart';
import 'package:cassette/sync/engine/change.dart';
import 'package:cassette/sync/engine/folder_backend.dart';
import 'package:cassette/sync/engine/hlc.dart';
import 'package:cassette/sync/engine/saf_folder_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Plays the system's document providers for [SafFolderStore], with the
/// same calls and answers as MainActivity.kt / SafFolder.kt, over a map.
class FakeProvider {
  final files = <String, Uint8List>{};
  var rootThere = true;
  var calls = 0;
  final tree = 'content://tree/primary%3ACassette';

  Future<Object?> handle(MethodCall call) async {
    calls++;
    final a = Map<String, Object?>.from(call.arguments as Map);
    expect(a['uri'], tree, reason: 'every call says which folder');
    switch (call.method) {
      case 'safRootExists':
        return rootThere;
      case 'safList':
        final dir = a['path']! as String;
        final prefix = dir.isEmpty ? '' : '$dir/';
        return [
          for (final e in files.entries)
            if (e.key.startsWith(prefix) && !e.key.substring(prefix.length).contains('/'))
              {'name': e.key.substring(prefix.length), 'size': e.value.length, 'modified': 1700000000000},
        ];
      case 'safExists':
        return files.containsKey(a['path']);
      case 'safSize':
        return files[a['path']]?.length;
      case 'safRead':
        final f = files[a['path']];
        if (f == null) throw PlatformException(code: 'saf', message: 'No file');
        final to = (a['to']! as int) > f.length ? f.length : a['to']! as int;
        return Uint8List.sublistView(f, a['from']! as int, to);
      case 'safAppend':
        final path = a['path']! as String;
        files[path] = Uint8List.fromList([...?files[path], ...(a['bytes']! as Uint8List)]);
        return null;
      case 'safRename':
        files[a['to']! as String] = files.remove(a['from'])!;
        return null;
      case 'safDelete':
        files.remove(a['path']);
        return null;
    }
    throw MissingPluginException();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeProvider provider;
  late MethodChannel channel;
  late Directory tmp;

  SafFolderStore store() => SafFolderStore(provider.tree, name: 'Cassette', channel: channel);

  setUp(() async {
    provider = FakeProvider();
    channel = const MethodChannel('test/saf');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, provider.handle);
    tmp = await Directory.systemTemp.createTemp('saf_test');
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    await tmp.delete(recursive: true);
  });

  Change change(String device, int n) =>
      Change(entity: 'group', id: 'g$n', hlc: Hlc(1700000000000 + n, 0, device), fields: {'name': 'G$n'});

  test('two devices exchange changes through a picked folder', () async {
    final phone = FolderSyncBackend.over(store(), 'phone');
    final tablet = FolderSyncBackend.over(store(), 'tablet');
    await phone.push([change('phone', 1), change('phone', 2)]);
    await tablet.push([change('tablet', 3)]);
    expect(provider.files.keys.toSet(), {'devices/phone.jsonl', 'devices/tablet.jsonl'});

    final first = await tablet.pull(null);
    expect(first.changes.map((c) => c.id).toSet(), {'g1', 'g2', 'g3'});
    expect((await tablet.pull(first.cursor)).changes, isEmpty);

    await phone.push([change('phone', 4)]);
    final next = await tablet.pull(first.cursor);
    expect(next.changes.single.id, 'g4');
    expect(phone.id, startsWith('folder:content://'));
  });

  test('a line still being written waits for the next pull, a damaged one is skipped', () async {
    final tablet = FolderSyncBackend.over(store(), 'tablet');
    final good = jsonEncode(change('phone', 1).toJson());
    provider.files['devices/phone.jsonl'] = Uint8List.fromList(utf8.encode('$good\nnot json\n{"entity":'));
    final page = await tablet.pull(null);
    expect(page.changes.single.id, 'g1');
    provider.files['devices/phone.jsonl'] =
        Uint8List.fromList(utf8.encode('$good\nnot json\n${jsonEncode(change('phone', 2).toJson())}\n'));
    expect((await tablet.pull(page.cursor)).changes.single.id, 'g2');
  });

  test('a file goes up in a part, comes out whole, and a stopped copy carries on', () async {
    final backend = FolderSyncBackend.over(store(), 'phone');
    final bytes = Uint8List.fromList(List.generate(10 * 1024 * 1024, (i) => (i * 7) % 251)); // 3 chunks
    final source = File('${tmp.path}/book.bin')..writeAsBytesSync(bytes);
    final sha = sha256.convert(bytes).toString();

    var sent = 0;
    await expectLater(
      backend.uploadFile(sha, source, onBytes: (n) => sent += n, cancelled: () => sent >= 4 * 1024 * 1024),
      throwsA(isA<FileTransferCancelled>()),
    );
    expect(provider.files.containsKey('blobs/$sha'), isFalse, reason: 'a half copy never has the real name');
    expect(provider.files['blobs/$sha.part']!.length, 4 * 1024 * 1024);
    expect(await backend.hasFile(sha), isFalse);

    var again = 0;
    await backend.uploadFile(sha, source, onBytes: (n) => again += n);
    expect(again, bytes.length, reason: 'counts what was already there, then the rest');
    expect(provider.files.containsKey('blobs/$sha.part'), isFalse);
    expect(provider.files['blobs/$sha'], bytes);
    expect(await backend.hasFile(sha), isTrue);
    expect((await backend.listFiles()).single.size, bytes.length);

    final part = File('${tmp.path}/in/book.part');
    var got = 0;
    await expectLater(
      backend.downloadFile(sha, part, onBytes: (n) => got += n, cancelled: () => got >= 4 * 1024 * 1024),
      throwsA(isA<FileTransferCancelled>()),
    );
    expect(part.lengthSync(), 4 * 1024 * 1024);
    await backend.downloadFile(sha, part);
    expect(part.readAsBytesSync(), bytes);

    await backend.deleteFile(sha);
    expect(await backend.hasFile(sha), isFalse);
    await expectLater(backend.downloadFile(sha, File('${tmp.path}/x')), throwsA(isA<SyncFileMissing>()));
  });

  test('a long log is replaced by a compacted one through the picked folder', () async {
    final phone = FolderSyncBackend.over(store(), 'phone');
    final tablet = FolderSyncBackend.over(store(), 'tablet');
    await phone.push([for (var i = 0; i < 40; i++) Change(entity: 'group', id: 'g', hlc: Hlc(1700000000000 + i, 0, 'phone'), fields: {'name': 'N$i'})]);
    final first = await tablet.pull(null);
    expect(first.changes, hasLength(40));

    expect(await phone.compactOwnLog(minBytes: 0), isTrue);
    expect(provider.files.keys.toSet(), {'devices/phone.jsonl', 'devices/phone.1.jsonl'}, reason: 'no part file left behind');
    await phone.push([change('phone', 99)]);
    final next = await tablet.pull(first.cursor);
    expect(next.changes.map((c) => c.id), ['g', 'g99']);
    expect(next.changes.first.fields, {'name': 'N39'});

    // The provider says the old one is from long ago: it goes.
    await phone.compactOwnLog(minBytes: 1 << 30);
    expect(provider.files.keys.toSet(), {'devices/phone.1.jsonl'});
  });

  test('a folder the system no longer allows is missing, not empty', () async {
    final backend = FolderSyncBackend.over(store(), 'phone');
    provider.rootThere = false;
    await expectLater(backend.pull(null), throwsA(isA<SyncFolderMissing>()));
    await expectLater(backend.push([change('phone', 1)]), throwsA(isA<SyncFolderMissing>()));
    expect(() => throw const SyncFolderMissing('Cassette'), throwsA(predicate((e) => e.toString().contains('Cassette'))));
  });
}

