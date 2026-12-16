import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cassette/art/art_providers.dart';
import 'package:cassette/art/cassette_server_generator.dart';
import 'package:cassette/art/custom_image_server.dart';
import 'package:cassette/art/gemini_image_service.dart';
import 'package:cassette/art/image_key_vault.dart';
import 'package:cassette/data/settings.dart';
import 'package:cassette/providers.dart';
import 'package:cassette/sync/pocketbase/pb_account.dart';
import 'package:cassette/sync/sync_providers.dart';
import 'package:cassette/ui/settings/box_art_settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

http.Response reply(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

final picture = Uint8List.fromList([9, 8, 7, 6, 5]);

Future<ImageFailure> failureOf(Future<Object?> Function() run) async {
  try {
    await run();
  } on ImageGenerationException catch (e) {
    return e.failure;
  }
  fail('expected a failure');
}

void main() {
  group('addresses', () {
    test('are cleaned into a base URL', () {
      expect(cleanAddress('192.168.1.20:8080')?.toString(), 'http://192.168.1.20:8080');
      expect(cleanAddress('  https://art.example.com/  ')?.toString(), 'https://art.example.com');
      expect(cleanAddress('http://nas.local/images/?x=1')?.toString(), 'http://nas.local/images');
      expect(cleanAddress(''), isNull);
      expect(cleanAddress('ftp://x'), isNull);
      expect(cleanAddress('http://'), isNull);
    });

    test('plain http to the internet is flagged, to a home network is not', () {
      bool insecure(String a) => isInsecureRemote(cleanAddress(a)!);
      expect(insecure('http://192.168.1.20'), isFalse);
      expect(insecure('http://10.0.0.5:8080'), isFalse);
      expect(insecure('http://172.20.1.1'), isFalse);
      expect(insecure('http://100.101.2.3'), isFalse, reason: 'Tailscale');
      expect(insecure('http://nas.local'), isFalse);
      expect(insecure('http://nas'), isFalse);
      expect(insecure('http://localhost:7860'), isFalse);
      expect(insecure('http://172.40.1.1'), isTrue);
      expect(insecure('http://art.example.com'), isTrue);
      expect(insecure('https://art.example.com'), isFalse);
    });

    test('the saved server round-trips and survives junk', () {
      const config = CustomImageConfig(
        address: 'http://nas:8080',
        format: ImageServerFormat.a1111,
        auth: ImageServerAuth.basic,
        username: 'me',
        model: 'sdxl',
        width: 1024,
        height: 192,
      );
      final back = CustomImageConfig.fromJson(jsonDecode(jsonEncode(config.toJson())))!;
      expect((back.address, back.format, back.auth, back.username, back.model, back.width, back.height),
          ('http://nas:8080', ImageServerFormat.a1111, ImageServerAuth.basic, 'me', 'sdxl', 1024, 192));
      expect(CustomImageConfig.fromJson(null), isNull);
      expect(CustomImageConfig.fromJson({'address': 3}), isNull);
      expect(CustomImageConfig.fromJson({'address': 'x', 'width': -5})!.width, 1408);
    });
  });

  group('OpenAI-style server', () {
    CustomImageGenerator make(MockClientHandler h, {ImageServerAuth auth = ImageServerAuth.none, String? secret, String model = ''}) =>
        CustomImageGenerator(
          CustomImageConfig(address: 'http://nas:8080/', auth: auth, username: 'me', model: model),
          secret: secret,
          client: MockClient(h),
        );

    test('sends the prompt, size and token, and reads b64_json', () async {
      late http.Request seen;
      final g = make((r) async {
        seen = r;
        return reply({'data': [{'b64_json': base64Encode(picture)}]});
      }, auth: ImageServerAuth.token, secret: 'tok', model: 'flux');
      expect(await g.generate('a ship'), picture);
      expect(seen.url.toString(), 'http://nas:8080/v1/images/generations');
      expect(seen.headers['authorization'], 'Bearer tok');
      final body = jsonDecode(seen.body) as Map<String, dynamic>;
      expect((body['prompt'], body['size'], body['response_format'], body['model']), ('a ship', '1408x256', 'b64_json', 'flux'));
    });

    test('a username and password go as a basic login', () async {
      late http.Request seen;
      final g = make((r) async {
        seen = r;
        return reply({'data': [{'b64_json': base64Encode(picture)}]});
      }, auth: ImageServerAuth.basic, secret: 'pw');
      await g.generate('p');
      expect(seen.headers['authorization'], 'Basic ${base64Encode(utf8.encode('me:pw'))}');
    });

    test('follows a link when there is no inline picture, sending the login only to the same server', () async {
      final seen = <http.Request>[];
      final g = make((r) async {
        seen.add(r);
        if (r.method == 'POST') {
          return reply({
            'data': [{'url': r.url.path.endsWith('generations') ? 'http://nas:8080/out/1.png' : ''}],
          });
        }
        return http.Response.bytes(picture, 200);
      }, auth: ImageServerAuth.token, secret: 'tok');
      expect(await g.generate('p'), picture);
      expect(seen.last.url.path, '/out/1.png');
      expect(seen.last.headers['authorization'], 'Bearer tok');

      final other = make((r) async {
        seen.add(r);
        if (r.method == 'POST') return reply({'data': [{'url': 'http://elsewhere.example/1.png'}]});
        return http.Response.bytes(picture, 200);
      }, auth: ImageServerAuth.token, secret: 'tok');
      await other.generate('p');
      expect(seen.last.headers.containsKey('authorization'), isFalse, reason: 'the login stays with its server');
    });

    test('says what went wrong', () async {
      Future<ImageFailure> f(MockClientHandler h) => failureOf(() => make(h).generate('p'));
      expect(await f((_) async => reply({}, 401)), ImageFailure.makerLogin);
      expect(await f((_) async => reply({}, 404)), ImageFailure.wrongServer);
      expect(await f((_) async => reply({}, 429)), ImageFailure.quota);
      expect(await f((_) async => reply({}, 500)), ImageFailure.other);
      expect(await f((_) async => http.Response('<html>', 200)), ImageFailure.wrongServer);
      expect(await f((_) async => reply({'data': []})), ImageFailure.noImage);
      expect(await f((_) async => reply({'data': [{'b64_json': '***'}]})), ImageFailure.noImage);
      expect(await f((_) async => throw const SocketException('down')), ImageFailure.network);
    });
  });

  group('AUTOMATIC1111 server', () {
    CustomImageGenerator make(MockClientHandler h, {String model = ''}) => CustomImageGenerator(
          CustomImageConfig(address: 'nas:7860', format: ImageServerFormat.a1111, model: model, width: 1024, height: 192),
          client: MockClient(h),
        );

    test('sends width and height and reads images[0], with or without a data URL prefix', () async {
      late http.Request seen;
      final g = make((r) async {
        seen = r;
        return reply({'images': ['data:image/png;base64,${base64Encode(picture)}']});
      }, model: 'sdxl.safetensors');
      expect(await g.generate('a ship'), picture);
      expect(seen.url.toString(), 'http://nas:7860/sdapi/v1/txt2img');
      final body = jsonDecode(seen.body) as Map<String, dynamic>;
      expect((body['prompt'], body['width'], body['height']), ('a ship', 1024, 192));
      expect(body['override_settings'], {'sd_model_checkpoint': 'sdxl.safetensors'});
      expect(await make((_) async => reply({'images': [base64Encode(picture)]})).generate('p'), picture);
    });

    test('no picture or the wrong kind of server is told apart', () async {
      expect(await failureOf(() => make((_) async => reply({'images': []})).generate('p')), ImageFailure.noImage);
      expect(await failureOf(() => make((_) async => reply({}, 404)).generate('p')), ImageFailure.wrongServer);
    });
  });

  group('testing the connection', () {
    Future<ConnectionResult> probe(ImageServerFormat f, MockClientHandler h) =>
        CustomImageGenerator(CustomImageConfig(address: 'nas', format: f), client: MockClient(h)).test();

    test('tells the answers apart', () async {
      expect((await probe(ImageServerFormat.openai, (_) async => reply({'data': []}))).ok, isTrue);
      expect((await probe(ImageServerFormat.openai, (_) async => reply({}, 404))).ok, isTrue, reason: 'many servers have no model list');
      expect((await probe(ImageServerFormat.a1111, (_) async => reply({}, 404))).ok, isFalse);
      final refused = await probe(ImageServerFormat.openai, (_) async => reply({}, 401));
      expect(refused.ok, isFalse);
      expect(refused.message, contains('refused the login'));
      final down = await probe(ImageServerFormat.openai, (_) async => throw const SocketException('x'));
      expect(down.ok, isFalse);
      expect(down.message, contains('Couldn\'t reach'));
    });
  });

  group('Cassette server', () {
    final account = PbAccount(url: 'http://cassette.test', email: 'a@b.c', userId: 'u1');

    PbSession session(MockClientHandler h) {
      final tokens = MemoryPbTokenStore()..tokens['u1'] = 't0';
      return PbSession(account, tokens, client: MockClient(h));
    }

    http.Response? plumbing(http.Request r) {
      if (r.url.path == '/api/cassette/info') return reply({'app': 'cassette', 'schema': 1, 'boxArt': true});
      if (r.url.path.endsWith('auth-refresh')) return reply({'token': 't0', 'record': {'id': 'u1'}});
      return null;
    }

    test('asks the route with the sign-in and reads the picture', () async {
      late http.Request seen;
      final g = CassetteServerGenerator(session((r) async {
        if (plumbing(r) case final p?) return p;
        seen = r;
        return reply({'image': base64Encode(picture)});
      }));
      expect(await g.generate('a ship'), picture);
      expect(seen.url.path, '/api/cassette/box-art');
      expect(seen.headers['Authorization'], 't0');
      expect(jsonDecode(seen.body), {'prompt': 'a ship'});
    });

    test('turns the server\'s answers into words', () async {
      Future<ImageFailure> f(int status, Object body) => failureOf(
          () => CassetteServerGenerator(session((r) async => plumbing(r) ?? reply(body, status))).generate('p'));
      expect(await f(501, {'code': 'not_set_up'}), ImageFailure.notSetUp);
      expect(await f(404, {'message': 'not found'}), ImageFailure.notSetUp, reason: 'an older server without the route');
      expect(await f(429, {'code': 'too_many'}), ImageFailure.tooMany);
      expect(await f(502, {'code': 'maker_login'}), ImageFailure.makerLogin);
      expect(await f(502, {'code': 'maker_quota'}), ImageFailure.quota);
      expect(await f(502, {'code': 'unreachable'}), ImageFailure.unreachable);
      expect(await f(422, {'code': 'blocked'}), ImageFailure.blocked);
      expect(await f(502, {'code': 'no_image'}), ImageFailure.noImage);
      expect(await f(401, {'message': 'auth'}), ImageFailure.signedOut);
      expect(await f(500, {'message': 'boom'}), ImageFailure.other);
      expect(await f(200, {'image': ''}), ImageFailure.noImage);
    });

    test('a run-out sign-in is a sign-in problem', () async {
      final g = CassetteServerGenerator(session((r) async {
        if (r.url.path == '/api/cassette/info') return reply({'app': 'cassette', 'schema': 1});
        return reply({'message': 'expired'}, 401);
      }));
      expect(await failureOf(() => g.generate('p')), ImageFailure.signedOut);
    });

    test('says whether the server can make box art', () async {
      expect(await serverMakesBoxArt(session((r) async => reply({'app': 'cassette', 'schema': 1, 'boxArt': true}))), isTrue);
      expect(await serverMakesBoxArt(session((r) async => reply({'app': 'cassette', 'schema': 1, 'boxArt': false}))), isFalse);
      expect(await serverMakesBoxArt(session((r) async => reply({'app': 'cassette', 'schema': 1}))), isFalse, reason: 'an older server');
      expect(await serverMakesBoxArt(session((r) async => throw const SocketException('x'))), isFalse);
    });
  });

  group('which maker is used', () {
    final account = PbAccount(url: 'http://cassette.test', email: 'a@b.c', userId: 'u1');

    Future<ImageProviderChoice?> kind({
      String? choice,
      bool geminiKey = false,
      bool server = false,
      bool serverMakes = false,
      bool custom = false,
    }) async {
      SharedPreferences.setMockInitialValues({
        'image_provider': ?choice,
        if (custom) 'image_custom_server': jsonEncode(const CustomImageConfig(address: 'http://nas').toJson()),
      });
      final settings = await Settings.load();
      final session = server
          ? PbSession(account, MemoryPbTokenStore(),
              client: MockClient((_) async => reply({'app': 'cassette', 'schema': 1, 'boxArt': serverMakes})))
          : null;
      final container = ProviderContainer(overrides: [
        settingsProvider.overrideWithValue(settings),
        imageKeyVaultProvider.overrideWithValue(MemoryImageKeyVault(geminiKey ? 'k' : null)),
        pbSessionProvider.overrideWithValue(session),
      ]);
      addTearDown(container.dispose);
      return (await container.read(activeImageMakerProvider.future))?.kind;
    }

    test('automatic prefers a server that can make box art, then the key', () async {
      expect(await kind(geminiKey: true, server: true, serverMakes: true), ImageProviderChoice.cassette);
      expect(await kind(geminiKey: true, server: true, serverMakes: false), ImageProviderChoice.gemini);
      expect(await kind(geminiKey: true), ImageProviderChoice.gemini);
      expect(await kind(), isNull);
      expect(await kind(server: true, serverMakes: true), ImageProviderChoice.cassette);
    });

    test('a chosen maker is used only when it is ready', () async {
      expect(await kind(choice: 'gemini', geminiKey: true, server: true, serverMakes: true), ImageProviderChoice.gemini);
      expect(await kind(choice: 'gemini'), isNull);
      expect(await kind(choice: 'custom', custom: true, geminiKey: true), ImageProviderChoice.custom);
      expect(await kind(choice: 'custom', geminiKey: true), isNull);
      expect(await kind(choice: 'cassette', server: true, serverMakes: false), ImageProviderChoice.cassette);
      expect(await kind(choice: 'cassette', geminiKey: true), isNull);
    });
  });

  testWidgets('the settings page saves a server, with its login kept in the keychain', (tester) async {
    tester.view.physicalSize = const Size(900, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'image_provider': 'custom'});
    final settings = (await tester.runAsync(Settings.load))!;
    final vault = MemoryImageKeyVault();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsProvider.overrideWithValue(settings),
        imageKeyVaultProvider.overrideWithValue(vault),
        pbSessionProvider.overrideWithValue(null),
      ],
      child: const MaterialApp(home: BoxArtSettingsScreen()),
    ));
    await tester.pump();

    expect(find.text('Your image server'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Address'), '192.168.1.20:8080');
    await tester.pump();
    expect(find.textContaining('plain http is fine'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Address'), 'http://art.example.com');
    await tester.pump();
    expect(find.textContaining('not encrypted'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Address'), '192.168.1.20:8080');

    await tester.tap(find.text('None'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('A token').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Token'), 'sekrit');
    await tester.pump();
    await tester.tap(find.text('Save server'));
    await tester.pump();
    await tester.pump();

    final saved = CustomImageConfig.fromJson(settings.customImageServer)!;
    expect((saved.address, saved.auth, saved.format), ('http://192.168.1.20:8080', ImageServerAuth.token, ImageServerFormat.openai));
    expect(await vault.readCustom(), 'sekrit');
    expect(settings.customImageServer.toString(), isNot(contains('sekrit')), reason: 'the secret is not in ordinary settings');
  });
}
