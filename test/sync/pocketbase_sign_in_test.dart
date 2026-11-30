import 'dart:convert';
import 'dart:io';

import 'package:cassette/data/database.dart';
import 'package:cassette/data/library_repository.dart';
import 'package:cassette/data/settings.dart';
import 'package:cassette/providers.dart';
import 'package:cassette/sync/engine/clock.dart';
import 'package:cassette/sync/pocketbase/pb_account.dart';
import 'package:cassette/sync/pocketbase/pocketbase_backend.dart';
import 'package:cassette/sync/sync_providers.dart';
import 'package:cassette/sync/sync_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'pocketbase_backend_test.dart' show FakeChanges;
import 'sync_harness.dart';

/// Signing in to a Cassette server, staying signed in, and choosing where
/// a device syncs.
void main() {

  final url = Uri.parse('http://pb.test');
  FakeChanges server() => FakeChanges()..accounts['anna@example.com'] = ('secret', 'u1');
  Matcher says(String words) => throwsA(isA<ServerProblem>().having((e) => e.message, 'message', contains(words)));

  test('signing in gives the account and a token', () async {
    final s = server();
    final (account, token) = await signInToServer(url, 'anna@example.com', 'secret', client: s.httpClient);
    expect(account.url, 'http://pb.test');
    expect(account.userId, 'u1');
    expect(token, 'tok-u1');
    expect(PbAccount.fromJson(account.toJson())!.isSame(account), isTrue);
    expect(account.toJson().values, isNot(contains('secret')));
  });

  test('what goes wrong is said in plain words', () async {
    final s = server();
    await expectLater(signInToServer(url, 'anna@example.com', 'nope', client: s.httpClient), says('Wrong email or password'));
    s.tooManyTries = true;
    await expectLater(signInToServer(url, 'anna@example.com', 'secret', client: s.httpClient), says('Too many tries'));
    s.info = {'app': 'other'};
    await expectLater(signInToServer(url, 'anna@example.com', 'secret', client: s.httpClient), says('not as a Cassette server'));
    final off = MockClient((_) async => throw http.ClientException('refused'));
    await expectLater(signInToServer(url, 'anna@example.com', 'secret', client: off), says('Can\'t reach that server'));
  });

  test('before a sync the sign-in is read, renewed and kept', () async {
    final s = server();
    const account = PbAccount(url: 'http://pb.test', email: 'anna@example.com', userId: 'u1');
    final tokens = MemoryPbTokenStore()..tokens['u1'] = 'tok-u1';
    final session = PbSession(account, tokens, client: s.httpClient, retryDelay: Duration.zero);
    await session.prepare();
    expect(tokens.tokens['u1'], startsWith('tok-u1#'));
    expect(session.pb.token, tokens.tokens['u1']);
    expect(await session.backend.pull(null).then((p) => p.changes), isEmpty);

    // Run out (or the account removed): ask to sign in, don't sync nothing.
    s.revoked.add(session.pb.token!);
    await expectLater(session.prepare(), throwsA(isA<SignInNeeded>()));
    expect(describeSyncError(const SignInNeeded()), contains('Sign in again'));

    final empty = PbSession(account, MemoryPbTokenStore(), client: s.httpClient);
    await expectLater(empty.prepare(), throwsA(isA<SignInNeeded>()));
  });

  test('a device syncs through one place, and only a new one gets the whole library', () async {
    SharedPreferences.setMockInitialValues({});
    final db = CassetteDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db, SyncClock('d'));
    final tokens = MemoryPbTokenStore();
    final settings = await Settings.load();
    final container = ProviderContainer(overrides: [
      settingsProvider.overrideWithValue(settings),
      libraryRepositoryProvider.overrideWithValue(repo),
      pbTokenStoreProvider.overrideWithValue(tokens),
    ]);
    Future<int> waiting() async => (await db.select(db.changeLog).get()).length;
    Future<void> sent() => db.delete(db.changeLog).go();
    // As the app does: something is using the session while signing in.
    container.listen(pbSessionProvider, (_, _) {}, fireImmediately: true);

    await repo.saveBook(book('b'));
    await sent();
    const anna = PbAccount(url: 'http://pb.test', email: 'anna@example.com', userId: 'u1');
    final notifier = container.read(pbAccountProvider.notifier);

    settings.syncFolder = '/tmp/x';
    container.invalidate(syncFolderProvider);
    await notifier.signedIn(anna, 't1');
    expect(container.read(syncFolderProvider), isNull, reason: 'the folder stops');
    expect(container.read(pbAccountProvider)!.userId, 'u1');
    expect(await waiting(), greaterThan(0), reason: 'a new server gets everything');
    expect(tokens.tokens['u1'], 't1');

    await sent();
    final first = container.read(pbSessionProvider);
    expect(first, isNotNull);
    await notifier.signedIn(anna, 't2');
    expect(await waiting(), 0, reason: 'signing in again sends nothing twice');
    expect(tokens.tokens['u1'], 't2');
    expect(container.read(pbSessionProvider), isNot(same(first)), reason: 'the new sign-in gets a new session');

    await container.read(syncFolderProvider.notifier).set('/tmp/y');
    expect(container.read(pbAccountProvider), isNull, reason: 'choosing a folder signs out');
    expect(tokens.tokens, isEmpty);
    expect(settings.serverAccount, isNull);

    await notifier.signedIn(anna, 't3');
    await notifier.signOut();
    expect(tokens.tokens, isEmpty);
    expect(container.read(pbAccountProvider), isNull);

    container.dispose();
    await db.close();
  });

  // The real server, when there is one (see server/README.md).
  final env = Platform.environment;
  final address = env['CASSETTE_PB_URL'];
  final real = address != null && env['CASSETTE_PB_EMAIL'] != null && env['CASSETTE_PB_PASSWORD'] != null;

  test('against a real PocketBase: sign in, renew, a 60-day token, and a bad one asks to sign in', () async {
    final (account, token) = await signInToServer(Uri.parse(address!), env['CASSETTE_PB_EMAIL']!, env['CASSETTE_PB_PASSWORD']!);
    final claims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(token.split('.')[1])))) as Map;
    final days = DateTime.fromMillisecondsSinceEpoch((claims['exp'] as int) * 1000).difference(DateTime.now()).inDays;
    expect(days, inInclusiveRange(59, 60));

    final tokens = MemoryPbTokenStore()..tokens[account.userId] = token;
    final session = PbSession(account, tokens);
    await session.prepare();
    expect(tokens.tokens[account.userId], isNotNull);

    final bad = PbSession(account, MemoryPbTokenStore()..tokens[account.userId] = '${token}x');
    // A bad token reads as nobody's, an empty library; prepare catches it.
    expect((await bad.backend.pull(null)).changes, isEmpty);
    await expectLater(bad.prepare(), throwsA(isA<SignInNeeded>()));
    await expectLater(signInToServer(Uri.parse(address), env['CASSETTE_PB_EMAIL']!, 'wrong-password'),
        throwsA(isA<ServerProblem>().having((e) => e.message, 'message', 'Wrong email or password.')));
    session.close();
    bad.close();
  }, skip: real ? false : 'set CASSETTE_PB_URL, CASSETTE_PB_EMAIL and CASSETTE_PB_PASSWORD');
}
