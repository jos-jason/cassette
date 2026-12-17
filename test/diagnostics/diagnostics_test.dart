import 'dart:convert';
import 'dart:io';

import 'package:cassette/diagnostics/app_log.dart';
import 'package:cassette/diagnostics/app_version.dart';
import 'package:cassette/diagnostics/bug_report.dart';
import 'package:cassette/diagnostics/update_check.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('private things are taken out of the log', () {
    for (final (line, secrets) in [
      ('GET https://nas.example.net:8090/api/x?token=abc123 failed', ['nas.example', 'abc123']),
      ('Authorization: Bearer eyJhbGciOi.J9.sig', ['eyJhbGciOi', 'sig']),
      ('{"password": "hunter2"}', ['hunter2']),
      ('No account for someone@example.org', ['someone', 'example.org']),
      ("PathNotFoundException: Cannot open file, path = '/Users/sam/Books/The Hobbit.m4b' (OS Error: No such file)", ['sam', 'Hobbit']),
      ('Could not read /var/mobile/Containers/x/Documents/My Secret Book/01.mp3', ['Secret', 'mobile']),
      ("FileSystemException: path = 'C:\\Users\\sam\\Dune.m4b'", ['sam', 'Dune']),
      ('"The Hobbit" can\'t be played: its audio file is missing.', ['Hobbit']),
      ('Could not hash Chapter One - Dune.mp3: denied', ['Dune']),
      ('SocketException: Failed host lookup: myhouse.local (OS Error)', ['myhouse']),
      ('Connection refused, address = 192.168.1.20, port = 8090', ['192.168']),
    ]) {
      final clean = AppLog.redact(line);
      for (final secret in secrets) {
        expect(clean, isNot(contains(secret)), reason: '$line → $clean');
      }
    }
    // What helps to find a fault stays.
    expect(AppLog.redact('ERROR Bad state: no element\n#0 Foo.bar (package:cassette/ui/theme.dart:12:5)'),
        'ERROR Bad state: no element\n#0 Foo.bar (package:cassette/ui/theme.dart:12:5)');
  });

  test('the log keeps the latest lines, across launches', () async {
    final dir = await Directory.systemTemp.createTemp('log_test');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/log.txt');
    final log = AppLog(file: file, limit: 3);
    for (var i = 1; i <= 5; i++) {
      log.add('line $i');
    }
    await log.flush();
    final again = AppLog(file: file, limit: 3);
    await again.load();
    expect(again.lines.map((l) => l.split(' ').skip(1).join(' ')), ['line 3', 'line 4', 'line 5']);
  });

  test('a report says what is running', () {
    final report = bugReport(log: ['one'], books: 2, syncing: 'off');
    expect(report, allOf(contains('App: $appVersion'), contains('Books: 2'), contains('Sync: off'), contains('\none\n')));
  });

  test('the version matches pubspec.yaml', () {
    expect(File('pubspec.yaml').readAsStringSync(), contains('\nversion: $appVersion+'));
  });

  test('versions compare by number', () {
    expect(isNewer('2.10.0', '2.9.1'), isTrue);
    expect(isNewer('2.0.1', '2.0.0'), isTrue);
    expect(isNewer('2.0', '2.0.0'), isFalse);
    expect(isNewer('1.9.9', '2.0.0'), isFalse);
    expect(isNewer('2.0.0+7', '2.0.0'), isFalse);
  });

  test('a newer release is offered with its page on GitHub', () async {
    http.Request? asked;
    MockClient answering(int status, [Object? body]) => MockClient((r) async {
      asked = r;
      return http.Response(jsonEncode(body), status);
    });
    Future<Update?> ask(MockClient client) => findUpdate(repository: 'someone/releases', current: '2.0.0', client: client);

    final update = await ask(answering(200, {'tag_name': 'v2.1.0', 'html_url': 'https://elsewhere.example/'}));
    expect(update!.version, '2.1.0');
    expect(update.page.toString(), 'https://github.com/someone/releases/releases/latest');
    expect(asked!.url.toString(), 'https://api.github.com/repos/someone/releases/releases/latest');
    expect(await ask(answering(200, {'tag_name': 'v2.0.0'})), isNull);
    expect(await ask(answering(404)), isNull);
    await expectLater(ask(answering(403)), throwsA(isA<HttpException>()));
  });
}
